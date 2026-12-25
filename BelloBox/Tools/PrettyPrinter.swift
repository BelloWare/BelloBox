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
            if let json = try? DeveloperJSON.reformatted(t, pretty: true) { return Result(language: "JSON", output: json) }
            if let fixed = JSONRepair.make(t), let json = try? DeveloperJSON.reformatted(fixed.json, pretty: true) { return Result(language: "JSON (corrected copy)", output: json) }
        }
        if first == "<", let xml = prettyXML(t) { return Result(language: isHTML(t) ? "HTML" : "XML", output: xml) }
        if t.range(of: #"^(?i:select|insert\s+into|update|delete\s+from|with|create\s+(?:table|view|index))\s"#, options: .regularExpression) != nil,
           t.range(of: #"\b(?i:from|values|set|as|table|on)\b"#, options: .regularExpression) != nil,
           let sql = try? SQLFormatterTool.format(t, uppercase: false) { return Result(language: "SQL", output: sql.text) }
        // Indentation is the meaning of Python and YAML; it must not be redone.
        guard t.range(of: #"(?m)^[ \t]*(?:def|class|if|elif|else|for|while|with|try|except)\b[^{;]*:[ \t]*(?:#.*)?$"#, options: .regularExpression) == nil else { return nil }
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
        return sample.range(of: #"\{\s*(?:/\*[\s\S]*?\*/\s*)?-{0,2}[a-z][\w-]*\s*:[^{}=()]*(?:\([^{}]*\)[^{}=()]*)*[;}]"#, options: .regularExpression) != nil
            && sample.range(of: #"\b(?:const|let|var|function|return|class|func|import\s*\{)\b|=>|[^=!<>]=[^=]*\{"#, options: .regularExpression) == nil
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
                lineIndent = indent ?? stack.last.map { $0.indent + 2 } ?? 0
                output.append(contentsOf: String(repeating: "\n", count: count) + String(repeating: " ", count: lineIndent))
            } else if space { output.append(" ") }
        }
        noBreak()
        output.append(ch)
    }
    private mutating func noBreak() { breaks = 0; sourceBreaks = 0; space = false }

    /// The index just past a string or comment that starts here, copied as it is.
    private func literalEnd(_ start: Int) -> Int? {
        let ch = source[start], following = start + 1 < source.count ? source[start + 1] : " "
        if ch == "/", following == "*" {
            var i = start + 2
            while i + 1 < source.count, source[i] != "*" || source[i + 1] != "/" { i += 1 }
            return min(source.count, i + 2)
        }
        // In a stylesheet "//" only occurs in addresses.
        if ch == "/", following == "/", !stylesheet { return source[start...].firstIndex(of: "\n") ?? source.count }
        guard ch == "\"" || ch == "'" || ch == "`" else { return nil }
        var i = start + 1
        while i < source.count {
            if source[i] == "\\" { i += 2; continue }
            if source[i] == ch { return i + 1 }
            if source[i] == "\n", ch != "`" { return i }
            i += 1
        }
        return source.count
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
            if let end = literalEnd(i) { if ch == "/" { return false }; length += end - i; i = end; continue }
            i += 1; length += 1
        }
        return false
    }

    /// "a:hover {" is a selector; "color:red;" is a declaration.
    private func isSelectorColon(_ index: Int) -> Bool {
        guard stylesheet else { return false }
        var i = index + 1
        while i < source.count {
            if source[i] == "{" { return true }
            if source[i] == ";" || source[i] == "}" { return false }
            i = literalEnd(i) ?? i + 1
        }
        return false
    }

    mutating func run() -> String {
        var i = 0, inlineClose: [Int] = []
        while i < source.count {
            let ch = source[i]
            if let end = literalEnd(i) {
                let isComment = ch == "/"
                // A remark after a statement stays beside it.
                if isComment, sourceBreaks == 0, output.last != nil { breaks = 0; space = true }
                put(ch)
                output.append(contentsOf: source[(i + 1)..<end])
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
                let line = String(output[(output.lastIndex(of: "\n").map { $0 + 1 } ?? 0)...]).trimmingCharacters(in: .whitespaces)
                // Go writes a loop's three parts without parentheses.
                if block == .parentheses || line.hasPrefix("for ") { space = true } else { breaks = 1 }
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
