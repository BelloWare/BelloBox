import Foundation

/// Headers and cookies as a list to read, with a plain sentence where a value needs one.
enum HTTPFieldNotes {
    static func headerList(startLine: String?, fields: [(name: String, value: String)], now: Date = Date()) -> String {
        let width = min(32, fields.map(\.name.count).max() ?? 0)
        var lines = startLine.map { [$0, ""] } ?? []
        lines += fields.map { $0.name + String(repeating: " ", count: max(0, width - $0.name.count) + 2) + $0.value }
        let notes = fields.flatMap { field in explain(field.name.lowercased(), field.value, now: now).map { "\(field.name): \($0)" } }
        if !notes.isEmpty { lines += ["", "IN PLAIN WORDS"] + notes }
        return lines.joined(separator: "\n")
    }

    static func explain(_ name: String, _ value: String, now: Date = Date()) -> [String] {
        let lower = value.lowercased()
        func seconds(_ directive: String) -> Double? {
            LauncherQuickAnswer.match("(?:^|[,;\\s])\(directive)\\s*=\\s*\"?(\\d{1,12})", lower).flatMap { Double($0[0]) }
        }
        switch name {
        case "cache-control":
            var notes: [String] = []
            if lower.contains("no-store") { notes.append("must not be stored anywhere") }
            else if lower.contains("no-cache") { notes.append("may be stored, but is checked with the server before each use") }
            if let age = seconds("max-age"), !lower.contains("no-store") { notes.append(age == 0 ? "is out of date at once" : "stays fresh for \(DeveloperTime.roughly(age))") }
            if let age = seconds("s-maxage") { notes.append("shared caches keep it for \(DeveloperTime.roughly(age))") }
            if let age = seconds("stale-while-revalidate") { notes.append("may be shown \(DeveloperTime.roughly(age)) longer while a new copy loads") }
            if lower.contains("private") { notes.append("only the browser may keep it, no shared cache") }
            if lower.contains("immutable") { notes.append("never changes while fresh") }
            return notes
        case "strict-transport-security":
            return seconds("max-age").map { [$0 == 0 ? "turns the HTTPS-only rule off" : "browsers use only HTTPS for \(DeveloperTime.roughly($0))" + (lower.contains("includesubdomains") ? ", subdomains too" : "")] } ?? ["has no max-age, so browsers ignore it"]
        case "content-length", "x-decoded-content-length":
            return Int64(value).map { $0 >= 1_024 ? [ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)] : [] } ?? ["is not a number"]
        case "age": return Double(value).map { ["has been in a cache for \(DeveloperTime.roughly($0))"] } ?? []
        case "retry-after": return Double(value).map { ["try again in \(DeveloperTime.roughly($0))"] } ?? moment(value, now: now).map { ["try again \($0)"] } ?? []
        case "date", "expires", "last-modified", "sunset": return moment(value, now: now).map { [$0] } ?? (name == "expires" ? ["is already out of date"] : [])
        case "x-content-type-options": return lower == "nosniff" ? ["browsers trust Content-Type and do not guess"] : []
        case "x-frame-options": return lower == "deny" ? ["no page may show this one in a frame"] : lower == "sameorigin" ? ["only pages of the same site may show this one in a frame"] : []
        case "access-control-allow-origin": return value == "*" ? ["any website may read this, without cookies"] : []
        case "authorization", "proxy-authorization": return ["is a credential. Remove it before sharing this text."]
        case "set-cookie": return cookieNotes(attributes(of: value), now: now).filter { $0.hasPrefix("!") }.map { String($0.dropFirst()) }
        default: return []
        }
    }

    /// "in 3 hours" or "2 days ago", for a date in the form HTTP uses.
    static func moment(_ value: String, now: Date) -> String? {
        guard let date = try? DeveloperTime.date(value, zone: TimeZone(secondsFromGMT: 0)!) else { return nil }
        let distance = date.timeIntervalSince(now)
        if abs(distance) < 1 { return "now" }
        return distance > 0 ? "in \(DeveloperTime.roughly(distance))" : "\(DeveloperTime.roughly(-distance)) ago"
    }

    static func attributes(of cookie: String) -> [(name: String, value: String)] {
        cookie.split(separator: ";").dropFirst().map { part in
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            return (pair[0].lowercased(), pair.count > 1 ? pair[1] : "")
        }
    }

    /// What a cookie's attributes mean together. A leading ! marks a problem.
    static func cookieNotes(_ attributes: [(name: String, value: String)], now: Date = Date()) -> [String] {
        func last(_ name: String) -> String? { attributes.last { $0.name == name }?.value }
        var notes: [String] = []
        // Max-Age wins over Expires.
        if let age = last("max-age"), let seconds = Double(age) { notes.append(seconds <= 0 ? "Deleted at once" : "Kept for \(DeveloperTime.roughly(seconds))") }
        else if let expires = last("expires") {
            if let when = moment(expires, now: now) { notes.append(when.hasSuffix("ago") ? "Deleted: it expired \(when)" : "Expires \(when)") } else { notes.append("!The Expires date cannot be read, so it lasts until the browser quits") }
        } else { notes.append("Lasts until the browser quits") }
        let isSecure = last("secure") != nil
        notes.append(isSecure ? "Sent only over HTTPS" : "Also sent over plain HTTP")
        notes.append(last("httponly") != nil ? "Hidden from scripts on the page" : "Scripts on the page can read it")
        switch last("samesite")?.lowercased() {
        case "strict"?: notes.append("Never sent when coming from another site")
        case "lax"?: notes.append("Sent from other sites only when following a link")
        case "none"?: notes.append(isSecure ? "Also sent with requests from other sites" : "!SameSite=None needs Secure, or browsers refuse the cookie")
        case nil: notes.append("No SameSite, which most browsers treat as Lax")
        default: notes.append("!SameSite must be Strict, Lax, or None")
        }
        if let domain = last("domain"), !domain.isEmpty { notes.append("Sent to \(domain.hasPrefix(".") ? String(domain.dropFirst()) : domain) and its subdomains") }
        if let path = last("path"), path != "/", !path.isEmpty { notes.append("Sent only below \(path)") }
        return notes
    }

    static func cookieList(_ cookies: [(name: String, value: String, attributes: [(name: String, value: String)]?)], now: Date = Date()) -> String {
        cookies.map { cookie in
            var lines = ["\(cookie.name) = \(cookie.value)"]
            if let decoded = cookie.value.removingPercentEncoding, decoded != cookie.value { lines.append("  decoded: \(decoded)") }
            if let attributes = cookie.attributes {
                lines += cookieNotes(attributes, now: now).map { $0.hasPrefix("!") ? "  ⚠︎ " + $0.dropFirst() : "  " + $0 }
                if cookie.name.hasPrefix("__Host-"), !(attributes.contains { $0.name == "secure" } && attributes.contains { $0.name == "path" && $0.value == "/" } && !attributes.contains { $0.name == "domain" }) {
                    lines.append("  ⚠︎ __Host- cookies need Secure and Path=/ and no Domain, or browsers refuse them")
                }
            }
            return lines.joined(separator: "\n")
        }.joined(separator: cookies.contains { $0.attributes != nil } ? "\n\n" : "\n")
    }
}
