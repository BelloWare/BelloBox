import Foundation

/// One step done right in the palette: "sha256" on the selected text, "base64
/// hello" on what is typed after it, or "uuid 5" out of nothing.
struct LauncherTextAction: Identifiable {
    enum Work {
        case transform((String) -> String?)
        /// The number typed after the name, if any.
        case generate((Int?) throws -> String)
    }
    let id: String
    let title: String
    let symbol: String
    /// Lowercase names people type; the first is the usual one.
    let names: [String]
    let work: Work
    /// Where to go on when there is no text to work on yet.
    var tool: LauncherCommand = .textTools
    var handoff: TextToolsHandoff?

    var generates: Bool { if case .generate = work { return true }; return false }
}

/// An action together with what it would copy.
struct LauncherActionResult: Equatable {
    enum Source: Equatable { case selection, typed, nothing }
    let action: LauncherTextAction
    let source: Source
    /// Nil while there is no text, when the text cannot be read this way, or when it is too long to show first.
    let output: String?
    let detail: String
    /// A large selection is worked out when the person asks for it, not on every key.
    var isDeferred = false

    var canCopy: Bool { output != nil || isDeferred }
    static func == (a: Self, b: Self) -> Bool {
        a.action.id == b.action.id && a.source == b.source && a.output == b.output && a.detail == b.detail && a.isDeferred == b.isDeferred
    }
}

enum LauncherActionSearch {
    static let limit = 4
    struct Match { let action: LauncherTextAction; let isWhole: Bool; let argument: String? }

    /// The actions a search names. A longer name wins over a shorter one with
    /// something after it: "base64 decode" never encodes the word "decode".
    static func matches(_ query: String) -> [Match] {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = typed.lowercased()
        guard lower.count >= 2, lower.utf8.count <= 2_000 else { return [] }
        let words = Set(lower.split(whereSeparator: \.isWhitespace).map(String.init))
        var whole: [(match: Match, length: Int)] = [], partial: [Match] = []
        for action in all {
            if let name = action.names.first(where: { $0 == lower || $0.contains(" ") && Set($0.split(separator: " ").map(String.init)) == words }) {
                whole.append((Match(action: action, isWhole: true, argument: nil), max(name.count, lower.count)))
            } else if let name = action.names.filter({ lower.hasPrefix($0 + " ") }).max(by: { $0.count < $1.count }) {
                let argument = typed.dropFirst(name.count).trimmingCharacters(in: .whitespaces)
                if action.generates, Int(argument) == nil { continue }
                whole.append((Match(action: action, isWhole: true, argument: argument), name.count))
            } else if lower.count >= 3, action.names.contains(where: { $0.hasPrefix(lower) }) {
                partial.append(Match(action: action, isWhole: false, argument: nil))
            }
        }
        let longest = whole.map(\.length).max() ?? 0
        return Array((whole.filter { $0.length == longest }.map(\.match) + partial).prefix(limit))
    }

    static func result(_ match: Match, selection: String, previews: Bool, generated: (String, () -> String) -> String) -> LauncherActionResult {
        let action = match.action
        switch action.work {
        case .generate(let make):
            let count = match.argument.flatMap(Int.init)
            let output = generated(action.id + (match.argument ?? "")) { (try? make(count)) ?? "" }
            return .init(action: action, source: .nothing, output: output.isEmpty ? nil : output, detail: action.title)
        case .transform(let change):
            if let text = match.argument {
                let output = change(text)
                return .init(action: action, source: .typed, output: output, detail: action.title + (output == nil ? " · not possible with “\(short(text))”" : " of “\(short(text))”"))
            }
            guard !selection.isEmpty else {
                return .init(action: action, source: .nothing, output: nil, detail: "Type the text after it, or press Return to open \(action.tool.title)")
            }
            guard previews else { return .init(action: action, source: .selection, output: nil, detail: "Selected text · worked out when you press Return", isDeferred: true) }
            let output = change(selection)
            return .init(action: action, source: .selection, output: output, detail: action.title + (output == nil ? " · not possible with the selected text" : " of the selected text"))
        }
    }

    private static func short(_ text: String) -> String { text.count > 40 ? text.prefix(39) + "…" : text }

    private static func handoff(_ category: TextToolsPopupViewModel.Category, style: CaseConverter.Style = .upper, method: TextEncoder.Method = .base64,
                                format: TextDecoder.Format = .auto, line: LineTool.Operation = .sortAscending) -> TextToolsHandoff {
        TextToolsHandoff(category: category, caseStyle: style, encodeMethod: method, decodeFormat: format, lineOp: line)
    }

    static let all: [LauncherTextAction] = {
        var actions: [LauncherTextAction] = []
        func style(_ style: CaseConverter.Style, _ names: String...) {
            actions.append(.init(id: "case." + style.rawValue, title: style.rawValue, symbol: "textformat", names: names,
                                 work: .transform { CaseConverter.convert($0, to: style) }, handoff: handoff(.caseConvert, style: style)))
        }
        func encode(_ method: TextEncoder.Method, _ names: String...) {
            actions.append(.init(id: "encode." + method.rawValue, title: "\(method.rawValue) encode", symbol: "lock", names: names,
                                 work: .transform { TextEncoder.encode($0, method) }, handoff: handoff(.encode, method: method)))
        }
        func decode(_ format: TextDecoder.Format, _ names: String...) {
            actions.append(.init(id: "decode." + format.rawValue, title: "\(format.rawValue) decode", symbol: "lock.open", names: names,
                                 work: .transform { TextDecoder.decode($0, as: format)?.output }, handoff: handoff(.decode, format: format)))
        }
        func hash(_ algorithm: HashTool.Algorithm, _ names: String...) {
            actions.append(.init(id: "hash." + algorithm.rawValue, title: algorithm.rawValue, symbol: "number", names: names,
                                 work: .transform { HashTool.hash($0, algorithm) }, handoff: handoff(.hash)))
        }
        func lines(_ operation: LineTool.Operation, _ names: String...) {
            actions.append(.init(id: "lines." + operation.rawValue, title: operation.rawValue, symbol: "list.bullet", names: names,
                                 work: .transform { LineTool.apply($0, operation) }, handoff: handoff(.lines, line: operation)))
        }
        func generate(_ id: String, _ title: String, _ symbol: String, _ names: [String], _ make: @escaping (Int?) throws -> String) {
            actions.append(.init(id: "new." + id, title: title, symbol: symbol, names: names, work: .generate(make), tool: .generate))
        }
        encode(.base64, "base64", "base64 encode", "btoa", "b64")
        decode(.base64, "base64 decode", "decode base64", "atob", "unbase64")
        encode(.base64URL, "base64url", "base64 url")
        encode(.url, "url encode", "urlencode", "percent encode", "encodeuricomponent")
        decode(.url, "url decode", "urldecode", "percent decode", "decodeuricomponent")
        encode(.html, "html encode", "html escape", "escape html", "html entities")
        decode(.html, "html decode", "html unescape", "unescape html")
        encode(.hex, "hex encode", "text to hex")
        decode(.hex, "hex decode", "hex to text")
        hash(.sha256, "sha256", "sha-256", "sha 256", "hash", "checksum")
        hash(.md5, "md5", "hash md5")
        hash(.sha1, "sha1", "sha-1", "sha 1", "hash sha1")
        hash(.sha512, "sha512", "sha-512", "sha 512", "hash sha512")
        style(.upper, "uppercase", "upper case", "upper", "capitals", "all caps")
        style(.lower, "lowercase", "lower case", "lower")
        style(.title, "title case", "titlecase", "capitalize")
        style(.sentence, "sentence case")
        style(.camel, "camelcase", "camel case", "camel")
        style(.pascal, "pascalcase", "pascal case", "pascal")
        style(.snake, "snake case", "snake_case", "snakecase", "snake")
        style(.kebab, "kebab case", "kebab-case", "kebabcase", "kebab")
        style(.constant, "constant case", "constant_case", "screaming snake case")
        style(.slug, "slug", "slugify", "url slug")
        lines(.sortAscending, "sort lines", "sort", "sort a-z")
        lines(.sortDescending, "sort descending", "sort z-a")
        lines(.dedupe, "remove duplicates", "dedupe", "unique lines", "uniq")
        lines(.tally, "count repeats", "count duplicates", "uniq -c")
        lines(.removeEmpty, "remove empty lines", "remove blank lines")
        lines(.reverse, "reverse lines")
        lines(.trim, "trim lines", "trim")
        lines(.number, "number lines")
        lines(.join, "join lines", "join with commas")
        lines(.quote, "quote lines", "quoted list", "sql list", "sql in")
        lines(.split, "split at commas", "split commas")
        actions.append(.init(id: "json.pretty", title: "Formatted JSON", symbol: "curlybraces", names: ["format json", "pretty json", "json pretty", "prettify json"],
                             work: .transform { try? JSONFormatTool.run($0, mode: "Pretty-print", sortsKeys: false).text }, tool: .json))
        actions.append(.init(id: "json.minify", title: "Minified JSON", symbol: "curlybraces", names: ["minify json", "minify", "compact json"],
                             work: .transform { try? JSONFormatTool.run($0, mode: "Minify", sortsKeys: false).text }, tool: .json))
        actions.append(.init(id: "count", title: "Counts", symbol: "sum", names: ["word count", "count words", "count characters", "character count", "count lines"],
                             work: .transform { "\(counted(TextStats.words($0), "word")) · \(counted(TextStats.characters($0), "character")) · \(counted(TextStats.lines($0), "line"))" },
                             handoff: handoff(.count)))
        let many = { (count: Int?, make: () throws -> String) -> String in
            try (0..<min(1_000, max(1, count ?? 1))).map { _ in try make() }.joined(separator: "\n")
        }
        generate("uuid", "New UUID · version 4", "number", ["uuid", "guid", "uuid v4", "new uuid", "generate uuid"]) { try many($0) { UUID().uuidString.lowercased() } }
        generate("uuid7", "New UUID · version 7, sorts by time", "number", ["uuid v7", "uuid7", "uuidv7"]) { try many($0) { try DeveloperGenerator.uuid7() } }
        generate("ulid", "New ULID · sorts by time", "number", ["ulid", "new ulid", "generate ulid"]) { try many($0) { try DeveloperGenerator.ulid() } }
        generate("password", "New password", "key", ["password", "new password", "generate password"]) { try DeveloperGenerator.password(length: min(128, max(8, $0 ?? 20))) }
        generate("random", "Random letters and digits", "number", ["random string", "random"]) { try DeveloperGenerator.randomString(length: min(256, max(1, $0 ?? 32))) }
        generate("lorem", "Placeholder text", "text.alignleft", ["lorem ipsum", "lorem", "placeholder text"]) { DeveloperGenerator.lorem(paragraphs: min(50, max(1, $0 ?? 1))) }
        generate("now", "Unix time now, in seconds", "clock", ["now", "timestamp now", "unix now", "epoch now"]) { _ in String(Int64(Date().timeIntervalSince1970)) }
        generate("iso", "Date and time now, ISO 8601", "clock", ["now iso", "iso date", "iso now", "utc now"]) { _ in ISO8601DateFormatter().string(from: Date()) }
        generate("today", "Today's date", "calendar", ["today", "date today"]) { _ in
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "yyyy-MM-dd"
            return format.string(from: Date())
        }
        return actions
    }()
}
