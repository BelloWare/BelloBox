import Foundation

/// Turns almost-JSON into JSON: configuration files with comments, JavaScript
/// and Python literals, escaped text from a log, or a copy that was cut off.
/// Only syntax changes. Numbers, order and duplicate names stay as written.
struct JSONRepair {
    let json: String
    /// What was changed, in words, in a fixed order.
    let changes: [String]
    var summary: String { changes.joined(separator: ", ") }

    /// Nothing when the text cannot be read as one JSON document.
    static func make(_ text: String) -> JSONRepair? {
        guard text.utf8.count <= UtilityLimits.inputBytes else { return nil }
        for candidate in candidates(text) {
            var reader = Reader(chars: Array(candidate.text.unicodeScalars))
            guard let json = try? reader.document(), json.utf8.count <= UtilityLimits.inputBytes * 2,
                  (try? DeveloperJSON.parse(json, allowsDuplicates: true)) != nil else { continue }
            let changes = candidate.changes + reader.changes
            return JSONRepair(json: json, changes: changes.isEmpty ? ["kept names that appear twice"] : changes)
        }
        return nil
    }

    /// The text itself, then the text inside its wrapping: a code fence, an
    /// assignment, or one level of string escaping.
    private static func candidates(_ text: String) -> [(text: String, changes: [String])] {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}\u{200B}")))
        var changes: [String] = []
        if text.hasPrefix("```"), let first = text.firstIndex(where: \.isNewline), let last = text.range(of: "```", options: .backwards), last.lowerBound > first {
            text = text[first..<last.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            changes.append("removed the code fence")
        }
        if let lead = text.range(of: #"^(?:export\s+default|module\.exports\s*=|(?:export\s+)?(?:const|let|var)\s+[A-Za-z_$][\w$]*(?:\s*:[^=\n]+)?\s*=|[A-Za-z_][\w.]*\s*=)\s*(?=[{\[])"#, options: .regularExpression) {
            text = String(text[lead.upperBound...])
            changes.append("removed the assignment")
        }
        var all = [(text, changes)]
        // {\"id\":1} copied out of a log or a source file, with or without its quotes.
        if text.contains("\\\"") {
            var inner = text
            if inner.count > 1, inner.first == "\"", inner.last == "\"" { inner = String(inner.dropFirst().dropLast()) }
            if let first = inner.first, "{[".contains(first), case .string(let plain)? = try? DeveloperJSON.parse("\"" + inner.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "") + "\"") {
                all.insert((plain, changes + ["removed one level of escaping"]), at: 0)
            }
        }
        return all
    }

    private struct Reader {
        struct Unreadable: Error {}
        let chars: [Unicode.Scalar]
        var i = 0
        var comments = 0, trailing = 0, missing = 0, quotes = 0, names = 0, words = 0, numbers = 0, strings = 0, closed = 0, records = 0, ellipses = 0

        init(chars: [Unicode.Scalar]) { self.chars = chars }

        var changes: [String] {
            var list: [String] = []
            func add(_ count: Int, _ verb: String, _ one: String, _ many: String? = nil) { if count > 0 { list.append(verb + " " + counted(count, one, many)) } }
            add(comments, "removed", "comment")
            add(trailing, "removed", "extra comma")
            add(missing, "added", "missing comma")
            add(names, "quoted", "name")
            add(quotes, "changed quotes on", "string")
            add(strings, "escaped characters in", "string")
            add(words, "replaced", "value JSON does not have", "values JSON does not have")
            add(numbers, "rewrote", "number")
            add(closed, "closed", "bracket or quote left open", "brackets or quotes left open")
            if ellipses > 0 { list.append("left out “...”") }
            if records > 0 { list.append("put \(records + 1) values in a list") }
            return list
        }

        var current: Unicode.Scalar? { i < chars.count ? chars[i] : nil }
        func peek(_ offset: Int) -> Unicode.Scalar? { i + offset < chars.count ? chars[i + offset] : nil }

        enum Expected { case anything, item, value }
        /// The end of a color such as #fff that stands where a value belongs, or nil for a comment.
        private func colorEnd(_ expected: Expected) -> Int? {
            guard expected != .anything, current == "#" else { return nil }
            var end = i + 1
            while end < chars.count, end - i <= 9, chars[end].properties.isASCIIHexDigit { end += 1 }
            guard [4, 5, 7, 9].contains(end - i) else { return nil }
            if end == chars.count { return end }
            return ",]}".unicodeScalars.contains(chars[end]) || expected == .value && chars[end].properties.isWhitespace ? end : nil
        }

        /// Whitespace and comments. Returns whether a line break was passed.
        @discardableResult
        mutating func space(before next: Expected = .anything) -> Bool {
            var brokeLine = false
            while let c = current {
                if c == "\n" || c == "\r" { brokeLine = true; i += 1 }
                else if c.properties.isWhitespace || c == "\u{FEFF}" || c == "\u{200B}" { i += 1 }
                else if c == "/" && peek(1) == "/" || c == "#" && colorEnd(next) == nil {
                    while let c = current, c != "\n", c != "\r" { i += 1 }
                    comments += 1
                } else if c == "/" && peek(1) == "*" {
                    i += 2
                    while i < chars.count, !(chars[i] == "*" && peek(1) == "/") { i += 1 }
                    i = min(chars.count, i + 2); comments += 1
                } else { break }
            }
            return brokeLine
        }

        mutating func document() throws -> String {
            space()
            // A lone word or sentence is not a damaged document.
            guard let first = current, "{[(".unicodeScalars.contains(first) else { throw Unreadable() }
            var values = [try value(depth: 0)]
            while true {
                space()
                while current == "," || current == ";" { i += 1; space() }
                guard let next = current else { break }
                guard "{[".unicodeScalars.contains(next), values.count < 5_000 else { throw Unreadable() }
                values.append(try value(depth: 0)); records += 1
            }
            return values.count == 1 ? values[0] : "[" + values.joined(separator: ",") + "]"
        }

        mutating func value(depth: Int) throws -> String {
            guard depth < 60, !Task.isCancelled else { throw Unreadable() }
            if let end = colorEnd(.value) { defer { i = end }; words += 1; return DeveloperJSON.quoted(text(i..<end)) }
            space()
            guard let c = current else { throw Unreadable() }
            switch c {
            case "{": return try object(depth: depth)
            case "[": return try list(close: "]", depth: depth)
            case "(": words += 1; return try list(close: ")", depth: depth)
            case "\"", "'", "`", "“", "”", "‘", "’": return try string()
            case "-", "+", ".", "0"..."9": return try number()
            default: return try word()
            }
        }

        /// Someone who has only typed "{name" so far has not written any JSON yet.
        private mutating func unfinished(_ parts: [String], _ depth: Int) throws {
            if parts.isEmpty, depth == 0 { throw Unreadable() }
            closed += 1
        }

        mutating func object(depth: Int) throws -> String {
            i += 1
            var parts: [String] = [], hasComma = true
            while true {
                let brokeLine = space()
                guard let c = current else { try unfinished(parts, depth); break }
                if c == "}" { if hasComma, !parts.isEmpty { trailing += 1 }; i += 1; break }
                if c == "]" { throw Unreadable() }
                if c == "," { if hasComma { trailing += 1 }; hasComma = true; i += 1; continue }
                if c == ".", peek(1) == ".", peek(2) == "." { i += 3; ellipses += 1; continue }
                let isGuessed = !hasComma
                if !hasComma { guard brokeLine || parts.count > 0 else { throw Unreadable() }; missing += 1 }
                let name: String
                // Python's u'name' and b'name'.
                if "ubr".unicodeScalars.contains(c), peek(1) == "'" || peek(1) == "\"" { i += 1; name = try string() }
                else if "\"'`“”‘’".unicodeScalars.contains(c) { name = try string() }
                else {
                    let start = i
                    while let c = current, c.properties.isAlphabetic || c.properties.numericType != nil || "_$-.@".unicodeScalars.contains(c) { i += 1 }
                    guard i > start else { throw Unreadable() }
                    name = DeveloperJSON.quoted(text(start..<i)); names += 1
                }
                space()
                // A name the text ends after is left out; there is no value to keep.
                // After a comma that was missing, the text more likely lacks a quote: say nothing then.
                guard current != nil || !isGuessed else { throw Unreadable() }
                guard let colon = current else { try unfinished(parts, depth); break }
                guard colon == ":" || colon == "=" else { throw Unreadable() }
                i += colon == "=" && peek(1) == ">" ? 2 : 1
                let remarks = comments
                space(before: .value)
                if current == nil {
                    // A remark that swallowed the value would lose it without a word.
                    guard comments == remarks, !isGuessed else { throw Unreadable() }
                }
                if current == nil { closed += 1; parts.append(name + ":null"); break }
                parts.append(name + ":" + (try value(depth: depth + 1)))
                hasComma = false
            }
            return "{" + parts.joined(separator: ",") + "}"
        }

        mutating func list(close: Unicode.Scalar, depth: Int) throws -> String {
            i += 1
            var parts: [String] = [], hasComma = true
            while true {
                space(before: .item)
                guard let c = current else { try unfinished(parts, depth); break }
                if c == close { if hasComma, !parts.isEmpty { trailing += 1 }; i += 1; break }
                if c == "}" { throw Unreadable() }
                if c == "," { if hasComma { trailing += 1 }; hasComma = true; i += 1; continue }
                if c == ".", peek(1) == ".", peek(2) == "." { i += 3; ellipses += 1; continue }
                if !hasComma { missing += 1 }
                parts.append(try value(depth: depth + 1))
                hasComma = false
            }
            return "[" + parts.joined(separator: ",") + "]"
        }

        mutating func string() throws -> String {
            let open = chars[i]
            let curly = "“”‘’".unicodeScalars.contains(open)
            let closers: [Unicode.Scalar] = "“”".unicodeScalars.contains(open) ? ["”", "“"] : curly ? ["’", "‘"] : [open]
            i += 1
            var body = String.UnicodeScalarView(), escaped = false, ended = false
            while let c = current {
                i += 1
                if closers.contains(c) { ended = true; break }
                if c == "\\" {
                    guard let next = current else { break }
                    i += 1
                    switch next {
                    case "\"", "\\", "/", "b", "f", "n", "r", "t": body.append(c); body.append(next)
                    case "u":
                        let digits = chars[i..<min(chars.count, i + 4)]
                        if digits.count == 4, digits.allSatisfy(\.properties.isASCIIHexDigit) { body.append(c); body.append(next) }
                        else { throw Unreadable() }
                    case "x":
                        let digits = chars[i..<min(chars.count, i + 2)]
                        guard digits.count == 2, digits.allSatisfy(\.properties.isASCIIHexDigit) else { throw Unreadable() }
                        body.append(contentsOf: "\\u00".unicodeScalars); escaped = true
                    case "\n": escaped = true
                    case "0": body.append(contentsOf: "\\u0000".unicodeScalars); escaped = true
                    case "'", "`": body.append(next)
                    default: body.append(next); escaped = true
                    }
                } else if c.value < 32 {
                    // A quote that never closes would swallow the rest of the document.
                    if c == "\n" || c == "\r", open != "`", endsLikeAField(body) { throw Unreadable() }
                    escaped = true
                    body.append(contentsOf: (c == "\n" ? "\\n" : c == "\r" ? "\\r" : c == "\t" ? "\\t" : String(format: "\\u%04x", c.value)).unicodeScalars)
                } else if c == "\"" { body.append("\\"); body.append(c) }
                else { body.append(c) }
            }
            if !ended { closed += 1 }
            if open != "\"" { quotes += 1 }
            if escaped { strings += 1 }
            return "\"" + String(body) + "\""
        }
        private func endsLikeAField(_ body: String.UnicodeScalarView) -> Bool { body.last == "," || body.last == "{" || body.last == "[" }

        mutating func number() throws -> String {
            let start = i
            while let c = current, c.isASCII, c.properties.isAlphabetic || c.properties.numericType != nil || "+-._".unicodeScalars.contains(c) { i += 1 }
            let raw = text(start..<i)
            if (try? DeveloperJSON.parse(raw)) != nil { return raw }
            numbers += 1
            var digits = raw.replacingOccurrences(of: "_", with: "")
            if digits.hasPrefix("+") { digits.removeFirst() }
            if ["Infinity", "-Infinity", "inf", "-inf", "nan"].contains(digits) { return "null" }
            if digits.hasSuffix("n") { digits.removeLast() }
            let magnitude = digits.hasPrefix("-") ? String(digits.dropFirst()) : digits
            let sign = digits.hasPrefix("-") ? "-" : ""
            for (prefix, radix) in [("0x", 16), ("0o", 8), ("0b", 2)] where magnitude.lowercased().hasPrefix(prefix) {
                guard let value = UInt64(magnitude.dropFirst(2), radix: radix) else { throw Unreadable() }
                return sign + String(value)
            }
            var fixed = magnitude
            if fixed.hasPrefix(".") { fixed = "0" + fixed }
            if fixed.hasSuffix(".") { fixed += "0" }
            if (try? DeveloperJSON.parse(sign + fixed)) != nil { return sign + fixed }
            // 007, 2026-12-25 and 1.2.3 are names for things; keep every character.
            return DeveloperJSON.quoted(raw)
        }

        mutating func word() throws -> String {
            let start = i
            while let c = current, c.properties.isAlphabetic || c.properties.numericType != nil || "_$.-".unicodeScalars.contains(c) { i += 1 }
            let word = text(start..<i)
            switch word {
            case "true", "false", "null": return word
            case "True", "TRUE": words += 1; return "true"
            case "False", "FALSE": words += 1; return "false"
            case "None", "undefined", "NaN", "Infinity", "NULL", "Null", "nil": words += 1; return "null"
            case "": throw Unreadable()
            default:
                // u'text', b"text": Python prefixes. A bare word becomes a string.
                if word.count == 1, let c = current, c == "'" || c == "\"" { return try string() }
                guard current == nil || current == "," || current == "}" || current == "]" || current!.properties.isWhitespace else { throw Unreadable() }
                quotes += 1
                return DeveloperJSON.quoted(word)
            }
        }

        private func text(_ range: Range<Int>) -> String {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: chars[range])
            return String(view)
        }
    }
}
