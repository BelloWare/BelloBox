import Foundation

/// Lays out JSON, XML, HTML, SQL and brace code (CSS, JavaScript and the like).
/// Only spaces and line breaks change; strings and comments stay as they are.
enum PrettyPrinter {
    struct Result: Equatable {
        let language: String
        let output: String
    }

    static func prettyPrint(_ text: String) -> Result? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = t.first else { return nil }
        if first == "{" || first == "[" {
            // Reformatting only moves spaces about, so the parser has to agree first that this is JSON.
            if (try? DeveloperJSON.parse(t)) != nil { return Result(language: "JSON", output: DeveloperJSON.reformatted(t, pretty: true)) }
            if let fixed = JSONRepair.make(t), (try? DeveloperJSON.parse(fixed.json)) != nil { return Result(language: "JSON (corrected copy)", output: DeveloperJSON.reformatted(fixed.json, pretty: true)) }
        }
        if first == "<", let xml = prettyXML(t) { return Result(language: isHTML(t) ? "HTML" : "XML", output: xml) }
        if t.range(of: #"^(?i:select|insert\s+into|update|delete\s+from|with|create\s+(?:table|view|index))\s"#, options: .regularExpression) != nil,
           t.range(of: #"\b(?i:from|values|set|as|table|on)\b"#, options: .regularExpression) != nil,
           let sql = try? SQLFormatterTool.format(t, uppercase: false) { return Result(language: "SQL", output: sql.text) }
        // Indentation is the meaning of Python and YAML; it must not be redone.
        guard t.range(of: #"(?m)^[ \t]*(?:def|class|if|elif|else|for|while|with|try|except)\b[^{;\n]*:[ \t]*(?:#.*)?$"#, options: .regularExpression) == nil else { return nil }
        guard t.contains("{") || t.contains(";") else { return nil }
        let stylesheet = isStylesheet(t)
        var layout = CodeLayout(t, stylesheet: stylesheet)
        return Result(language: stylesheet ? "CSS" : "Code", output: layout.run())
    }

    static func isHTML(_ s: String) -> Bool {
        let lower = s.lowercased()
        return lower.contains("<!doctype html") || lower.contains("<html")
    }

    static func prettyXML(_ s: String) -> String? {
        guard let data = s.data(using: .utf8) else { return nil }
        let options: XMLNode.Options = isHTML(s) ? [.documentTidyHTML, .nodeLoadExternalEntitiesNever] : [.nodeLoadExternalEntitiesNever]
        guard let document = try? XMLDocument(data: data, options: options) else { return nil }
        let pretty = document.xmlData(options: [.nodePrettyPrint])
        return String(data: pretty, encoding: .utf8)
    }

    private static func isStylesheet(_ s: String) -> Bool {
        let sample = String(s.prefix(4_000))
        return hasDeclaration(Array(sample))
            && sample.range(of: #"\b(?:const|let|var|function|return|class|func|import\s*\{)\b|=>|[^=!<>]=[^=]*\{"#, options: .regularExpression) == nil
    }

    /// "{ name: value;" somewhere. Walked by hand: a pattern with brackets inside
    /// brackets takes twice as long for every further pair in minified code.
    private static func hasDeclaration(_ s: [Character]) -> Bool {
        for open in s.indices where s[open] == "{" {
            var i = open + 1
            func skipSpace() { while i < s.count, s[i].isWhitespace { i += 1 } }
            skipSpace()
            if i + 1 < s.count, s[i] == "/", s[i + 1] == "*" {
                i += 2
                while i + 1 < s.count, s[i] != "*" || s[i + 1] != "/" { i += 1 }
                i += 2; skipSpace()
                if i >= s.count { return false }
            }
            var dashes = 0
            while i < s.count, s[i] == "-", dashes < 2 { i += 1; dashes += 1 }
            guard i < s.count, ("a"..."z").contains(s[i]) else { continue }
            while i < s.count, s[i].isLetter || s[i].isNumber || s[i] == "-" || s[i] == "_" { i += 1 }
            skipSpace()
            guard i < s.count, s[i] == ":" else { continue }
            i += 1
            var depth = 0
            value: while i < s.count {
                switch s[i] {
                case "(": depth += 1
                case ")": depth -= 1; if depth < 0 { break value }
                case ";" where depth == 0, "}" where depth == 0: return true
                case "=" where depth == 0: break value
                case "{", "}": break value
                default: break
                }
                i += 1
            }
        }
        return false
    }
}

private struct CodeLayout {
    private enum Block { case code, object, list, parentheses }
    private let source: [Character]
    private let stylesheet: Bool
    private var output: [Character] = [], stack: [(block: Block, indent: Int)] = []
    /// A line break is due before the next visible character. The text's own
    /// line breaks count too, up to one blank line.
    private var breaks = 0, sourceBreaks = 0, space = false, lineIndent = 0
    /// Where the current line of the output begins.
    private var lineStart = 0
    /// Deeper code keeps this indentation, so a long run of brackets cannot grow without end.
    private static let deepestIndent = 100
    /// How many characters may still be read in vain while looking for the end of a
    /// regular expression or text block; without it, "=/[" over and over reads the line each time.
    private final class Patience { var left = 1_000_000 }
    private let patience = Patience()
    /// The next "{", ";" or "}" of a stylesheet, kept until the walk has passed it.
    private var terminator: (from: Int, at: Int) = (0, -1)

    init(_ text: String, stylesheet: Bool) {
        source = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))
        self.stylesheet = stylesheet
        output.reserveCapacity(source.count * 5 / 4)
    }

    private func next(after index: Int) -> Int? { source[(index + 1)...].firstIndex { !$0.isWhitespace } }

    private var block: Block? { stack.last?.block }
    private mutating func open(_ block: Block) { stack.append((block, lineIndent)) }

    private mutating func put(_ ch: Character, indent: Int? = nil) {
        let count = max(breaks, min(2, sourceBreaks))
        if !output.isEmpty {
            if count > 0 {
                lineIndent = min(Self.deepestIndent, indent ?? stack.last.map { $0.indent + 2 } ?? 0)
                output.append(contentsOf: String(repeating: "\n", count: count))
                lineStart = output.count
                output.append(contentsOf: String(repeating: " ", count: lineIndent))
            } else if space { output.append(" ") }
        }
        noBreak()
        output.append(ch)
    }
    private mutating func noBreak() { breaks = 0; sourceBreaks = 0; space = false }

    private func isComment(_ i: Int) -> Bool { source[i] == "/" && i + 1 < source.count && (source[i + 1] == "*" || source[i + 1] == "/") }

    /// The index just past a string, comment or regular expression that starts here, copied as it is.
    private func literalEnd(_ start: Int, depth: Int = 0) -> Int? {
        let ch = source[start], following = start + 1 < source.count ? source[start + 1] : " "
        if ch == "/", following == "*" {
            var i = start + 2
            while i + 1 < source.count, source[i] != "*" || source[i + 1] != "/" { i += 1 }
            return min(source.count, i + 2)
        }
        // In a stylesheet "//" only occurs in addresses.
        if ch == "/", following == "/", !stylesheet { return source[start...].firstIndex(of: "\n") ?? source.count }
        if ch == "/", !stylesheet { return regexEnd(start) }
        guard ch == "\"" || ch == "'" || ch == "`" else { return nil }
        if ch == "\"", !stylesheet, let end = textBlockEnd(start) { return end }
        var i = start + 1
        while i < source.count {
            if source[i] == "\\" { i += 2; continue }
            if source[i] == ch { return i + 1 }
            if source[i] == "\n", ch != "`" { return i }
            if ch == "`", source[i] == "$", i + 1 < source.count, source[i + 1] == "{", depth < 20 { i = insertEnd(i + 2, depth: depth); continue }
            i += 1
        }
        return source.count
    }
    /// Past the "}" of a "${" in a template, which can hold strings and templates of its own.
    private func insertEnd(_ start: Int, depth: Int) -> Int {
        var i = start, open = 1
        while i < source.count {
            if source[i] == "{" { open += 1 } else if source[i] == "}" { open -= 1; if open == 0 { return i + 1 } }
            i = literalEnd(i, depth: depth + 1) ?? i + 1
        }
        return source.count
    }
    /// The text block of Swift, Java and Kotlin: its indentation is part of the text.
    private func textBlockEnd(_ start: Int) -> Int? {
        func isMark(_ i: Int) -> Bool { i + 2 < source.count && source[i] == "\"" && source[i + 1] == "\"" && source[i + 2] == "\"" }
        guard isMark(start), patience.left > 0 else { return nil }
        var i = start + 3
        while i < source.count {
            if source[i] == "\\" { i += 2; continue }
            if isMark(i) { return i + 3 }
            i += 1
        }
        patience.left -= i - start
        return nil
    }
    /// A slash where a value can start is a regular expression; after a value it divides.
    private func regexEnd(_ start: Int) -> Int? {
        var before = start - 1
        while before >= 0, source[before].isWhitespace { before -= 1 }
        if before >= 0 {
            let last = source[before]
            if last.isLetter {
                var word = before
                while word > 0, before - word < 10, source[word - 1].isLetter || source[word - 1] == "_" || source[word - 1] == "." { word -= 1 }
                guard ["return", "typeof", "case", "in", "of", "do", "else", "void", "delete", "throw", "new", "yield", "await"].contains(String(source[word...before])) else { return nil }
            } else if last == ">" { guard before > 0, source[before - 1] == "=" else { return nil } }
            else if !"(,=:[!&|?{;+-*%~^".contains(last) { return nil }
        }
        guard patience.left > 0 else { return nil }
        var i = start + 1, inClass = false
        while i < source.count, source[i] != "\n" {
            switch source[i] {
            case "\\": i += 1
            case "[": inClass = true
            case "]": inClass = false
            case "/" where !inClass: return i + 1
            default: break
            }
            i += 1
        }
        patience.left -= i - start
        return nil
    }

    /// `{` after an operator or an opening bracket holds data; after a name or `)` it holds statements.
    private var opensObject: Bool {
        guard !stylesheet else { return false }
        guard let last = output.last(where: { !$0.isWhitespace }) else { return true }
        if "=:,([?&|".contains(last) { return true }
        return String(output.suffix(8)).range(of: #"\b(?:return|import|export|const|let|var|from)\s*$"#, options: .regularExpression) != nil
    }

    /// A short list or object without nesting stays on its line.
    private func isShort(_ start: Int) -> Bool {
        let close: Character = source[start] == "[" ? "]" : "}"
        var i = start + 1, length = 0
        while i < source.count, length <= 60 {
            let ch = source[i]
            if ch == close { return true }
            if "[]{};\n`".contains(ch) { return false }
            if let end = literalEnd(i) { if isComment(i) { return false }; length += end - i; i = end; continue }
            i += 1; length += 1
        }
        return false
    }

    /// "a:hover {" is a selector; "color:red;" is a declaration.
    private mutating func isSelectorColon(_ index: Int) -> Bool {
        guard stylesheet else { return false }
        if !(terminator.from <= index && index < terminator.at) {
            var i = index + 1
            while i < source.count, !"{;}".contains(source[i]) { i = literalEnd(i) ?? i + 1 }
            terminator = (index, i)
        }
        return terminator.at < source.count && source[terminator.at] == "{"
    }

    /// Go writes a loop's three parts without parentheses.
    private var isLoopLine: Bool {
        var i = lineStart
        while i < output.count, output[i].isWhitespace { i += 1 }
        return i + 4 <= output.count && output[i..<(i + 4)].elementsEqual("for ")
    }

    mutating func run() -> String {
        var i = 0, inlineClose: [Int] = []
        while i < source.count {
            let ch = source[i]
            if let end = literalEnd(i) {
                let isComment = self.isComment(i)
                // A remark after a statement stays beside it.
                if isComment, sourceBreaks == 0, output.last != nil { breaks = 0; space = true }
                put(ch)
                output.append(contentsOf: source[(i + 1)..<end])
                if let line = source[i..<end].lastIndex(of: "\n") { lineStart = output.count - (end - line) + 1 }
                if isComment, source[i + 1] == "/" { breaks = 1 }
                i = end
                continue
            }
            switch ch {
            case "\n": sourceBreaks += 1
            case _ where ch.isWhitespace: space = true
            case "{", "[":
                let sameLine = breaks == 0 && sourceBreaks == 0, last = output.last
                if sameLine, ch == "{", let last, last == ")" || last == "]" || last.isLetter || last.isNumber { space = true }
                let object = ch == "[" || opensObject || last == ">" && output.dropLast().last != "=" && isShort(i) // JSX: <b>{name}</b>
                put(ch) // An opening brace on its own line keeps it.
                let close = next(after: i) ?? source.count
                if close < source.count, source[close] == (ch == "[" ? "]" : "}") {
                    output.append(source[close]); i = close
                    if !object, ch == "{" { breaks = 1 }
                } else if object, isShort(i) {
                    open(.parentheses); inlineClose.append(stack.count)
                    space = ch == "{"; i = close - 1
                } else {
                    open(ch == "[" ? .list : object ? .object : .code)
                    breaks = 1; i = close - 1
                }
            case "}", "]":
                if inlineClose.last == stack.count, !stack.isEmpty {
                    inlineClose.removeLast(); stack.removeLast()
                    noBreak(); space = ch == "}"
                    put(ch)
                } else {
                    while block == .parentheses, stack.count > 1 { stack.removeLast() }
                    let closed = stack.popLast()
                    noBreak(); breaks = 1
                    put(ch, indent: closed?.indent ?? 0)
                    if closed?.block == .code || closed == nil, let following = next(after: i) {
                        let rest = String(source[following..<min(source.count, following + 8)])
                        if !stylesheet, ",;).]".contains(source[following]) { i = following - 1 }
                        else if rest.range(of: #"^(?:else|catch|finally|while)\b"#, options: .regularExpression) != nil { space = true; i = following - 1 }
                        else { breaks = 1 }
                    }
                }
            case "(": put(ch); open(.parentheses)
            case ")":
                let indent = stack.last?.indent
                if block == .parentheses, inlineClose.last != stack.count { stack.removeLast() }
                space = false
                put(ch, indent: indent)
            case ";":
                space = false
                put(ch)
                if block == .parentheses || isLoopLine { space = true } else { breaks = 1 }
            case ",":
                space = false
                put(ch)
                switch block {
                case .object, .list: breaks = 1
                case nil where stylesheet: breaks = 1
                default: space = true
                }
            case ":" where stylesheet && block != .parentheses && !isSelectorColon(i):
                space = false; put(ch); space = true
            case ":" where !stylesheet && (block == .object || !inlineClose.isEmpty && inlineClose.last == stack.count):
                put(ch); space = true
            default: put(ch)
            }
            i += 1
        }
        return String(output)
    }
}
