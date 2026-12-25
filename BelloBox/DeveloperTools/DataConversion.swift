import Foundation
import Yams

enum DataFormat: String, CaseIterable { case json = "JSON", yaml = "YAML", csv = "CSV" }
struct DataTable {
    let columns: [String]
    let rows: [[String]]
    let totalRows: Int
    var totalColumns: Int? = nil
}
enum DataConversion {
    static func detectFormat(_ text: String) -> DataFormat {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.hasPrefix("{") || input.hasPrefix("[") { return .json }
        let firstLine = input.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.hasPrefix("#") && !$0.isEmpty } ?? input
        if firstLine == "---" || firstLine.hasPrefix("- ") || firstLine.hasPrefix("%YAML")
            || firstLine.range(of: #"^(?:[\w.$/-]+|"[^"]*"|'[^']*')\s*:(?:\s|$)"#, options: .regularExpression) != nil { return .yaml }
        if CSVCodec.delimiter(of: input) != nil { return .csv }
        return input.contains(":") ? .yaml : .csv
    }
    static func run(_ text: String, from: DataFormat, to: DataFormat, delimiter: Character, inferTypes: Bool) throws -> WorkbenchResult {
        let result = try convert(text, from: from, to: to, delimiter: delimiter, inferTypes: inferTypes)
        return WorkbenchResult(text: result.text, status: to == .csv ? "Null/missing values become empty cells; nested values use JSON" : "Converted \(from.rawValue) → \(to.rawValue)",
                               table: result.table, notice: result.note)
    }
    static func convert(_ text: String, from: DataFormat, to: DataFormat, delimiter: Character = ",", inferTypes: Bool = false) throws -> (text: String, table: DataTable?, note: String?) {
        try UtilityLimits.check(text)
        let value: DeveloperJSON
        var note: String?
        switch from {
        case .json: (value, note) = try DeveloperJSON.read(text)
        case .csv: value = try CSVCodec.decode(text, delimiter: delimiter, inferTypes: inferTypes)
        case .yaml: value = try decodeYAML(text)
        }
        let result: String
        switch to {
        case .json: result = value.formatted()
        case .yaml: result = try unescapingEmoji(Yams.serialize(node: yamlNode(value), width: -1, allowUnicode: true))
        case .csv: result = try CSVCodec.encode(value, delimiter: delimiter)
        }
        return (result, table(value), note)
    }

    static func table(_ value: DeveloperJSON) -> DataTable? {
        guard case .array(let values) = value, !values.isEmpty,
              values.allSatisfy({ if case .object = $0 { return true }; return false }) else { return nil }
        let objects = values.map { value -> JSONObject in if case .object(let obj) = value { return obj }; return [:] }
        let columns = JSONObject.columns(of: objects)
        return DataTable(columns: Array(columns.prefix(30)), rows: objects.prefix(30).map { row in columns.prefix(30).map { row[$0]?.scalarText ?? "" } }, totalRows: values.count)
    }

    private static func yamlNode(_ value: DeveloperJSON) -> Node {
        switch value {
        case .null: return Node("null", Tag(.null))
        case .bool(let value): return Node(value ? "true" : "false", Tag(.bool))
        case .number(let value): return Node(value, Tag(value.contains(".") || value.lowercased().contains("e") ? .float : .int))
        case .string(let value):
            if value.contains("\n"), !value.contains("\r"), !value.contains("\\U"), value.range(of: #"[ \t]\n|[ \t]$|^\s|\t"#, options: .regularExpression) == nil { return Node(value, Tag(.str), .literal) }
            return Node(value, Tag(.str), yamlStyle(value))
        case .array(let values): return Node(values.map(yamlNode))
        case .object(let values): return Node(values.keys.map { (Node($0, Tag(.str), yamlStyle($0)), yamlNode(values[$0]!)) })
        }
    }

    /// libYAML writes 👍 as "\U0001F44D". A backslash of the text itself is always doubled there.
    private static func unescapingEmoji(_ yaml: String) throws -> String {
        guard yaml.contains("\\U") else { return yaml }
        let pattern = try NSRegularExpression(pattern: #"(?<!\\)((?:\\\\)*)\\U([0-9A-F]{8})"#), source = yaml as NSString
        var output = "", position = 0
        for match in pattern.matches(in: yaml, range: NSRange(location: 0, length: source.length)) {
            guard let scalar = UInt32(source.substring(with: match.range(at: 2)), radix: 16).flatMap(Unicode.Scalar.init) else { continue }
            output += source.substring(with: NSRange(location: position, length: match.range.location - position)) + source.substring(with: match.range(at: 1)) + String(Character(scalar))
            position = match.range.location + match.range.length
        }
        return output + source.substring(from: position)
    }

    /// Quotes only where a reader could take the text for something else.
    private static func yamlStyle(_ text: String) -> Node.Scalar.Style {
        guard text.range(of: #"^[A-Za-z_/][A-Za-z0-9_./@+=,()-]*(?: [A-Za-z0-9_./@+=,()&-]+)*$"#, options: .regularExpression) != nil,
              text.utf8.count <= 60, !["true", "false", "yes", "no", "on", "off", "null", "y", "n"].contains(text.lowercased()) else { return .doubleQuoted }
        return .plain
    }

    private static func decodeYAML(_ text: String) throws -> DeveloperJSON {
        // YAML 1.2-style scalar resolution: words such as "yes" and "on" stay strings.
        let resolver = try Resolver.basic
            .appending(.bool, "^(?:true|True|TRUE|false|False|FALSE)$")
            .appending(.null, "^(?:~|null|Null|NULL|)$")
            .appending(.int, "^[-+]?(?:[0-9]+|0x[0-9a-fA-F]+|0o[0-7]+|0b[01]+)$")
            .appending(.float, "^[-+]?(?:[0-9]+\\.[0-9]*|\\.[0-9]+|[0-9]+)(?:[eE][-+]?[0-9]+)?$")
        var documents: [Node] = []
        do {
            var sequence = try Yams.compose_all(yaml: text, resolver)
            while let document = sequence.next() { documents.append(document) }
            // The sequence ends quietly at a mistake and keeps the reason.
            if let error = sequence.error { throw error }
        } catch let error as YamlError { throw explain(error, in: text) }
        // A closing "---" starts a document that has nothing in it.
        while documents.count > 1, let last = documents.last?.scalar, last.string.isEmpty { documents.removeLast() }
        guard !documents.isEmpty else { throw UtilityError("Enter a YAML document.") }
        // Several documents, as in a Kubernetes manifest, become one list.
        if documents.count > 1 { return .array(try documents.map(json)) }
        return try json(documents[0])
    }

    /// The parser's reason in plain words, with the spot marked like a JSON mistake.
    private static func explain(_ error: YamlError, in text: String) -> UtilityError {
        let problem: String, mark: Mark
        switch error {
        case .scanner(_, let reason, let place, _), .parser(_, let reason, let place, _), .composer(_, let reason, let place, _): (problem, mark) = (reason, place)
        case .duplicatedKeysInMapping(let names, let context):
            return UtilityError("The name \(names.map { "“\($0)”" }.joined(separator: ", ")) is used twice in the same mapping (it starts at line \(context.mark.line)).")
        case .reader(let reason, _, _, _): return UtilityError("This YAML has a character that is not allowed (\(reason)).")
        default: return UtilityError("This YAML could not be read.")
        }
        let lines = text.components(separatedBy: .newlines), line = lines.indices.contains(mark.line - 1) ? lines[mark.line - 1] : ""
        let before = String(String.UnicodeScalarView(line.unicodeScalars.prefix(mark.column - 1))), after = String(line.unicodeScalars.dropFirst(mark.column - 1))
        let reason: String
        if after.hasPrefix("\t") || before.allSatisfy(\.isWhitespace) && before.contains("\t") { reason = "YAML is indented with spaces, not tabs" }
        else if problem.contains("mapping values are not allowed") { reason = "A colon is not expected here. Check the indentation, or put the text in quotes" }
        else if problem.contains("undefined alias") { reason = "This alias has no matching &anchor" }
        else if problem.contains("cannot start any token") { reason = "Text that starts with “\(after.prefix(1))” needs quotes" }
        else if problem.contains("unexpected end of stream") || mark.line > lines.count || line.isEmpty && mark.line == lines.count { reason = "The text ends before a quote or bracket is closed" }
        else if problem.contains("expected key") || problem.contains("block end") || problem.contains("'-' indicator") { reason = "This line does not fit the lines above it. Check its indentation" }
        else if problem.contains("expected ',' or") { reason = "A comma or a closing bracket is missing" }
        else { reason = problem.prefix(1).uppercased() + problem.dropFirst() }
        let excerpt = (before.count > 24 ? "…" : "") + before.suffix(24) + "▸" + after.prefix(16) + (after.count > 16 ? "…" : "")
        return UtilityError("Line \(mark.line), column \(mark.column): \(reason)." + (line.isEmpty ? "" : "\n" + excerpt))
    }

    private static func json(_ root: Node) throws -> DeveloperJSON {
        var anchors: [String: Node] = [:], visited = 0, collected = 0
        func collect(_ node: Node, depth: Int) throws {
            guard depth < 64 else { throw UtilityError("YAML nesting exceeds 64 levels.") }
            // Aliases arrive expanded, and a few lines of them can stand for billions of values.
            collected += 1
            guard collected <= 20_000 else { throw UtilityError("YAML exceeds the nesting or expanded-node limit. Check for recursive or heavily repeated aliases.") }
            if let anchor = node.anchor { anchors[anchor.rawValue] = node }
            switch node {
            case .mapping(let pairs): for pair in pairs { try collect(pair.value, depth: depth + 1) }
            case .sequence(let values): for value in values { try collect(value, depth: depth + 1) }
            default: break
            }
        }
        try collect(root, depth: 0)
        func convert(_ node: Node, depth: Int) throws -> DeveloperJSON {
            visited += 1
            guard depth < 64, visited <= 20_000 else { throw UtilityError("YAML exceeds the nesting or expanded-node limit. Check for recursive aliases.") }
            switch node {
            case .alias(let alias):
                guard let target = anchors[alias.anchor.rawValue] else { throw UtilityError("Unknown YAML alias: \(alias.anchor.rawValue)") }
                return try convert(target, depth: depth + 1)
            case .sequence(let values): return .array(try values.map { try convert($0, depth: depth + 1) })
            case .mapping(let pairs):
                var object = JSONObject(), inherited = JSONObject()
                for pair in pairs {
                    // 8080: web and true: yes are common keys; JSON spells them as text.
                    guard case .scalar(let key) = pair.key else { throw UtilityError("JSON needs simple property names; this YAML uses a list or a mapping as a key.") }
                    if key.string == "<<" {
                        let merged = try convert(pair.value, depth: depth + 1)
                        for source in merged.elements ?? [merged] {
                            guard case .object(let fields) = source else { throw UtilityError("A YAML merge key (<<) needs a mapping.") }
                            for (key, value) in fields where inherited[key] == nil { inherited[key] = value }
                        }
                        continue
                    }
                    guard object[key.string] == nil else { throw UtilityError("Duplicate YAML key: \(key.string.prefix(60))") }
                    object[key.string] = try convert(pair.value, depth: depth + 1)
                }
                // A field written here wins over the same field from a merge.
                for (key, value) in inherited where object[key] == nil { object[key] = value }
                return .object(object)
            case .scalar(let scalar):
                let tag = node.tag
                if tag == Tag(.str) { return .string(scalar.string) }
                if tag == Tag(.null) { return .null }
                if tag == Tag(.bool), let value = node.bool { return .bool(value) }
                if tag == Tag(.int) || tag == Tag(.float) {
                    var number = scalar.string
                    if number.hasPrefix("+") { number.removeFirst() }
                    if number.hasPrefix(".") { number = "0" + number }
                    if number.hasPrefix("-.") { number = "-0" + number.dropFirst() }
                    if number.hasSuffix(".") { number += "0" }
                    if let json = try? DeveloperJSON.parse(number), case .number = json { return json }
                    if let value = node.int { return .number(String(value)) }
                    throw UtilityError("This YAML number cannot be represented as JSON: \(scalar.string.prefix(60))")
                }
                throw UtilityError("Unsupported YAML tag: \(tag.rawValue)")
            }
        }
        return try convert(root, depth: 0)
    }
}

enum CSVCodec {
    static let rowLimit = 50_000
    /// The choices people see. Auto reads the first line and writes commas.
    static let separators: [(name: String, symbol: String)] = [("Auto", ""), ("Comma", ","), ("Tab", "\t"), ("Semicolon", ";"), ("Pipe", "|")]
    static func delimiter(named name: String?, in text: String) -> Character {
        separators.first { $0.name == name }?.symbol.first ?? delimiter(of: text) ?? ","
    }

    /// The separator the first line uses, outside quotes. Nothing for a single column.
    static func delimiter(of text: String) -> Character? {
        var counts: [Character: Int] = [:], quoted = false
        for char in text.drop(while: \.isWhitespace) {
            if char == "\"" { quoted.toggle() }
            else if quoted { continue }
            else if char.isNewline { break }
            else if ",\t;|".contains(char) { counts[char, default: 0] += 1 }
        }
        // A tie goes to the usual order: "a;b,c" is more likely comma-separated.
        return [",", "\t", ";", "|"].max { counts[$0, default: 0] < counts[$1, default: 0] }.flatMap { counts[$0] == nil ? nil : $0 }
    }

    static func rows(_ text: String, delimiter: Character = ",") throws -> [[String]] {
        let chars = Array(text.hasPrefix("\u{FEFF}") ? String(text.unicodeScalars.dropFirst()) : text), count = chars.count
        var rows: [[String]] = [], row: [String] = [], field = "", i = 0, quoted = false, closed = false
        func finishField() { row.append(field); field = ""; closed = false }
        func finishRow() {
            // An empty line is not a record, unless a lone "" says so.
            if row.isEmpty, field.isEmpty, !closed { return }
            finishField(); rows.append(row); row = []
        }
        while i < count {
            let char = chars[i]
            if quoted {
                if char == "\"" {
                    if i + 1 < count && chars[i + 1] == "\"" { field.append("\""); i += 1 }
                    else { quoted = false; closed = true }
                } else { field.append(char) }
            } else if char == delimiter { finishField() }
            else if char == "\n" || char == "\r\n" || char == "\r" {
                finishRow()
                if char == "\r" && i + 1 < count && chars[i + 1] == "\n" { i += 1 }
            } else if char == "\"" && field.isEmpty && !closed { quoted = true }
            else {
                // 5" pipe: a quote inside an unquoted field is just a character.
                guard !closed || char.isWhitespace else { throw UtilityError("Unexpected character after a quoted CSV field near character \(i + 1).") }
                if !closed { field.append(char) }
            }
            if i & 0xFFF == 0 { try Task.checkCancellation() }
            guard rows.count <= rowLimit, row.count <= 200 else { throw UtilityError("CSV supports up to \(rowLimit.formatted()) rows and 200 columns.") }
            i += 1
        }
        guard !quoted else { throw UtilityError("CSV has an unclosed quoted field.") }
        if !field.isEmpty || !row.isEmpty || closed { finishRow() }
        return rows
    }
    static func decode(_ text: String, delimiter: Character, inferTypes: Bool) throws -> DeveloperJSON {
        let rows = try rows(text, delimiter: delimiter)
        guard let headers = rows.first, !headers.isEmpty, headers.allSatisfy({ !$0.isEmpty }), Set(headers).count == headers.count else {
            throw UtilityError("The first CSV row must contain unique, non-empty column names.")
        }
        return .array(try rows.dropFirst().enumerated().map { index, row in
            guard row.count == headers.count else { throw UtilityError("CSV row \(index + 2) has \(row.count) fields; expected \(headers.count).") }
            return .object(JSONObject(uniqueKeysWithValues: zip(headers, row).map { key, value in
                if inferTypes, let parsed = try? DeveloperJSON.parse(value), !value.isEmpty {
                    switch parsed {
                    case .number, .bool, .null: return (key, parsed)
                    default: break
                    }
                }
                return (key, .string(value))
            }))
        })
    }
    static func escape(_ value: String, delimiter: Character) -> String {
        if value.contains(delimiter) || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
    static func encode(_ value: DeveloperJSON, delimiter: Character) throws -> String {
        guard case .array(let values) = value, !values.isEmpty else { throw UtilityError("CSV output requires a non-empty JSON array of objects.") }
        let objects = try values.map { value -> JSONObject in
            guard case .object(let object) = value else { throw UtilityError("Every CSV row must be a JSON object.") }
            return object
        }
        let columns = JSONObject.columns(of: objects)
        guard !columns.isEmpty, columns.count <= 200 else { throw UtilityError("CSV output needs 1–200 columns.") }
        let rows = [columns] + objects.map { object in columns.map { key in
            guard let value = object[key], value != .null else { return "" }
            return value.scalarText
        } }
        return rows.map { $0.map { escape($0, delimiter: delimiter) }.joined(separator: String(delimiter)) }.joined(separator: "\r\n")
    }
}
