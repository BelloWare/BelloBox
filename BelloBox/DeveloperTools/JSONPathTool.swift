import Foundation

/// Finds values by path: JSON Pointer (/users/0), JSONPath ($.users[*].name)
/// and the everyday part of jq (.users[].name) in one field.
enum JSONPathTool {
    struct Match { let path: String; let value: DeveloperJSON }

    static func isPointer(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || text.hasPrefix("/") || text.hasPrefix("#")
    }

    static func run(_ json: DeveloperJSON, path raw: String) throws -> WorkbenchResult {
        if isPointer(raw) { return WorkbenchResult(text: try JSONPointerTool.resolve(json, pointer: raw.trimmingCharacters(in: .whitespaces)).formatted(), status: raw.isEmpty ? "The whole document · type a path to narrow it" : "One value by JSON pointer · numbers preserved") }
        var reader = Reader(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        let steps = try reader.path()
        var budget = 200_000
        let matches = try evaluate(steps, from: [Match(path: "$", value: json)], root: json, budget: &budget)
        let isSingle = steps.allSatisfy { if case .names(let names) = $0 { return names.count == 1 }; if case .indexes(let indexes) = $0 { return indexes.count == 1 }; return false }
        guard !matches.isEmpty else { throw UtilityError(isSingle ? missing(steps, in: json) : "Nothing in this document matches the path.") }
        if isSingle { return WorkbenchResult(text: matches[0].value.formatted(), status: "One value · \(matches[0].path)") }
        return WorkbenchResult(text: DeveloperJSON.array(matches.map(\.value)).formatted(), status: "\(counted(matches.count, "match", "matches")) · first at \(matches[0].path)")
    }

    // MARK: Steps

    fileprivate indirect enum Step {
        case names([String]), indexes([Int]), slice(Int?, Int?, Int), all, filter(Condition), descend
    }
    fileprivate indirect enum Condition {
        case or(Condition, Condition), and(Condition, Condition), not(Condition), exists(Operand), compare(Operand, String, Operand)
    }
    fileprivate enum Operand { case path(fromRoot: Bool, [Step]), literal(DeveloperJSON) }

    private static func evaluate(_ steps: [Step], from start: [Match], root: DeveloperJSON, budget: inout Int) throws -> [Match] {
        var matches = start
        for step in steps {
            var next: [Match] = []
            func add(_ match: Match) throws {
                budget -= 1
                guard budget > 0 else { throw UtilityError("This path visits more than 200,000 values. Make it more specific.") }
                next.append(match)
            }
            func children(_ match: Match) throws {
                if case .object(let object) = match.value { for (key, value) in object { try add(Match(path: match.path + label(key), value: value)) } }
                if case .array(let array) = match.value { for (index, value) in array.enumerated() { try add(Match(path: match.path + "[\(index)]", value: value)) } }
            }
            for match in matches {
                try Task.checkCancellation()
                switch step {
                case .names(let names):
                    for name in names {
                        if case .object(let object) = match.value, let value = object[name] { try add(Match(path: match.path + label(name), value: value)) }
                    }
                case .indexes(let indexes):
                    guard case .array(let array) = match.value else { continue }
                    for index in indexes {
                        let place = index < 0 ? array.count + index : index
                        if array.indices.contains(place) { try add(Match(path: match.path + "[\(place)]", value: array[place])) }
                    }
                case .slice(let from, let to, let stride):
                    guard case .array(let array) = match.value else { continue }
                    func bound(_ value: Int?, _ fallback: Int) -> Int { value.map { min(array.count, max(0, $0 < 0 ? array.count + $0 : $0)) } ?? fallback }
                    if stride > 0 {
                        for place in Swift.stride(from: bound(from, 0), to: bound(to, array.count), by: stride) { try add(Match(path: match.path + "[\(place)]", value: array[place])) }
                    } else {
                        let first = from.map { min(array.count - 1, $0 < 0 ? array.count + $0 : $0) } ?? array.count - 1, last = to.map { max(-1, $0 < 0 ? array.count + $0 : $0) } ?? -1
                        for place in Swift.stride(from: first, to: last, by: stride) where place >= 0 { try add(Match(path: match.path + "[\(place)]", value: array[place])) }
                    }
                case .all: try children(match)
                case .descend:
                    var queue = [match]
                    // Depth first, parents before children, as the document reads.
                    while let current = queue.popLast() {
                        try add(current)
                        let before = next.count
                        try children(current)
                        queue += next[before...].reversed()
                        next.removeSubrange(before...)
                    }
                case .filter(let condition):
                    let before = next.count
                    try children(match)
                    let candidates = Array(next[before...])
                    next.removeSubrange(before...)
                    for candidate in candidates where try holds(condition, candidate, root: root, budget: &budget) { next.append(candidate) }
                }
            }
            matches = next
        }
        return matches
    }

    private static func holds(_ condition: Condition, _ match: Match, root: DeveloperJSON, budget: inout Int) throws -> Bool {
        func values(_ operand: Operand) throws -> [DeveloperJSON] {
            switch operand {
            case .literal(let value): return [value]
            case .path(let fromRoot, let steps): return try evaluate(steps, from: [Match(path: "", value: fromRoot ? root : match.value)], root: root, budget: &budget).map(\.value)
            }
        }
        switch condition {
        case .or(let a, let b): return try holds(a, match, root: root, budget: &budget) || holds(b, match, root: root, budget: &budget)
        case .and(let a, let b): return try holds(a, match, root: root, budget: &budget) && holds(b, match, root: root, budget: &budget)
        case .not(let a): return try !holds(a, match, root: root, budget: &budget)
        case .exists(let operand): return try !values(operand).isEmpty
        case .compare(let left, let sign, let right):
            let a = try values(left).first, b = try values(right).first
            func isEqual() -> Bool {
                guard let a, let b else { return a == nil && b == nil }
                if case .number(let x) = a, case .number(let y) = b { return x == y || order(x, y) == .equal }
                return a == b
            }
            switch sign {
            case "==": return isEqual()
            case "!=": return !isEqual()
            default:
                let order: ComparisonResultOrder
                if case .number(let x)? = a, case .number(let y)? = b, let known = Self.order(x, y) { order = known }
                else if case .string(let x)? = a, case .string(let y)? = b { order = x < y ? .less : x > y ? .greater : .equal }
                else { return false }
                switch sign { case "<": return order == .less; case ">": return order == .greater; case "<=": return order != .greater; default: return order != .less }
            }
        }
    }
    private enum ComparisonResultOrder { case less, equal, greater }
    /// By every digit: a Double takes two long IDs next to each other for the same.
    private static func order(_ x: String, _ y: String) -> ComparisonResultOrder? {
        if let x = try? JSONExactNumber(x), let y = try? JSONExactNumber(y) {
            let result = x.compare(y)
            return result < 0 ? .less : result > 0 ? .greater : .equal
        }
        guard let x = Double(x), let y = Double(y) else { return nil }
        return x < y ? .less : x > y ? .greater : .equal
    }

    private static func label(_ key: String) -> String {
        key.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil ? "." + key : "[" + DeveloperJSON.quoted(key) + "]"
    }

    /// Says how far a plain path got, and what was there instead.
    private static func missing(_ steps: [Step], in json: DeveloperJSON) -> String {
        var current = json, path = "$"
        for step in steps {
            switch (step, current) {
            case (.names(let names), .object(let object)):
                guard let next = object[names[0]] else {
                    let near = object.keys.first { $0.caseInsensitiveCompare(names[0]) == .orderedSame }
                    let some = object.keys.prefix(6).joined(separator: ", ")
                    return "\(path) has no “\(names[0].prefix(60))”." + (near.map { " Did you mean “\($0)”?" } ?? (object.isEmpty ? " It is empty." : " It has \(some)\(object.count > 6 ? "…" : "")."))
                }
                current = next; path += label(names[0])
            case (.indexes(let indexes), .array(let array)):
                let place = indexes[0] < 0 ? array.count + indexes[0] : indexes[0]
                guard array.indices.contains(place) else { return "\(path) has \(counted(array.count, "item")), so there is no [\(indexes[0])]." }
                current = array[place]; path += "[\(place)]"
            case (.names(let names), .array): return "\(path) is a list. Use \(path)[0]\(label(names[0])) for one item or \(path)[*]\(label(names[0])) for all."
            case (.indexes, .object): return "\(path) is an object, not a list. Use a name instead of a number."
            default: return "\(path) is a single value, so there is nothing below it."
            }
        }
        return "Nothing in this document matches the path."
    }

    // MARK: Reading

    fileprivate struct Reader {
        private let chars: [Character]
        private var index = 0, depth = 0, conditions = 0
        init(_ text: String) { chars = Array(text.prefix(8_192)) }

        private var next: Character? { index < chars.count ? chars[index] : nil }
        private mutating func take(_ text: String) -> Bool {
            let wanted = Array(text)
            guard index + wanted.count <= chars.count, Array(chars[index..<index + wanted.count]) == wanted else { return false }
            index += wanted.count; return true
        }
        private mutating func space() { while next?.isWhitespace == true { index += 1 } }
        private func problem(_ message: String) -> UtilityError { UtilityError("\(message) at character \(index + 1) of the path.") }

        mutating func path() throws -> [Step] {
            var first: [Step] = []
            if !take("$"), next != ".", next != "[" { // users[0].name
                guard let name = name() else { throw UtilityError("Start with $ or a name, for example $.users[0].name, or /users/0/name.") }
                first = [.names([name])]
            }
            let steps = first + (try steps())
            guard index == chars.count else {
                if next == "|" { throw UtilityError("Only the path part of jq works here, such as .users[].name, without pipes.") }
                throw problem("Unexpected “\(chars[index])”")
            }
            return steps
        }
        private mutating func name() -> String? {
            let start = index
            while let c = next, c.isLetter || c.isNumber || c == "_" || c == "-" || c == "$" || (c.unicodeScalars.first?.value ?? 0) > 127 { index += 1 }
            return index > start ? String(chars[start..<index]) : nil
        }
        private mutating func steps(inFilter: Bool = false) throws -> [Step] {
            var steps: [Step] = []
            while let c = next {
                if take("..") {
                    steps.append(.descend)
                    if take("*") { steps.append(.all) } else if next == "[" { continue } else if let name = name() { steps.append(.names([name])) } else { throw problem("Add a name after ..") }
                } else if take(".") {
                    if take("*") { steps.append(.all) }
                    else if next == "[" || next == nil && steps.isEmpty { continue }
                    else if next == "\"" { steps.append(.names([try string()])) }
                    else if let name = name() { steps.append(.names([name])) }
                    else { throw next == nil ? UtilityError(incomplete: "Add a name after the dot.") : problem("Add a name after the dot") }
                    _ = take("?")
                } else if c == "[" { index += 1; steps.append(try bracket()); _ = take("?") }
                else { break }
            }
            if !inFilter { space() }
            return steps
        }
        private mutating func bracket() throws -> Step {
            space()
            if take("]") { return .all }
            if take("*") { space(); guard take("]") else { throw problem("Add ]") }; return .all }
            if take("?") { let condition = try either(); space(); guard take("]") else { throw next == nil ? UtilityError(incomplete: "Close the filter with ].") : problem("Add ]") }; return .filter(condition) }
            var names: [String] = [], indexes: [Int] = []
            while true {
                space()
                if next == "\"" || next == "'" { names.append(try string()) }
                else {
                    let from = integer(); space()
                    if take(":") {
                        space(); let to = integer(); space()
                        var step = 1
                        if take(":") { space(); step = integer() ?? 1; space() }
                        guard take("]") else { throw next == nil ? UtilityError(incomplete: "Close the bracket with ].") : problem("Add ]") }
                        guard step != 0 else { throw UtilityError("The step of a slice cannot be 0.") }
                        return .slice(from, to, step)
                    }
                    guard let from else { throw next == nil ? UtilityError(incomplete: "Finish the bracket: [0], [*], ['name'] or [?(@.price < 10)].") : problem("Use a number, *, a quoted name or a filter in brackets") }
                    indexes.append(from)
                }
                space()
                if take("]") { break }
                guard take(",") else { throw next == nil ? UtilityError(incomplete: "Close the bracket with ].") : problem("Add ]") }
            }
            guard names.isEmpty || indexes.isEmpty else { throw UtilityError("Use only names or only numbers inside one bracket.") }
            return names.isEmpty ? .indexes(indexes) : .names(names)
        }
        private mutating func integer() -> Int? {
            let start = index
            if next == "-" { index += 1 }
            while let c = next, c.isASCII, c.isNumber { index += 1 }
            guard let value = Int(String(chars[start..<index])), value.magnitude < 1_000_000_000 else { index = start; return nil }
            return value
        }
        private mutating func string() throws -> String {
            let quote = chars[index]; index += 1
            var text = ""
            while let c = next, c != quote {
                index += 1
                if c == "\\", let escaped = next { index += 1; text.append(escaped == "n" ? "\n" : escaped == "t" ? "\t" : escaped) } else { text.append(c) }
            }
            guard next == quote else { throw UtilityError(incomplete: "Close the quoted text.") }
            index += 1; return text
        }

        private mutating func either() throws -> Condition {
            depth += 1; defer { depth -= 1 }
            guard depth <= 32 else { throw UtilityError("The filter is nested too deeply.") }
            var left = try both()
            while true { space(); if take("||") { left = .or(left, try both()) } else { return left } }
        }
        private mutating func both() throws -> Condition {
            var left = try single()
            while true { space(); if take("&&") { left = .and(left, try single()) } else { return left } }
        }
        private mutating func single() throws -> Condition {
            space()
            conditions += 1
            guard conditions <= 500 else { throw UtilityError("The filter has too many conditions.") }
            if next == "!", index + 1 >= chars.count || chars[index + 1] != "=" {
                index += 1; depth += 1; defer { depth -= 1 }
                guard depth <= 32 else { throw UtilityError("The filter is nested too deeply.") }
                return .not(try single())
            }
            if take("(") { let inner = try either(); space(); guard take(")") else { throw next == nil ? UtilityError(incomplete: "Close the filter with ).") : problem("Add )") }; return inner }
            let left = try operand(); space()
            for sign in ["==", "!=", "<=", ">=", "<", ">"] where take(sign) { space(); return .compare(left, sign, try operand()) }
            if next == "=" { throw UtilityError("Compare with == in a filter.") }
            return .exists(left)
        }
        private mutating func operand() throws -> Operand {
            space()
            if take("@") { return .path(fromRoot: false, try steps(inFilter: true)) }
            if take("$") { return .path(fromRoot: true, try steps(inFilter: true)) }
            if next == "\"" || next == "'" { return .literal(.string(try string())) }
            for (word, value) in [("true", DeveloperJSON.bool(true)), ("false", .bool(false)), ("null", .null)] where take(word) { return .literal(value) }
            let start = index
            while let c = next, c.isASCII, c.isNumber || "+-.eE".contains(c) { index += 1 }
            let text = String(chars[start..<index])
            guard Double(text) != nil else { index = start; throw next == nil ? UtilityError(incomplete: "Finish the filter, for example [?(@.price < 10)].") : problem("Use @.name, a number or quoted text") }
            return .literal(.number(text.hasPrefix("+") ? String(text.dropFirst()) : text))
        }
    }
}
