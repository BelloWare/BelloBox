import Foundation

enum LauncherCommand: String, CaseIterable, Identifiable {
    case json, compare, jwt, regex, url, time, cron, convert, snippets, http, generate
    case calculator, units, numberBase, color, contrast, gradient, markdown, jsonPointer, jsonFlatten, jsonCode, sqlInsert, xmlJSON, unicode, stringEscape, extract, listSet, semver, subnet, chmod, hmac
    case jsonSchema, jsonMerge, jsonRedact, jsonLines, csvExplore, envFile, plist, sqlFormat, httpHeaders, cookies, certificate, sshKey, uuidInspect, bitwise, statistics, dateMath, aspectRatio, bezier, boxShadow, textTable
    case ai, transcribe, screenshot, screenText, scrollCapture, recording, videoToGIF, worldClock, qr, textTools, settings, home
    var id: String { rawValue }
    var additionalTool: AdditionalUtilityKind? { AdditionalUtilityKind(rawValue: rawValue) }
    var isDeveloperTool: Bool { additionalTool != nil || [.json, .compare, .jwt, .regex, .url, .time, .cron, .convert, .snippets, .http, .generate].contains(self) }
    var title: String {
        switch self {
        case .calculator, .units, .numberBase, .color, .contrast, .gradient, .markdown, .jsonPointer, .jsonFlatten, .jsonCode, .sqlInsert, .xmlJSON, .unicode, .stringEscape, .extract, .listSet, .semver, .subnet, .chmod, .hmac, .jsonSchema, .jsonMerge, .jsonRedact, .jsonLines, .csvExplore, .envFile, .plist, .sqlFormat, .httpHeaders, .cookies, .certificate, .sshKey, .uuidInspect, .bitwise, .statistics, .dateMath, .aspectRatio, .bezier, .boxShadow, .textTable: return additionalTool!.title
        case .json: return "JSON Tools"
        case .compare: return "Compare Text & JSON"
        case .jwt: return "Inspect JWT"
        case .regex: return "Regex Tester"
        case .url: return "URL & Query Editor"
        case .time: return "Timestamp Converter"
        case .cron: return "Cron Schedule"
        case .convert: return "Convert JSON, YAML & CSV"
        case .snippets: return "Snippets & Templates"
        case .http: return "HTTP & cURL"
        case .generate: return "Developer Generators"
        case .transcribe: return "Live Transcribe"
        case .ai: return "Ask AI"
        case .screenshot: return "Screenshot"
        case .screenText: return "Copy Text from Screen"
        case .scrollCapture: return "Scrolling Screenshot"
        case .recording: return "Screen Recording"
        case .videoToGIF: return "Video to GIF"
        case .worldClock: return "World Clock"
        case .qr: return "QR Code"
        case .textTools: return "Text Tools"
        case .settings: return "Settings"
        case .home: return "Home & Status"
        }
    }
    /// For places too narrow for the full title.
    var shortTitle: String {
        switch self {
        case .recording: return "Record"
        case .transcribe: return "Transcribe"
        default: return title
        }
    }
    var subtitle: String {
        switch self {
        case .calculator, .units, .numberBase, .color, .contrast, .gradient, .markdown, .jsonPointer, .jsonFlatten, .jsonCode, .sqlInsert, .xmlJSON, .unicode, .stringEscape, .extract, .listSet, .semver, .subnet, .chmod, .hmac, .jsonSchema, .jsonMerge, .jsonRedact, .jsonLines, .csvExplore, .envFile, .plist, .sqlFormat, .httpHeaders, .cookies, .certificate, .sshKey, .uuidInspect, .bitwise, .statistics, .dateMath, .aspectRatio, .bezier, .boxShadow, .textTable: return additionalTool!.subtitle
        case .json: return "Format, minify, and validate without rounding numbers"
        case .compare: return "See what changed between two texts or JSON files"
        case .jwt: return "Read token claims and expiration times locally"
        case .regex: return "Test patterns, inspect groups, extract, and replace"
        case .url: return "Edit URL components and repeated query parameters"
        case .time: return "Convert Unix time and ISO dates, or compare two"
        case .cron: return "Explain five-field cron and preview upcoming runs"
        case .convert: return "Convert structured data and preview rows as a table"
        case .snippets: return "Save reusable text with fields you fill in"
        case .http: return "Import a cURL command, edit the request, then send"
        case .generate: return "UUIDs, random strings, timestamps, and sample records"
        case .transcribe: return "Turn microphone speech into text and replay the audio"
        case .ai: return "Rewrite, explain, summarize, or ask about text"
        case .screenshot: return "Capture an area, window, or screen and annotate"
        case .screenText: return "Select an area to copy its words or QR code"
        case .scrollCapture: return "Stitch a scrolling page into one tall image"
        case .recording: return "Record the screen with audio as a movie or GIF"
        case .videoToGIF: return "Turn a movie on this Mac into a trimmed, resized GIF"
        case .worldClock: return "Compare live time or plan a meeting across locations"
        case .qr: return "Create a scannable code from text or a link"
        case .textTools: return "Case, encode, decode, hashes, lines, and counts"
        case .settings: return "App shortcuts, permissions, providers, and defaults"
        case .home: return "App status, setup guide, and updates"
        }
    }
    var symbol: String {
        switch self {
        case .calculator, .units, .numberBase, .color, .contrast, .gradient, .markdown, .jsonPointer, .jsonFlatten, .jsonCode, .sqlInsert, .xmlJSON, .unicode, .stringEscape, .extract, .listSet, .semver, .subnet, .chmod, .hmac, .jsonSchema, .jsonMerge, .jsonRedact, .jsonLines, .csvExplore, .envFile, .plist, .sqlFormat, .httpHeaders, .cookies, .certificate, .sshKey, .uuidInspect, .bitwise, .statistics, .dateMath, .aspectRatio, .bezier, .boxShadow, .textTable: return additionalTool!.symbol
        case .json: return "curlybraces"
        case .compare: return "arrow.left.arrow.right"
        case .jwt: return "key.horizontal"
        case .regex: return "asterisk"
        case .url: return "link"
        case .time: return "clock"
        case .cron: return "calendar.badge.clock"
        case .convert: return "tablecells"
        case .snippets: return "text.badge.plus"
        case .http: return "network"
        case .generate: return "number"
        case .ai: return "wand.and.stars"
        case .screenshot: return "camera.viewfinder"
        case .screenText: return "text.viewfinder"
        case .scrollCapture: return "arrow.down.doc"
        case .recording: return "record.circle"
        case .transcribe: return "waveform"
        case .videoToGIF: return "film.stack"
        case .worldClock: return "globe"
        case .qr: return "qrcode"
        case .textTools: return "wrench.and.screwdriver"
        case .settings: return "gearshape"
        case .home: return "house"
        }
    }
    var keywords: String {
        switch self {
        case .calculator, .units, .numberBase, .color, .contrast, .gradient, .markdown, .jsonPointer, .jsonFlatten, .jsonCode, .sqlInsert, .xmlJSON, .unicode, .stringEscape, .extract, .listSet, .semver, .subnet, .chmod, .hmac, .jsonSchema, .jsonMerge, .jsonRedact, .jsonLines, .csvExplore, .envFile, .plist, .sqlFormat, .httpHeaders, .cookies, .certificate, .sshKey, .uuidInspect, .bitwise, .statistics, .dateMath, .aspectRatio, .bezier, .boxShadow, .textTable: return additionalTool!.keywords
        case .json: return "format prettify pretty print compact lint errors sort object array"
        case .compare: return "diff difference compare clipboard changes"
        case .jwt: return "bearer authorization auth token decode exp iat nbf"
        case .regex: return "regular expression matches capture groups extract replace ICU"
        case .url: return "uri query parameters encode decode host path fragment"
        case .time: return "epoch unix timestamp date utc milliseconds seconds duration"
        case .cron: return "crontab scheduled jobs next run daily weekly"
        case .convert: return "json yaml csv tsv spreadsheet table data format"
        case .snippets: return "template boilerplate saved text variables insert"
        case .http: return "curl request api response rest headers post get endpoint"
        case .generate: return "generate uuid guid random password string test data fixture records"
        case .screenText: return "ocr read extract grab image picture recognize scan barcode live text"
        case .videoToGIF: return "gif convert video movie mov mp4 animated export frames"
        case .transcribe: return "transcription microphone dictate dictation speech voice notes audio text meeting captions live"
        case .recording: return subtitle + " gif movie mov"
        default: return subtitle
        }
    }
    static func suggestions(for text: String) -> [LauncherCommand] {
        guard !text.isEmpty, text.utf8.prefix(UtilityLimits.inputBytes + 1).count <= UtilityLimits.inputBytes else { return [] }
        let sample = String(String.UnicodeScalarView(text.unicodeScalars.prefix(2_048)))
        let text = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("-----BEGIN CERTIFICATE-----") { return [.certificate] }
        if text.hasPrefix("ssh-") || text.hasPrefix("ecdsa-sha2-") { return [.sshKey] }
        if text.utf8.count <= 80, (try? ProtocolTools.uuid(text)) != nil { return [.uuidInspect, .generate] }
        if text.hasPrefix("HTTP/") || text.lowercased().hasPrefix("content-type:") { return [.httpHeaders] }
        if text.lowercased().hasPrefix("set-cookie:") || text.lowercased().hasPrefix("cookie:") { return [.cookies, .httpHeaders] }
        if text.contains("<plist"), text.hasPrefix("<") { return [.plist, .xmlJSON] }
        let firstLines = DataWorkshop.normalizedLines(text).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if firstLines.count >= 2, firstLines.prefix(2).allSatisfy({ $0.hasPrefix("{") && $0.hasSuffix("}") && (try? DeveloperJSON.parse($0)) != nil }) { return [.jsonLines, .json] }
        if text.hasPrefix("{") || text.hasPrefix("[") { return [.json, .compare, .convert] }
        if text.hasPrefix("curl ") || text.hasPrefix("curl\n") { return [.http] }
        if text.split(separator: ".", omittingEmptySubsequences: false).count == 3 && !text.contains(where: \.isWhitespace), text.hasPrefix("eyJ") { return [.jwt] }
        if text.lowercased().hasPrefix("bearer eyj") { return [.jwt] }
        if text.lowercased().hasPrefix("https://") || text.lowercased().hasPrefix("http://") { return [.url, .qr, .http] }
        if text.utf8.count <= 256 {
            if (text.hasPrefix("#") || text.hasPrefix("rgb(") || text.hasPrefix("hsl(")), (try? UtilityColor.parse(text)) != nil { return [.color, .contrast, .gradient] }
            if text.contains("/"), (try? SecurityUtility.subnet(text)) != nil { return [.subnet] }
            if (try? SemanticVersion(text)) != nil { return [.semver] }

            if UnitTool.reading(text)?.unit != nil { return [.units, .calculator] }
            if TimestampSummary.make(from: text) != nil { return [.worldClock, .time] }
            if (try? CronSchedule(text)) != nil { return [.cron] }
        }
        if text.hasPrefix("<?xml") || text.hasPrefix("<") && text.contains("</") { return [.xmlJSON, .textTools] }
        if text.hasPrefix("# ") || text.hasPrefix("## ") || text.hasPrefix("```") { return [.markdown, .textTools] }
        if text.utf8.count <= 256, text.contains(where: { "+*/^".contains($0) }), (try? MathTool.calculate(text)) != nil { return [.calculator] }
        if text.contains("\n") && (text.contains(": ") || text.contains(",") || text.contains("\t")) { return [.convert, .compare] }
        return [.textTools, .compare, .snippets]
    }
    static func search(_ query: String, input: String, favorites: Set<String>, recents: [String], suggested: [LauncherCommand]? = nil, learnedScores: [String: Int] = [:]) -> [LauncherCommand] {
        ranked(query, favorites: favorites, recents: recents,
               suggested: suggested ?? suggestions(for: input), learnedScores: learnedScores).map(\.command)
    }

    static func ranked(_ query: String, favorites: Set<String>, recents: [String],
                       suggested: [LauncherCommand], learnedScores: [String: Int]) -> [(command: Self, score: Int)] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        return allCases.filter { command in
            let haystack = (command.title + " " + command.keywords).lowercased()
            return terms.allSatisfy { haystack.contains($0) } || command.isNamedWithoutSpaces(query)
        }.map { command in
            var score = favorites.contains(command.id) ? 100 : 0
            // A favorite must not displace the best interpretation of the
            // selection. Explicit search prefixes still take precedence.
            if let i = suggested.firstIndex(of: command) { score += 1_000 - i * 200 }
            if let i = recents.firstIndex(of: command.id) { score += 40 - i }
            // Between equal matches the everyday tool comes first: "a" means Ask
            // AI. Less than a favorite or a recent tool is worth.
            if !query.isEmpty, !command.isDeveloperTool { score += 20 }
            score += min(LauncherUsageStore.maximumBonus, max(0, learnedScores[command.id] ?? 0))
            let title = command.title.lowercased()
            if !query.isEmpty && title.hasPrefix(query.lowercased()) {
                score += 10_000
            } else if !terms.isEmpty && terms.allSatisfy({ term in title.split(whereSeparator: \.isWhitespace).contains { $0.hasPrefix(term) } }) {
                // Whole title words beat incidental substrings: "ai" means
                // Ask AI before the "ai" inside Emails in the larger catalog.
                score += 6_500
            } else if !terms.isEmpty && terms.allSatisfy({ title.contains($0) }) {
                // Every term names the tool itself ("gif" → Video to GIF), which
                // outranks tools that only mention it in their keywords or subtitle.
                score += 5_000
            } else if command.isNamedWithoutSpaces(query) {
                score += 6_500
            }
            return (command: command, score: score)
        }.sorted { $0.score > $1.score }
    }

    /// "worldclock", "texttools": the name typed in one go, from the start of any of its words.
    private func isNamedWithoutSpaces(_ query: String) -> Bool {
        let joined = LauncherAppIndex.words(query).joined()
        guard joined.count >= 3 else { return false }
        let words = LauncherAppIndex.words(title)
        return words.indices.contains { words[$0...].joined().hasPrefix(joined) }
    }
}
