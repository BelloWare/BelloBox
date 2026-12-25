import Foundation

/// Finds tools by the words people type: names, what a tool is for, the names
/// other apps give it, any word order, and small spelling mistakes.
extension LauncherCommand {
    static func search(_ query: String, input: String, favorites: Set<String>, recents: [String], suggested: [LauncherCommand]? = nil, learnedScores: [String: Int] = [:]) -> [LauncherCommand] {
        ranked(query, favorites: favorites, recents: recents,
               suggested: suggested ?? suggestions(for: input), learnedScores: learnedScores).map(\.command)
    }

    /// `forgiving` also accepts a misspelled word, then a tool that matches only
    /// some of the words. It is for a search that found nothing at all.
    static func ranked(_ query: String, favorites: Set<String>, recents: [String], suggested: [LauncherCommand],
                       learnedScores: [String: Int], forgiving: Bool = false) -> [(command: Self, score: Int)] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let typed = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        // "xml to json": the little words say nothing about the tool.
        let meaningful = typed.filter { !LauncherSearchIndex.fillers.contains($0) }
        let terms = meaningful.isEmpty ? typed : meaningful
        let joined = LauncherAppIndex.words(query).joined()
        return allCases.compactMap { command -> (command: Self, score: Int)? in
            guard let index = LauncherSearchIndex.entries[command] else { return nil }
            var score = favorites.contains(command.id) ? 100 : 0
            // A favorite must not displace the best interpretation of the
            // selection. Explicit search prefixes still take precedence.
            if let i = suggested.firstIndex(of: command) { score += 1_000 - i * 200 }
            if let i = recents.firstIndex(of: command.id) { score += 40 - i }
            // Between equal matches the everyday tool comes first: "a" means Ask
            // AI. Less than a favorite or a recent tool is worth.
            if !query.isEmpty, !command.isDeveloperTool { score += 20 }
            score += min(LauncherUsageStore.maximumBonus, max(0, learnedScores[command.id] ?? 0))
            guard !terms.isEmpty else { return (command, score) }
            if index.title.hasPrefix(query.lowercased()) { return (command, score + 10_000) }
            let isNamed = joined.count >= 3 && index.isNamedWithoutSpaces(joined)
            let matches = terms.map { index.match($0, forgiving: forgiving) }
            if let weakest = matches.min(), weakest > 0 {
                // The least certain word decides; the others only break ties.
                return (command, score + max(isNamed ? 6_500 : 0, weakest) + matches.reduce(0, +) / matches.count / 100)
            }
            if isNamed { return (command, score + 6_500) }
            let found = matches.filter { $0 > 0 }
            guard forgiving, terms.count > 1, found.count * 2 >= terms.count else { return nil }
            return (command, score + found.reduce(0, +) / terms.count / 4)
        }.sorted { $0.score > $1.score }
    }
}

/// The words of every tool, prepared once.
struct LauncherSearchIndex {
    let title: String
    private let titleWords: [String]
    private let aliases: [String]
    private let text: String
    private let vocabulary: [[Character]]

    static let entries = Dictionary(uniqueKeysWithValues: LauncherCommand.allCases.map { ($0, LauncherSearchIndex($0)) })
    static let fillers: Set<String> = ["to", "into", "from", "in", "a", "an", "the", "of", "for", "and", "with", "my", "as", "&", "convert", "tool"]

    private init(_ command: LauncherCommand) {
        title = command.title.lowercased()
        titleWords = LauncherAppIndex.words(command.title)
        aliases = command.aliases.split(separator: " ").map(String.init)
        text = (command.title + " " + command.keywords + " " + command.aliases).lowercased()
        vocabulary = Set(LauncherAppIndex.words(command.title + " " + command.keywords) + aliases).filter { $0.count >= 4 }.map(Array.init)
    }

    /// Zero for no match. Whole words of the name beat other names for the tool,
    /// which beat letters somewhere inside the description.
    func match(_ term: String, forgiving: Bool) -> Int {
        if titleWords.contains(where: { $0.hasPrefix(term) }) || title.split(separator: " ").contains(where: { $0.hasPrefix(term) }) { return 6_500 }
        if aliases.contains(term) { return 6_400 }
        if term.count >= 3, aliases.contains(where: { $0.hasPrefix(term) }) { return 5_600 }
        if title.contains(term) { return 5_000 }
        if text.contains(term) { return 1_500 }
        return forgiving && isMisspelled(term) ? 1_000 : 0
    }

    func isNamedWithoutSpaces(_ joined: String) -> Bool {
        titleWords.indices.contains { titleWords[$0...].joined().hasPrefix(joined) }
    }

    /// One slip in a word of four letters or more, two from eight on. A word
    /// still being typed is compared with the start of the longer one.
    private func isMisspelled(_ term: String) -> Bool {
        let term = Array(term)
        guard term.count >= 4 else { return false }
        let allowed = term.count >= 8 ? 2 : 1
        return vocabulary.contains { word in
            // The first letter is rarely wrong, but it does trade places with the second.
            guard word[0] == term[0] || word[0] == term[1] && word[1] == term[0] else { return false }
            return Self.distance(term, word, limit: allowed) <= allowed
                || word.count > term.count && Self.distance(term, Array(word.prefix(term.count)), limit: allowed) <= allowed
        }
    }

    /// Edits between two words; two neighbours that traded places are one edit.
    static func distance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        guard abs(a.count - b.count) <= limit else { return limit + 1 }
        var before = [Int](), previous = Array(0...b.count)
        for i in 1...a.count {
            var row = [i]
            for j in 1...b.count {
                var best = min(previous[j] + 1, row[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { best = min(best, before[j - 2] + 1) }
                row.append(best)
            }
            guard row.min()! <= limit else { return limit + 1 }
            before = previous; previous = row
        }
        return previous[b.count]
    }
}

extension LauncherCommand {
    /// What else people call the tool. Whole words, most telling ones only.
    var aliases: String {
        switch self {
        case .json: return "beautify beautifier prettify formatter minify minifier validate validator lint linter parse parser viewer jq json5 jsonc"
        case .compare: return "diff difference merge changes versus vs"
        case .jwt: return "token bearer decode decoder claims oauth auth"
        case .regex: return "regexp regular expression pattern grep match pcre replace"
        case .url: return "uri link query querystring params parameters utm tracking percent"
        case .time: return "epoch unix date datetime iso8601 rfc3339 milliseconds ms"
        case .cron: return "crontab schedule scheduler job quartz"
        case .convert: return "yml tsv spreadsheet table excel transform to"
        case .snippets: return "template templates boilerplate canned text expander"
        case .http: return "curl request api rest postman fetch client endpoint webhook"
        case .generate: return "uuid guid ulid nanoid random password passphrase token secret lorem ipsum placeholder fake mock dummy data"
        case .calculator: return "math maths sum arithmetic percent"
        case .units: return "measurement metric imperial celsius fahrenheit km miles kg pounds bytes kb mb gb"
        case .numberBase: return "hex hexadecimal binary octal decimal radix bin dec oct"
        case .color: return "colour hex rgb hsl hsv picker swatch oklch"
        case .contrast: return "wcag accessibility a11y colour color ratio"
        case .gradient: return "css background colour linear"
        case .markdown: return "md readme html render"
        case .jsonPointer: return "jsonpath path query extract jq"
        case .jsonFlatten: return "nested dot keys unflatten"
        case .jsonCode: return "typescript ts swift codable interface type types struct model quicktype kotlin go golang python rust serde"
        case .sqlInsert: return "database rows seed insert"
        case .xmlJSON: return "xml soap rss"
        case .unicode: return "emoji character codepoint utf8 utf16 invisible zero-width ascii charset"
        case .stringEscape: return "quote unescape backslash shell literal escape"
        case .extract: return "urls emails email links find scrape"
        case .listSet: return "union intersection intersect difference lists common missing"
        case .semver: return "version versions compare release"
        case .subnet: return "ip cidr netmask network mask range ipv4"
        case .chmod: return "permissions unix file mode octal rwx 755 644"
        case .hmac: return "signature sign webhook secret sha256"
        case .jsonSchema: return "validate openapi draft"
        case .jsonMerge: return "patch rfc7396 merge"
        case .jsonRedact: return "hide mask secrets anonymize censor remove password"
        case .jsonLines: return "ndjson jsonl logs log"
        case .csvExplore: return "spreadsheet table filter columns excel"
        case .envFile: return "env dotenv variables config"
        case .plist: return "property list xml info.plist apple"
        case .sqlFormat: return "beautify beautifier prettify query database postgres mysql sqlite"
        case .httpHeaders: return "headers response cache security"
        case .cookies: return "set-cookie session"
        case .certificate: return "ssl tls x509 pem cert crt expiry"
        case .sshKey: return "fingerprint rsa ed25519 public"
        case .uuidInspect: return "guid decode version"
        case .bitwise: return "and or xor not shift bits mask flags"
        case .statistics: return "average mean median stddev percentile sum"
        case .dateMath: return "days between duration add subtract deadline age"
        case .aspectRatio: return "resize 16:9 dimensions scale image"
        case .bezier: return "easing animation curve timing transition cubic"
        case .boxShadow: return "css elevation drop"
        case .textTable: return "markdown ascii align columns"
        case .ai: return "gpt chatgpt claude llm rewrite grammar fix translate summarize explain proofread tone"
        case .transcribe: return "dictation dictate speech voice microphone subtitles captions"
        case .screenshot: return "capture snip annotate screen grab arrow blur redact"
        case .screenText: return "ocr read copy recognize scan"
        case .scrollCapture: return "long full page scrolling"
        case .recording: return "record screencast video movie capture"
        case .videoToGIF: return "gif convert mov mp4"
        case .worldClock: return "timezone timezones time zone zones meeting planner utc gmt cities"
        case .qr: return "qrcode barcode scan wifi link"
        case .textTools: return "case uppercase lowercase capitalize camelcase snake kebab slug base64 encode decode encoder decoder hash checksum md5 sha sha1 sha256 sha512 entities html hex sort dedupe duplicates unique trim lines reverse count counter words wordcount characters tokens pretty"
        case .settings: return "preferences options api-key key provider shortcut shortcuts hotkey appearance dark"
        case .home: return "status setup update updates about help"
        }
    }
}
