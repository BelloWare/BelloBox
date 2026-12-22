import Foundation

struct UtilityError: LocalizedError, Equatable {
    let message: String
    /// The input is fine so far and only needs another part, such as a key.
    let isIncomplete: Bool
    init(_ message: String) { self.message = message; isIncomplete = false }
    init(incomplete message: String) { self.message = message; isIncomplete = true }
    var errorDescription: String? { message }
}

/// "1 item", "2 items".
func counted(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
    "\(count) \(count == 1 ? singular : plural ?? singular + "s")"
}

enum UtilityLimits {
    static let inputBytes = 512_000
    static func check(_ text: String) throws {
        guard text.utf8.count <= inputBytes else { throw UtilityError("Use up to 500 KB of text at a time.") }
        try Task.checkCancellation()
    }
}

/// Keeps number lexemes intact: formatting IDs must never round them through Double.
indirect enum DeveloperJSON: Equatable {
    case null, bool(Bool), string(String), number(String)
    case array([DeveloperJSON]), object([String: DeveloperJSON])

    static func parse(_ text: String) throws -> DeveloperJSON {
        try UtilityLimits.check(text)
        var parser = Parser(bytes: Array(text.utf8))
        let value = try parser.value(depth: 0)
        parser.whitespace()
        guard parser.index == parser.bytes.count else { throw parser.error("Unexpected content after JSON") }
        return value
    }

    var scalarText: String {
        if case let .string(value) = self { return value }
        return formatted(pretty: false)
    }

    func formatted(pretty: Bool = true, depth: Int = 0) -> String {
        let pad = String(repeating: "  ", count: depth)
        func collection(_ values: [String], _ open: String, _ close: String) -> String {
            guard !values.isEmpty else { return open + close }
            if !pretty { return open + values.joined(separator: ",") + close }
            return open + "\n" + values.map { pad + "  " + $0 }.joined(separator: ",\n") + "\n" + pad + close
        }
        switch self {
        case .null: return "null"
        case .bool(let value): return value ? "true" : "false"
        case .number(let value): return value
        case .string(let value): return Self.quoted(value)
        case .array(let values): return collection(values.map { $0.formatted(pretty: pretty, depth: depth + 1) }, "[", "]")
        case .object(let values):
            return collection(values.keys.sorted().map {
                Self.quoted($0) + (pretty ? ": " : ":") + values[$0]!.formatted(pretty: pretty, depth: depth + 1)
            }, "{", "}")
        }
    }

    /// Lays the text out again and changes nothing else: key order, numbers and escapes
    /// stay as written. The text must already have been parsed.
    static func reformatted(_ text: String, pretty: Bool = true) -> String {
        var output: [UInt8] = [], depth = 0, inString = false, escaped = false, justOpened = false
        output.reserveCapacity(text.utf8.count * 2)
        func newLine() { if pretty { output.append(10); output.append(contentsOf: repeatElement(32, count: depth * 2)) } }
        for byte in text.utf8 {
            if inString {
                output.append(byte)
                if escaped { escaped = false } else if byte == 92 { escaped = true } else if byte == 34 { inString = false }
                continue
            }
            if [9, 10, 13, 32].contains(byte) { continue }
            let closes = byte == 93 || byte == 125
            if closes { depth -= 1 }
            // An empty collection stays on one line.
            if closes != justOpened { if closes || justOpened { newLine() } }
            justOpened = false
            output.append(byte)
            switch byte {
            case 34: inString = true
            case 91, 123: depth += 1; justOpened = true
            case 44: newLine()
            case 58: if pretty { output.append(32) }
            default: break
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    static func quoted(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return String(decoding: try! encoder.encode(value), as: UTF8.self)
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0
        var current: UInt8? { index < bytes.count ? bytes[index] : nil }
        mutating func whitespace() { while let c = current, [9, 10, 13, 32].contains(c) { index += 1 } }
        func error(_ text: String) -> UtilityError {
            let prefix = bytes.prefix(index)
            let line = prefix.filter { $0 == 10 }.count + 1
            let start = (prefix.lastIndex(of: 10) ?? -1) + 1
            let before = String(decoding: bytes[start..<index], as: UTF8.self)
            let end = bytes[index...].prefix(80).firstIndex { $0 == 10 || $0 == 13 } ?? min(bytes.count, index + 80)
            let after = String(decoding: bytes[index..<end], as: UTF8.self)
            let excerpt = (before.count > 24 ? "…" : "") + before.suffix(24) + "▸" + after.prefix(16) + (after.count > 16 ? "…" : "")
            return UtilityError("\(text) at line \(line), column \(before.count + 1).\(hint.map { " " + $0 } ?? "")" + (bytes.isEmpty ? "" : "\n" + excerpt))
        }
        /// What usually causes the mistake at this position, in plain words.
        private var hint: String? {
            guard let current else { return bytes.isEmpty ? nil : "The text ends too early." }
            let previous = bytes[..<index].last { ![9, 10, 13, 32].contains($0) }
            if previous == 44, current == 93 || current == 125 { return "Remove the comma before it." }
            if current == 39 { return "Use double quotes, not single quotes." }
            if current == 47 { return "JSON has no comments." }
            if previous == 34 || previous == 93 || previous == 125 || previous.map({ (48...57).contains($0) }) == true, current == 34 || current == 123 || current == 91 { return "A comma may be missing." }
            if (65...90).contains(current) || (97...122).contains(current) || current == 95 { return "Text and names need double quotes." }
            return nil
        }
        mutating func consume(_ byte: UInt8) -> Bool {
            whitespace()
            guard current == byte else { return false }
            index += 1
            return true
        }
        mutating func value(depth: Int) throws -> DeveloperJSON {
            guard depth < 64 else { throw error("JSON nesting exceeds 64 levels") }
            whitespace()
            switch current ?? 0 {
            case 34: return .string(try string())
            case 123:
                index += 1
                var values: [String: DeveloperJSON] = [:]
                if consume(125) { return .object(values) }
                repeat {
                    whitespace()
                    guard current == 34 else { throw error("Expected a quoted property name") }
                    let start = index, key = try string()
                    guard values[key] == nil else { index = start; throw error("Duplicate property \(Self.keyDescription(key))") }
                    guard consume(58) else { throw error("Expected ':'") }
                    values[key] = try value(depth: depth + 1)
                    if consume(125) { return .object(values) }
                    guard consume(44) else { throw error("Expected ',' or '}'") }
                } while true
            case 91:
                index += 1
                var values: [DeveloperJSON] = []
                if consume(93) { return .array(values) }
                repeat {
                    values.append(try value(depth: depth + 1))
                    if consume(93) { return .array(values) }
                    guard consume(44) else { throw error("Expected ',' or ']'") }
                } while true
            case 116: try literal("true"); return .bool(true)
            case 102: try literal("false"); return .bool(false)
            case 110: try literal("null"); return .null
            case 45, 48...57:
                let start = index
                if current == 45 { index += 1 }
                if current == 48 { index += 1 }
                else { try digits() }
                if current == 46 { index += 1; try digits() }
                if current == 101 || current == 69 {
                    index += 1
                    if current == 43 || current == 45 { index += 1 }
                    try digits()
                }
                return .number(String(decoding: bytes[start..<index], as: UTF8.self))
            default: throw error("Expected a JSON value")
            }
        }
        static func keyDescription(_ key: String) -> String { String(key.prefix(60)) }
        mutating func digits() throws {
            let start = index
            while let c = current, (48...57).contains(c) { index += 1 }
            guard index > start else { throw error("Expected a digit") }
        }
        mutating func literal(_ text: String) throws {
            let expected = Array(text.utf8)
            guard bytes.dropFirst(index).starts(with: expected) else { throw error("Expected \(text)") }
            index += expected.count
        }
        mutating func string() throws -> String {
            let start = index
            index += 1
            var escaped = false
            while let c = current {
                index += 1
                if !escaped && c == 34 {
                    do { return try JSONDecoder().decode(String.self, from: Data(bytes[start..<index])) }
                    catch { throw self.error("Invalid JSON string or escape") }
                }
                if c < 32 { throw error("Unescaped control character") }
                if escaped { escaped = false }
                else if c == 92 { escaped = true }
            }
            throw error("Unclosed string")
        }
    }
}
