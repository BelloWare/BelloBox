import Foundation

/// Types for the shape of a JSON document, in the languages people paste them into.
/// Names come from the fields: "users" holds User, not RootField1.
enum JSONCodeTool {
    static let languages = ["TypeScript", "Swift", "Kotlin", "Go", "Python", "Rust"]

    fileprivate indirect enum Shape: Equatable {
        case bool, integer, double, decimal, string, null, any
        case array(Shape), object([Field]), map(Shape), nullable(Shape)
    }
    fileprivate struct Field: Equatable { let key: String; var shape: Shape; var isMissing = false }

    static func generate(_ value: DeveloperJSON, language: String, name: String) throws -> String {
        guard name.range(of: "^[A-Z][A-Za-z0-9_]{0,63}$", options: .regularExpression) == name.startIndex..<name.endIndex,
              !reservedTypes.contains(name) else { throw UtilityError("Use a unique type name starting with a capital letter (letters, digits, underscores; up to 64 characters).") }
        var budget = 5_000
        let shape = try infer(value, budget: &budget)
        var printer = Printer(language: language, names: TypeNames(root: name))
        let root: String
        if case .object = shape { root = try printer.type(shape, hint: name, parent: "") }
        else { root = try printer.type(shape, hint: singular(name) == name ? name + "Item" : singular(name), parent: name) }
        return printer.document(root: root, name: name)
    }

    // MARK: Inference

    private static func infer(_ value: DeveloperJSON, budget: inout Int) throws -> Shape {
        budget -= 1; guard budget >= 0 else { throw UtilityError("Infer types from up to 5,000 JSON values at a time.") }
        try Task.checkCancellation()
        switch value {
        case .null: return .null
        case .bool: return .bool
        case .string: return .string
        case .number(let text):
            if !text.contains(where: { ".eE".contains($0) }) { return Int64(text) == nil ? .decimal : .integer }
            return text.filter(\.isNumber).drop { $0 == "0" }.count > 15 ? .decimal : .double
        case .array(let array):
            guard array.count <= 2_000 else { throw UtilityError("Use at most 2,000 samples in one array.") }
            var shape: Shape?
            for child in array { let next = try infer(child, budget: &budget); shape = shape.map { merge($0, next) } ?? next }
            return .array(shape ?? .any)
        case .object(let object):
            guard object.count <= 200 else { throw UtilityError("Use at most 200 fields per object.") }
            var fields: [Field] = []
            for (key, value) in object { fields.append(Field(key: key, shape: try infer(value, budget: &budget))) }
            // {"2026-01-01": …, "2026-01-02": …} is a table by date, not a type with those fields.
            let isTable = fields.count >= 2 && fields.allSatisfy { $0.key.range(of: #"^(?:\d+|\d{4}-\d{2}(?:-\d{2})?|[0-9a-fA-F]{8}-[0-9a-fA-F-]{27})$"#, options: .regularExpression) != nil }
            if isTable { return .map(fields.dropFirst().reduce(fields[0].shape) { merge($0, $1.shape) }) }
            return .object(fields)
        }
    }

    private static func optional(_ value: Shape) -> Shape { switch value { case .null, .nullable, .any: return value; default: return .nullable(value) } }
    private static func merge(_ a: Shape, _ b: Shape) -> Shape {
        if a == b { return a }
        switch (a, b) {
        case (.null, _): return optional(b)
        case (_, .null): return optional(a)
        case (.nullable(let a), .nullable(let b)): return optional(merge(a, b))
        case (.nullable(let a), _): return optional(merge(a, b))
        case (_, .nullable(let b)): return optional(merge(a, b))
        case (.integer, .double), (.double, .integer): return .double
        case (.decimal, .integer), (.decimal, .double), (.integer, .decimal), (.double, .decimal): return .decimal
        // An empty list says nothing about what others hold.
        case (.array(.any), .array), (.array, .array(.any)): return a == .array(.any) ? b : a
        case (.array(let a), .array(let b)): return .array(merge(a, b))
        case (.map(let a), .map(let b)): return .map(merge(a, b))
        case (.object(let a), .object(let b)):
            // The first sample sets the order; fields it lacks follow.
            let left = Set(a.map(\.key)), right = Dictionary(uniqueKeysWithValues: b.map { ($0.key, $0) })
            return .object(a.map { field in
                guard let other = right[field.key] else { return Field(key: field.key, shape: field.shape, isMissing: true) }
                return Field(key: field.key, shape: merge(field.shape, other.shape), isMissing: field.isMissing || other.isMissing)
            } + b.filter { !left.contains($0.key) }.map { Field(key: $0.key, shape: $0.shape, isMissing: true) })
        default: return .any
        }
    }

    // MARK: Names

    /// Names that already mean something in one of the languages.
    private static let reservedTypes: Set<String> = ["String", "Double", "Decimal", "Bool", "Boolean", "Int", "Integer", "Float", "Number", "Long", "Array", "List", "Map", "Set", "Dictionary", "Dict", "Object", "Optional", "Option",
        "Some", "None", "Any", "Self", "Type", "JSONValue", "JsonElement", "Value", "Vec", "Box", "Date", "Data", "Error", "Result", "Record", "Function", "Symbol", "Promise", "URL", "UUID", "Character", "Never", "Void", "Unit", "Nothing", "Codable", "CodingKey", "CodingKeys", "Decoder", "Encoder", "Protocol", "TypedDict", "NotRequired", "True", "False", "HashMap", "Serializable"]

    fileprivate static func singular(_ word: String) -> String {
        let lower = word.lowercased()
        if lower.hasSuffix("ies"), word.count > 4 { return word.dropLast(3) + "y" }
        if ["sses", "shes", "ches", "xes", "zes"].contains(where: lower.hasSuffix) { return String(word.dropLast(2)) }
        if lower.hasSuffix("s"), !["ss", "us", "is", "news", "series", "species", "as"].contains(where: lower.hasSuffix), word.count > 2 { return String(word.dropLast()) }
        return word
    }
    fileprivate static func pascal(_ key: String) -> String {
        let plain = key.folding(options: .diacriticInsensitive, locale: nil)
        let words = CaseConverter.words(in: plain).map { $0.unicodeScalars.filter { $0.isASCII }.map(String.init).joined() }.filter { !$0.isEmpty }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined()
    }

    fileprivate struct TypeNames {
        private var used: [String: Shape] = [:]
        private let root: String
        init(root: String) { self.root = root }
        /// The same shape under the same name is one type; another shape gets its parent's name in front.
        mutating func name(for shape: Shape, hint: String, parent: String) -> (name: String, isNew: Bool) {
            var base = hint.isEmpty || hint.first?.isNumber == true ? "Item" + hint : hint
            if base.utf8.count > 48 { base = String(base.prefix(48)) }
            var candidates = [base]
            if JSONCodeTool.reservedTypes.contains(base) { candidates = [parent + base, base + "Info"] } else if !parent.isEmpty, parent != base { candidates.append(parent + base) }
            for candidate in candidates where !JSONCodeTool.reservedTypes.contains(candidate) {
                if used[candidate] == shape { return (candidate, false) }
                if used[candidate] == nil, candidate != root || parent.isEmpty { used[candidate] = shape; return (candidate, true) }
            }
            var number = 2
            while used["\(base)\(number)"] != nil { number += 1 }
            used["\(base)\(number)"] = shape
            return ("\(base)\(number)", true)
        }
    }

    // MARK: Printing

    fileprivate struct Printer {
        let language: String
        var names: TypeNames
        private var declarations: [String] = [], usesAny = false, usesDecimal = false, usesMissing = false

        init(language: String, names: TypeNames) { self.language = language; self.names = names }

        mutating func type(_ shape: Shape, hint: String, parent: String) throws -> String {
            switch shape {
            case .bool: return ["TypeScript": "boolean", "Swift": "Bool", "Kotlin": "Boolean"][language] ?? "bool"
            case .integer: return ["TypeScript": "number", "Swift": "Int", "Kotlin": "Long", "Go": "int64", "Rust": "i64"][language] ?? "int"
            case .double: return ["TypeScript": "number", "Swift": "Double", "Kotlin": "Double", "Go": "float64", "Rust": "f64"][language] ?? "float"
            case .decimal:
                usesDecimal = true
                return ["TypeScript": "number", "Swift": "Decimal", "Kotlin": "Double", "Go": "json.Number", "Rust": "serde_json::Number"][language] ?? "int | float"
            case .string: return language == "Python" ? "str" : ["TypeScript", "Go"].contains(language) ? "string" : "String"
            case .any, .null:
                usesAny = true
                return ["TypeScript": shape == .null ? "null" : "unknown", "Swift": shape == .null ? "JSONValue?" : "JSONValue", "Kotlin": shape == .null ? "JsonElement?" : "JsonElement", "Go": "any", "Python": shape == .null ? "None" : "Any", "Rust": "serde_json::Value"][language]!
            case .nullable(let inner):
                let type = try type(inner, hint: hint, parent: parent)
                switch language {
                case "TypeScript": return "\(type) | null"
                case "Python": return "\(type) | None"
                case "Go": return type.hasPrefix("[]") || type.hasPrefix("map") || type == "any" ? type : "*" + type
                case "Rust": return "Option<\(type)>"
                default: return type + "?"
                }
            case .array(let child):
                let type = try type(child, hint: JSONCodeTool.singular(hint), parent: parent)
                switch language {
                case "TypeScript": return type.contains(" ") ? "(\(type))[]" : type + "[]"
                case "Swift": return "[\(type)]"
                case "Go": return "[]" + type
                case "Python": return "list[\(type)]"
                case "Rust": return "Vec<\(type)>"
                default: return "List<\(type)>"
                }
            case .map(let child):
                let type = try type(child, hint: JSONCodeTool.singular(hint), parent: parent)
                switch language {
                case "TypeScript": return "Record<string, \(type)>"
                case "Swift": return "[String: \(type)]"
                case "Go": return "map[string]" + type
                case "Python": return "dict[str, \(type)]"
                case "Rust": return "std::collections::HashMap<String, \(type)>"
                default: return "Map<String, \(type)>"
                }
            case .object(let fields):
                let (name, isNew) = names.name(for: shape, hint: hint, parent: parent)
                guard isNew else { return name }
                guard declarations.count < 300 else { throw UtilityError("The inferred model exceeds 300 types.") }
                // The type is listed before the types it uses.
                let place = declarations.count
                declarations.append("")
                var rows: [(field: Field, type: String)] = []
                for field in fields { rows.append((field, try type(field.shape, hint: JSONCodeTool.pascal(field.key), parent: name))) }
                declarations[place] = declaration(name, rows)
                return name
            }
        }

        private static let keywords: [String: Set<String>] = [
            "Swift": ["as", "associatedtype", "break", "case", "catch", "class", "continue", "default", "defer", "deinit", "do", "else", "enum", "extension", "fallthrough", "false", "fileprivate", "for", "func", "guard", "if", "import", "in", "init", "inout", "internal", "is", "let", "nil", "operator", "private", "protocol", "public", "repeat", "return", "self", "static", "struct", "subscript", "super", "switch", "throw", "throws", "true", "try", "typealias", "var", "where", "while"],
            "Kotlin": ["as", "break", "class", "continue", "do", "else", "false", "for", "fun", "if", "in", "interface", "is", "null", "object", "package", "return", "super", "this", "throw", "true", "try", "typealias", "typeof", "val", "var", "when", "while"],
            "Rust": ["as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum", "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return", "self", "static", "struct", "super", "trait", "true", "type", "unsafe", "use", "where", "while", "abstract", "become", "box", "do", "final", "macro", "override", "priv", "try", "typeof", "unsized", "virtual", "yield"],
            "Python": ["False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with", "yield"]]

        /// A property name in the language's own style, unique in its type.
        private func property(_ key: String, _ index: Int, _ used: inout Set<String>) -> String {
            let words = CaseConverter.words(in: key.folding(options: .diacriticInsensitive, locale: nil)).map { $0.filter(\.isASCII) }.filter { !$0.isEmpty }
            var name: String
            switch language {
            case "Rust": name = words.map { $0.lowercased() }.joined(separator: "_")
            case "Go":
                let initialisms: Set = ["ID", "URL", "URI", "API", "HTTP", "HTTPS", "JSON", "XML", "HTML", "SQL", "IP", "UUID", "TTL", "UI", "CPU"]
                name = words.map { initialisms.contains($0.uppercased()) ? $0.uppercased() : $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined()
            default: name = (words.first?.lowercased() ?? "") + words.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined()
            }
            if name.isEmpty { name = language == "Go" ? "Field\(index + 1)" : "field\(index + 1)" }
            if name.first?.isNumber == true { name = (language == "Go" ? "N" : "n") + name }
            while used.contains(name) { name += language == "Rust" ? "_\(index + 1)" : "\(index + 1)" }
            used.insert(name)
            guard Self.keywords[language]?.contains(name) == true else { return name }
            // self cannot be escaped in Swift or Rust.
            if name == "self" || language == "Rust" { return name + "_" }
            return "`\(name)`"
        }

        private mutating func declaration(_ name: String, _ rows: [(field: Field, type: String)]) -> String {
            var used = Set<String>()
            func quoted(_ text: String) -> String { DeveloperJSON.quoted(text) }
            func isPlain(_ key: String) -> Bool { key.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) == key.startIndex..<key.endIndex }
            switch language {
            case "TypeScript":
                if rows.isEmpty { return "export type \(name) = Record<string, unknown>;" }
                return "export interface \(name) {\n" + rows.map { "  \(isPlain($0.field.key) ? $0.field.key : quoted($0.field.key))\($0.field.isMissing ? "?" : ""): \($0.type);" }.joined(separator: "\n") + "\n}"
            case "Swift":
                if rows.isEmpty { return "struct \(name): Codable {}" }
                let properties = rows.enumerated().map { (property($1.field.key, $0, &used), $1) }
                var lines = properties.map { "    let \($0): \($1.type)\($1.field.isMissing && !$1.type.hasSuffix("?") ? "?" : "")" }
                if properties.contains(where: { $0.trimmingCharacters(in: ["`"]) != $1.field.key }) {
                    lines += ["", "    enum CodingKeys: String, CodingKey {"]
                    lines += properties.map { $0.trimmingCharacters(in: ["`"]) == $1.field.key ? "        case \($0)" : "        case \($0) = \(TextUtility.swiftLiteral($1.field.key))" } + ["    }"]
                }
                return "struct \(name): Codable {\n" + lines.joined(separator: "\n") + "\n}"
            case "Kotlin":
                if rows.isEmpty { return "@Serializable\nclass \(name)" }
                return "@Serializable\ndata class \(name)(\n" + rows.enumerated().map { index, row in
                    let property = property(row.field.key, index, &used), literal = quoted(row.field.key).replacingOccurrences(of: "$", with: "\\$")
                    let rename = property.trimmingCharacters(in: ["`"]) == row.field.key ? "" : "@SerialName(\(literal)) "
                    let type = row.field.isMissing && !row.type.hasSuffix("?") ? row.type + "?" : row.type
                    return "    \(rename)val \(property): \(type)\(row.field.isMissing ? " = null" : "")"
                }.joined(separator: ",\n") + "\n)"
            case "Go":
                if rows.isEmpty { return "type \(name) struct{}" }
                let cells = rows.enumerated().map { index, row -> (String, String, String) in
                    let type = row.field.isMissing && !["*", "[", "m", "a"].contains(row.type.prefix(1)) ? "*" + row.type : row.type
                    let tag = "json:\(quoted(row.field.key + (row.field.isMissing ? ",omitempty" : "")))"
                    return (property(row.field.key, index, &used), type, tag.contains("`") ? quoted(tag) : "`\(tag)`")
                }
                // Columns as gofmt aligns them.
                let first = cells.map(\.0.count).max()!, second = cells.map(\.1.count).max()!
                func pad(_ text: String, _ width: Int) -> String { text + String(repeating: " ", count: width - text.count) }
                return "type \(name) struct {\n" + cells.map { "\t\(pad($0.0, first)) \(pad($0.1, second)) \($0.2)" }.joined(separator: "\n") + "\n}"
            case "Python":
                let types = rows.map { row -> String in
                    if row.field.isMissing { usesMissing = true }
                    return row.field.isMissing ? "NotRequired[\(row.type)]" : row.type
                }
                if rows.isEmpty { return "class \(name)(TypedDict):\n    pass" }
                guard rows.allSatisfy({ isPlain($0.field.key) && !$0.field.key.hasPrefix("__") && Self.keywords["Python"]?.contains($0.field.key) == false }) else {
                    return "\(name) = TypedDict(\(quoted(name)), {\n" + zip(rows, types).map { "    \(quoted($0.field.key)): \($1)," }.joined(separator: "\n") + "\n})"
                }
                return "class \(name)(TypedDict):\n" + zip(rows, types).map { "    \($0.field.key): \($1)" }.joined(separator: "\n")
            default: // Rust
                let derive = "#[derive(Debug, Clone, Serialize, Deserialize)]\n"
                if rows.isEmpty { return derive + "pub struct \(name) {}" }
                return derive + "pub struct \(name) {\n" + rows.enumerated().map { index, row in
                    let property = property(row.field.key, index, &used)
                    var attributes = property == row.field.key ? [] : ["rename = \(quoted(row.field.key))"]
                    if row.field.isMissing { attributes.append("skip_serializing_if = \"Option::is_none\"") }
                    let type = row.field.isMissing && !row.type.hasPrefix("Option<") ? "Option<\(row.type)>" : row.type
                    return (attributes.isEmpty ? "" : "    #[serde(\(attributes.joined(separator: ", ")))]\n") + "    pub \(property): \(type),"
                }.joined(separator: "\n") + "\n}"
            }
        }

        func document(root: String, name: String) -> String {
            var types = declarations, head: [String] = []
            if root != name {
                let alias: String
                switch language {
                case "TypeScript": alias = "export type \(name) = \(root);"
                case "Go": alias = "type \(name) \(root)"
                case "Python": alias = "\(name) = \(root)"
                case "Rust": alias = "pub type \(name) = \(root);"
                default: alias = "typealias \(name) = \(root)"
                }
                types.insert(alias, at: 0)
            }
            switch language {
            case "Swift":
                if usesDecimal { head = ["import Foundation"] }
                if usesAny { types.append(JSONCodeTool.jsonValueHelper); head = ["import Foundation"] }
            case "Kotlin":
                head = [declarations.contains { $0.contains("@SerialName") } ? "import kotlinx.serialization.SerialName" : nil, "import kotlinx.serialization.Serializable", usesAny ? "import kotlinx.serialization.json.JsonElement" : nil].compactMap { $0 }
            case "Go": head = ["package main"] + (usesDecimal ? ["", "import \"encoding/json\""] : [])
            case "Python":
                // A type must exist before another one mentions it.
                types.reverse()
                let imports = [usesAny && types.contains { $0.contains("Any") } ? "Any" : nil, usesMissing ? "NotRequired" : nil, declarations.isEmpty ? nil : "TypedDict"].compactMap { $0 }
                head = imports.isEmpty ? [] : ["from typing import " + imports.joined(separator: ", ")]
            case "Rust": head = declarations.isEmpty ? [] : ["use serde::{Deserialize, Serialize};"]
            default: break
            }
            return ((head.isEmpty ? [] : [head.joined(separator: "\n")]) + types).joined(separator: language == "Python" ? "\n\n\n" : "\n\n")
        }
    }

    private static let jsonValueHelper = """
    /// A value whose type differs between the samples.
    indirect enum JSONValue: Codable {
        case null, bool(Bool), number(Decimal), string(String)
        case array([JSONValue]), object([String: JSONValue])
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .null }
            else if let v = try? c.decode(Bool.self) { self = .bool(v) }
            else if let v = try? c.decode(Decimal.self) { self = .number(v) }
            else if let v = try? c.decode(String.self) { self = .string(v) }
            else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
            else { self = .object(try c.decode([String: JSONValue].self)) }
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .null: try c.encodeNil()
            case .bool(let v): try c.encode(v)
            case .number(let v): try c.encode(v)
            case .string(let v): try c.encode(v)
            case .array(let v): try c.encode(v)
            case .object(let v): try c.encode(v)
            }
        }
    }
    """
}
