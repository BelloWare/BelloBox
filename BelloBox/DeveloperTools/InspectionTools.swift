import Foundation

enum JWTInspector {
    struct Reading {
        let text: String
        /// "Expires in 3 hours", or nil for a token without an expiry.
        var expiry: String?
        var isExpired = false
        /// Nil until a key is given to check the token with.
        var signature: JWTSignature.Outcome?
    }
    static func inspect(_ raw: String, now: Date = Date()) throws -> String { try read(raw, now: now).text }

    static func read(_ raw: String, key: String = "", now: Date = Date()) throws -> Reading {
        try UtilityLimits.check(raw)
        var token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.lowercased().hasPrefix("bearer ") { token = String(token.dropFirst(7)) }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count != 5 else { throw UtilityError("This is an encrypted JWT (JWE). Its payload needs a decryption key and cannot be decoded here.") }
        guard parts.count == 3 else { throw UtilityError("A signed JWT has three dot-separated parts: header.payload.signature.") }
        func decode(_ part: Substring) throws -> (json: DeveloperJSON, text: String) {
            guard !part.isEmpty, part.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else {
                throw UtilityError("The token contains an invalid Base64URL segment.")
            }
            var base64 = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
            guard let data = Data(base64Encoded: base64), let text = String(data: data, encoding: .utf8) else { throw UtilityError("The token segment is not UTF-8 JSON.") }
            let json = try DeveloperJSON.parse(text)
            guard case .object = json else { throw UtilityError("JWT header and payload must be JSON objects.") }
            return (json, DeveloperJSON.reformatted(text))
        }
        let header = try decode(parts[0]), payload = try decode(parts[1])
        var times: [String] = [], reading: (expiry: String, isExpired: Bool)?
        if case .object(let claims) = payload.json {
            let formatter = ISO8601DateFormatter()
            for (key, label) in [("exp", "Expires"), ("iat", "Issued"), ("nbf", "Not before")] {
                if let claim = claims[key] {
                    guard case .number(let number) = claim, let seconds = Double(number), seconds.isFinite,
                          seconds >= -62_135_596_800, seconds <= 253_402_300_799 else {
                        times.append("\(label): invalid numeric date"); continue
                    }
                    let date = Date(timeIntervalSince1970: seconds)
                    if key == "exp" {
                        reading = date <= now ? ("Expired \(DeveloperTime.roughly(now.timeIntervalSince(date))) ago", true) : ("Expires in \(DeveloperTime.roughly(date.timeIntervalSince(now)))", false)
                    }
                    let relative = key == "exp" ? (date <= now ? " · expired \(DeveloperTime.roughly(now.timeIntervalSince(date))) ago" : " · in \(DeveloperTime.roughly(date.timeIntervalSince(now)))") : ""
                    times.append("\(label): \(formatter.string(from: date))\(relative)")
                }
            }
        }
        var signature: JWTSignature.Outcome?
        if case .object(let fields) = header.json, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { signature = JWTSignature.check(token: token, header: fields, key: key) }
        let verdict: String
        switch signature {
        case .valid(let detail)?: verdict = "DECODED · SIGNATURE VALID (\(detail))"
        case .mismatch?: verdict = "DECODED · SIGNATURE DOES NOT MATCH THIS KEY"
        default: verdict = "DECODED · SIGNATURE NOT VERIFIED"
        }
        let lines = [verdict, ""] + (times.isEmpty ? [] : ["TIMES (UTC)"] + times + [""])
            + ["PAYLOAD", payload.text, "", "HEADER", header.text]
        return Reading(text: lines.joined(separator: "\n"), expiry: reading?.expiry, isExpired: reading?.isExpired == true, signature: signature)
    }
}

struct RegexInspection {
    let ranges: [NSRange]
    let details: String
    let extracted: String
    let replaced: String
}
enum RegexTester {
    /// Starting points for the pattern field; each is meant to be edited further.
    static let commonPatterns: [(name: String, pattern: String)] = [
        ("Email address", #"[\w.+-]+@[\w-]+(?:\.[\w-]+)+"#),
        ("Web address", #"https?://[^\s<>"')\]]+"#),
        ("Number", #"-?\d+(?:\.\d+)?"#),
        ("Date (2026-12-23)", #"\b(\d{4})-(\d{2})-(\d{2})\b"#),
        ("Time (18:30)", #"\b([01]?\d|2[0-3]):([0-5]\d)(?::([0-5]\d))?\b"#),
        ("IPv4 address", #"\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b"#),
        ("UUID", #"\b[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\b"#),
        ("Hex color", ##"#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3,4})\b"##),
        ("Text in quotes", #""([^"\n]*)""#),
        ("Repeated word", #"\b(\w+)\s+\1\b"#),
        ("Spaces at line end", #"[ \t]+$"#)
    ]

    static func inspect(text: String, pattern: String, replacement: String, caseInsensitive: Bool, multiline: Bool, timeout: TimeInterval = 0.3) throws -> RegexInspection {
        guard text.utf8.count <= 100_000, pattern.utf8.count <= 4_000 else { throw UtilityError("Regex testing supports 100 KB of text and a 4 KB pattern.") }
        guard !pattern.isEmpty else { throw UtilityError("Enter a regular expression.") }
        var options: NSRegularExpression.Options = []
        if caseInsensitive { options.insert(.caseInsensitive) }
        if multiline { options.insert(.anchorsMatchLines) }
        let regex = try NSRegularExpression(pattern: pattern, options: options)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var matches: [NSTextCheckingResult] = [], stopped = false
        regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(text.startIndex..., in: text)) { match, _, stop in
            if ProcessInfo.processInfo.systemUptime > deadline || Task.isCancelled || matches.count >= 1_000 {
                stopped = true; stop.pointee = true; return
            }
            if let match { matches.append(match) }
        }
        guard !stopped else { throw UtilityError("Stopped after the time or 1,000-match limit. Narrow the text or simplify the pattern.") }
        let ns = text as NSString
        var details: [String] = [], extracted: [String] = []
        for (index, match) in matches.enumerated() {
            let value = ns.substring(with: match.range)
            extracted.append(value)
            details.append("\(index + 1). [\(match.range.location)..<\(NSMaxRange(match.range))] \(value)")
            for group in 1..<match.numberOfRanges {
                let range = match.range(at: group)
                details.append("   $\(group): " + (range.location == NSNotFound ? "(not matched)" : ns.substring(with: range)))
            }
        }
        // Reuse the bounded match results; never run the expression a second time for replacement.
        let output = NSMutableString(string: text)
        for match in matches.reversed() {
            output.replaceCharacters(in: match.range, with: regex.replacementString(for: match, in: text, offset: 0, template: replacement))
        }
        return RegexInspection(ranges: matches.map(\.range), details: details.isEmpty ? "No matches." : details.joined(separator: "\n"), extracted: extracted.joined(separator: "\n"), replaced: output as String)
    }
}

struct URLParameter: Identifiable, Equatable {
    var id = UUID()
    var name: String
    var value: String
    var hasValue: Bool = true
}
struct URLInspection: Equatable {
    var scheme: String
    var host: String
    var port: String
    var path: String
    var fragment: String
    var parameters: [URLParameter]
    private var components: URLComponents

    init(_ text: String) throws {
        try UtilityLimits.check(text)
        guard let c = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = c.scheme, ["https", "http"].contains(scheme.lowercased()), let host = c.host, !host.isEmpty else {
            throw UtilityError("Enter a complete http:// or https:// URL.")
        }
        components = c
        self.scheme = scheme
        self.host = host
        port = c.port.map(String.init) ?? ""
        path = c.path
        fragment = c.fragment ?? ""
        parameters = (c.queryItems ?? []).map { URLParameter(name: $0.name, value: $0.value ?? "", hasValue: $0.value != nil) }
    }
    /// Parameters that only tell a site where a visitor came from.
    static func isTracking(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.hasPrefix("utm_") || ["fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "twclid", "ttclid", "yclid", "igshid", "igsh", "li_fat_id", "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok", "vero_id", "oly_enc_id", "oly_anon_id"].contains(name)
    }
    var trackingCount: Int { parameters.lazy.filter { Self.isTracking($0.name) }.count }
    mutating func removeTracking() { parameters.removeAll { Self.isTracking($0.name) } }

    func rebuilt() throws -> String {
        var c = components
        c.scheme = scheme
        c.host = host
        if port.isEmpty { c.port = nil }
        else {
            guard let number = Int(port), (1...65535).contains(number) else { throw UtilityError("The port must be between 1 and 65535.") }
            c.port = number
        }
        c.path = path
        c.fragment = fragment.isEmpty ? nil : fragment
        c.queryItems = parameters.isEmpty ? nil : parameters.map { URLQueryItem(name: $0.name, value: $0.hasValue ? $0.value : nil) }
        guard !host.isEmpty, !host.contains(where: \.isWhitespace), let url = c.url else { throw UtilityError("The edited URL is invalid.") }
        return url.absoluteString
    }
}
