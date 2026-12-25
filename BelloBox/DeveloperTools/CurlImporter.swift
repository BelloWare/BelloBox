import Foundation

/// Reads a request someone copied: a cURL command from a browser, a terminal or
/// API documentation, or a browser's "Copy as fetch". Nothing is executed, no
/// file is read, and no shell variable or command is expanded.
enum CurlImporter {
    struct Reading {
        var draft: HTTPRequestDraft
        /// What the command asked for that this request does differently.
        var notes: [String] = []
    }

    static func parse(_ command: String) throws -> HTTPRequestDraft { try read(command).draft }

    static func recognizes(_ text: String) -> Bool {
        text.prefix(200).range(of: #"^\s*(?:[$%#]\s+)?(?:curl(?:\.exe)?\s|(?:await\s+)?fetch\s*\()"#, options: .regularExpression) != nil
    }

    static func read(_ command: String) throws -> Reading {
        try UtilityLimits.check(command)
        if command.range(of: #"^\s*(?:await\s+)?fetch\s*\("#, options: .regularExpression) != nil { return try readFetch(command) }
        return try readCurl(command)
    }

    // MARK: - cURL

    /// Options that change nothing about the request itself.
    private static let ignored: Set<String> = [
        "-s", "--silent", "-S", "--show-error", "-g", "--globoff", "--compressed", "-i", "--include", "-v", "--verbose", "-N", "--no-buffer",
        "-f", "--fail", "--fail-with-body", "-#", "--progress-bar", "--no-progress-meter", "-q", "--disable", "-4", "--ipv4", "-6", "--ipv6",
        "-0", "--http1.0", "--http1.1", "--http2", "--http2-prior-knowledge", "--http3", "--path-as-is", "-O", "--remote-name", "-J", "--remote-header-name",
        "--tcp-nodelay", "--tlsv1", "--tlsv1.0", "--tlsv1.1", "--tlsv1.2", "--tlsv1.3", "--ssl-no-revoke", "--no-keepalive", "-Z", "--parallel", "--basic"
    ]
    private static let ignoredWithValue: Set<String> = [
        "-o", "--output", "-w", "--write-out", "-m", "--max-time", "--connect-timeout", "--retry", "--retry-delay", "--retry-max-time", "-D", "--dump-header",
        "-c", "--cookie-jar", "--limit-rate", "--ciphers", "--max-redirs", "--keepalive-time", "--trace", "--trace-ascii", "--stderr"
    ]
    private static let noted: [String: String] = [
        "-L": "Redirects are shown, not followed.", "--location": "Redirects are shown, not followed.", "--location-trusted": "Redirects are shown, not followed.",
        "-k": "The server's certificate is still checked.", "--insecure": "The server's certificate is still checked."
    ]
    private static let notedWithValue: [String: String] = [
        "-x": "The proxy is not used.", "--proxy": "The proxy is not used.", "-E": "The client certificate is not used.", "--cert": "The client certificate is not used.",
        "--key": "The client certificate is not used.", "--cacert": "The certificate file is not used.", "--resolve": "The --resolve address is not used."
    ]
    private static let values: Set<String> = [
        "-X", "--request", "-H", "--header", "-d", "--data", "--data-ascii", "--data-binary", "--data-raw", "--data-urlencode", "--json", "--url", "-u", "--user",
        "-b", "--cookie", "-A", "--user-agent", "-e", "--referer", "-F", "--form", "--form-string", "--oauth2-bearer", "-T", "--upload-file"
    ]
    private static let flags: Set<String> = ["-G", "--get", "-I", "--head", "-:", "--next"]

    private static func takesValue(_ option: String) -> Bool { values.contains(option) || ignoredWithValue.contains(option) || notedWithValue[option] != nil }
    private static func isKnown(_ option: String) -> Bool { takesValue(option) || flags.contains(option) || ignored.contains(option) || noted[option] != nil }

    private static func readCurl(_ command: String) throws -> Reading {
        let scan = try scan(command)
        var tokens = scan.tokens, notes: [String] = []
        if let first = tokens.first, ["$", "%", "#"].contains(first) { tokens.removeFirst() }
        guard tokens.first == "curl" || tokens.first == "curl.exe" else { throw UtilityError("Paste a cURL command beginning with curl.") }
        if scan.hasVariables { notes.append("Shell variables stay as written; replace them before sending.") }
        if scan.hasPipeline { notes.append("Only the request is imported, not the commands after it.") }

        var draft = HTTPRequestDraft(), explicitMethod = false, url: String?, headerLines: [String] = [], bodyParts: [String] = [], form: [(String, String)] = []
        var get = false, json = false, index = 1
        func note(_ text: String) { if !notes.contains(text) { notes.append(text) } }
        func setURL(_ value: String) throws {
            guard url == nil else { throw UtilityError("Import one request URL at a time.") }
            url = value
        }
        func addData(_ body: String, isJSON: Bool = false) throws {
            guard form.isEmpty, bodyParts.isEmpty || json == isJSON else { throw UtilityError("Use either JSON data or form data in a single imported request.") }
            bodyParts.append(body); json = isJSON
        }
        func inline(_ body: String) throws -> String {
            guard !body.hasPrefix("@") else { throw UtilityError("File uploads are not imported. Paste the body into the request editor.") }
            return body
        }

        while index < tokens.count {
            let token = tokens[index]; index += 1
            guard token.count > 1, token.hasPrefix("-") else { try setURL(token); continue }
            for (option, attached) in try split(token) {
                var value = attached ?? ""
                if takesValue(option), attached == nil {
                    guard index < tokens.count else { throw UtilityError("Missing value for \(option).") }
                    value = tokens[index]; index += 1
                }
                switch option {
                case "-X", "--request": draft.method = value.uppercased(); explicitMethod = true
                case "-H", "--header":
                    guard !value.contains("\n"), !value.contains("\r") else { throw UtilityError("A header cannot contain a newline.") }
                    // "Name:" removes a default header and "Name;" sends an empty one.
                    if value.hasSuffix(";"), !value.contains(":") { headerLines.append(value.dropLast() + ":") }
                    else if let colon = value.firstIndex(of: ":"), value[value.index(after: colon)...].allSatisfy(\.isWhitespace) { continue }
                    else { headerLines.append(value) }
                case "-A", "--user-agent": headerLines.append("User-Agent: " + value)
                case "-e", "--referer": headerLines.append("Referer: " + value)
                case "--oauth2-bearer": headerLines.append("Authorization: Bearer " + value)
                case "-d", "--data", "--data-ascii", "--data-binary": try addData(inline(value))
                case "--data-raw": try addData(value)
                case "--json": try addData(inline(value), isJSON: true)
                case "--data-urlencode": try addData(urlEncoded(value))
                case "-F", "--form", "--form-string":
                    guard bodyParts.isEmpty else { throw UtilityError("Use either a body or form fields in a single imported request.") }
                    guard let equals = value.firstIndex(of: "=") else { throw UtilityError("Form fields need name=value.") }
                    let text = String(value[value.index(after: equals)...])
                    guard option == "--form-string" || !text.hasPrefix("@") && !text.hasPrefix("<") else { throw UtilityError("File uploads are not imported. Remove the file field, or replace it with text.") }
                    form.append((String(value[..<equals]), text))
                case "-T", "--upload-file": throw UtilityError("File uploads are not imported. Paste the body into the request editor.")
                case "--url": try setURL(value)
                case "-G", "--get": get = true
                case "-I", "--head": draft.method = "HEAD"; explicitMethod = true
                case "-:", "--next": throw UtilityError("Import one request at a time: remove what follows \(option).")
                case "-b", "--cookie":
                    guard value.contains("="), !value.contains("\n"), !value.contains("\r") else { throw UtilityError("Import inline cookies as name=value; cookie files are not read.") }
                    headerLines.append("Cookie: " + value)
                case "-u", "--user": headerLines.append("Authorization: Basic " + Data(value.utf8).base64EncodedString())
                default:
                    if let text = noted[option] ?? notedWithValue[option] { note(text) }
                }
            }
        }
        guard var address = url else { throw UtilityError("The cURL command has no URL.") }
        // curl itself assumes http:// when the scheme is left out.
        if !address.contains("://") { address = "http://" + address }
        draft.url = address
        func has(_ header: String) -> Bool { headerLines.contains { $0.lowercased().hasPrefix(header + ":") } }
        if !form.isEmpty {
            let boundary = "BelloBoxBoundary7d41b838504d"
            draft.body = form.map { "--\(boundary)\r\nContent-Disposition: form-data; name=\"\($0.0.replacingOccurrences(of: "\"", with: "%22"))\"\r\n\r\n\($0.1)\r\n" }.joined() + "--\(boundary)--\r\n"
            headerLines.removeAll { $0.lowercased().hasPrefix("content-type:") }
            headerLines.append("Content-Type: multipart/form-data; boundary=\(boundary)")
            if !explicitMethod { draft.method = "POST" }
        } else if !bodyParts.isEmpty {
            draft.body = bodyParts.joined(separator: json ? "" : "&")
            if get {
                draft.url = try adding(query: draft.body, to: address)
                draft.body = ""
            } else {
                if !explicitMethod { draft.method = "POST" }
                if !has("content-type") { headerLines.append(json ? "Content-Type: application/json" : "Content-Type: application/x-www-form-urlencoded") }
            }
        }
        if json && !has("accept") { headerLines.append("Accept: application/json") }
        draft.headers = headerLines.joined(separator: "\n")
        _ = try draft.request()
        return Reading(draft: draft, notes: notes)
    }

    /// "--data=x" and the bundled short form "-sSLd x" as single options. A value
    /// is only split off when an option is read, so a body such as '-dhello' that
    /// belongs to the option before it stays literal.
    private static func split(_ token: String) throws -> [(option: String, value: String?)] {
        func unsupported(_ option: String) -> UtilityError { UtilityError("Unsupported cURL option: \(option). Remove it or configure the request in the editor.") }
        if token.hasPrefix("--") {
            if let equals = token.firstIndex(of: "="), takesValue(String(token[..<equals])) {
                return [(String(token[..<equals]), String(token[token.index(after: equals)...]))]
            }
            guard isKnown(token) else { throw unsupported(token) }
            return [(token, nil)]
        }
        var found: [(String, String?)] = [], rest = token.dropFirst()
        while let letter = rest.first {
            let option = "-\(letter)"
            rest = rest.dropFirst()
            guard isKnown(option) else { throw unsupported(option) }
            if takesValue(option) { return found + [(option, rest.isEmpty ? nil : String(rest))] }
            found.append((option, nil))
        }
        return found
    }

    /// curl's rules: "text", "=text", or "name=text", with only the text encoded.
    private static func urlEncoded(_ value: String) throws -> String {
        func encode(_ text: String) -> String { TextEncoder.encode(text, .url).replacingOccurrences(of: "%20", with: "+") }
        guard !value.hasPrefix("@"), value.range(of: #"^[^=]+@"#, options: .regularExpression) == nil || value.contains("=") else {
            throw UtilityError("File uploads are not imported. Paste the body into the request editor.")
        }
        guard let equals = value.firstIndex(of: "=") else { return encode(value) }
        let name = value[..<equals]
        return (name.isEmpty ? "" : name + "=") + encode(String(value[value.index(after: equals)...]))
    }

    private static func adding(query: String, to url: String) throws -> String {
        guard var parts = URLComponents(string: url) else { throw UtilityError("Invalid URL.") }
        let query = [parts.percentEncodedQuery, query].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "&")
        // Validate before assigning percentEncodedQuery, which otherwise traps on invalid escapes.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(charactersIn: "%")
        guard query.addingPercentEncoding(withAllowedCharacters: allowed) == query,
              query.removingPercentEncoding != nil else { throw UtilityError("GET data must be URL-encoded before importing.") }
        parts.percentEncodedQuery = query
        return parts.string ?? url
    }

    // MARK: - Shell words

    static func tokenize(_ command: String) throws -> [String] { try scan(command).tokens }

    private static func scan(_ command: String) throws -> (tokens: [String], hasVariables: Bool, hasPipeline: Bool) {
        let chars = Array(command)
        var tokens: [String] = [], token = "", started = false, variables = false, pipeline = false, i = 0
        func finish() { if started { tokens.append(token); token = ""; started = false } }
        /// `$NAME` or `${NAME}` stays as written; anything that runs something is refused.
        func variable() throws {
            let next = i + 1 < chars.count ? chars[i + 1] : " "
            guard next != "(" else { throw UtilityError("Shell operators and expansion are not imported. Replace $(…) with its value.") }
            if next.isLetter || next == "_" || next == "{" { variables = true }
            token.append("$"); started = true
        }
        scanning: while i < chars.count {
            let c = chars[i]
            switch c {
            case "\\":
                guard i + 1 < chars.count else { throw UtilityError("The cURL command has an unclosed quote or trailing escape.") }
                i += 1
                if !chars[i].isNewline { token.append(chars[i]); started = true }
            case "'":
                guard let end = chars[(i + 1)...].firstIndex(of: "'") else { throw UtilityError("The cURL command has an unclosed quote or trailing escape.") }
                token.append(contentsOf: chars[(i + 1)..<end]); started = true; i = end
            case "$" where i + 1 < chars.count && chars[i + 1] == "'":
                (token, i) = try ansiQuoted(chars, from: i + 2, into: token); started = true
            case "\"", "$" where i + 1 < chars.count && chars[i + 1] == "\"":
                if c == "$" { i += 1 }
                started = true; i += 1
                while true {
                    guard i < chars.count else { throw UtilityError("The cURL command has an unclosed quote or trailing escape.") }
                    if chars[i] == "\"" { break }
                    if chars[i] == "`" { throw UtilityError("Shell operators and expansion are not imported. Replace `…` with its value.") }
                    if chars[i] == "\\", i + 1 < chars.count {
                        i += 1
                        if chars[i].isNewline { i += 1; continue }
                        if !"$`\"\\".contains(chars[i]) { token.append("\\") }
                        token.append(chars[i])
                    } else if chars[i] == "$" { try variable() }
                    else { token.append(chars[i]) }
                    i += 1
                }
            case "$": try variable()
            case "`": throw UtilityError("Shell operators and expansion are not imported. Replace `…` with its value.")
            case ";", "|", "&", "<", ">", "\n", "\r\n":
                if c.isNewline, started || tokens.isEmpty || !chars[i...].contains(where: { !$0.isWhitespace }) { finish(); break }
                // An address typed without quotes: https://example.com/?a=1&b=2
                if c == "&", started, i + 1 < chars.count, chars[i + 1].isLetter || chars[i + 1] == "_", token.contains("?") { token.append(c); break }
                // "2>/dev/null" starts with a number that belongs to the redirection.
                if c == ">", token.allSatisfy(\.isNumber) { token = ""; started = false }
                finish(); pipeline = true
                break scanning
            default:
                if c.isWhitespace { finish() } else { token.append(c); started = true }
            }
            i += 1
        }
        finish()
        return (tokens, variables, pipeline)
    }

    /// Chrome quotes a body as $'…' as soon as it holds a quote or an exclamation mark.
    private static func ansiQuoted(_ chars: [Character], from start: Int, into prefix: String) throws -> (String, Int) {
        var bytes: [UInt8] = Array(prefix.utf8), i = start
        func digits(_ count: Int, radix: Int) -> UInt32? {
            var text = ""
            while text.count < count, i + 1 < chars.count, let digit = chars[i + 1].hexDigitValue, digit < radix { text.append(chars[i + 1]); i += 1 }
            return UInt32(text, radix: radix)
        }
        while i < chars.count {
            let c = chars[i]
            if c == "'" { return (String(decoding: bytes, as: UTF8.self), i) }
            guard c == "\\", i + 1 < chars.count else { bytes += Array(String(c).utf8); i += 1; continue }
            i += 1
            switch chars[i] {
            case "n": bytes.append(10)
            case "r": bytes.append(13)
            case "t": bytes.append(9)
            case "a": bytes.append(7)
            case "b": bytes.append(8)
            case "e", "E": bytes.append(27)
            case "f": bytes.append(12)
            case "v": bytes.append(11)
            case "x": if let value = digits(2, radix: 16) { bytes.append(UInt8(value)) }
            case "u", "U":
                guard var code = digits(chars[i] == "u" ? 4 : 8, radix: 16) else { break }
                // A character outside the basic plane arrives as two halves.
                if (0xD800..<0xDC00).contains(code), i + 2 < chars.count, chars[i + 1] == "\\", chars[i + 2] == "u" {
                    i += 2
                    if let low = digits(4, radix: 16), (0xDC00..<0xE000).contains(low) { code = 0x10000 + (code - 0xD800) << 10 + (low - 0xDC00) }
                }
                if let scalar = Unicode.Scalar(code) { bytes += Array(String(Character(scalar)).utf8) }
            case "0"..."7":
                i -= 1
                if let value = digits(3, radix: 8) { bytes.append(UInt8(truncatingIfNeeded: value)) }
            default: bytes += Array(String(chars[i]).utf8)
            }
            i += 1
        }
        throw UtilityError("The cURL command has an unclosed quote or trailing escape.")
    }

    // MARK: - fetch

    private static func readFetch(_ text: String) throws -> Reading {
        let unreadable = UtilityError("Paste fetch(\"https://…\", { … }) with its values written out.")
        guard let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")"), open < close,
              let list = JSONRepair.make("[" + text[text.index(after: open)..<close] + "]")?.json ?? Optional("[" + text[text.index(after: open)..<close] + "]"),
              case .array(let arguments)? = try? DeveloperJSON.parse(list, allowsDuplicates: true),
              case .string(let url)? = arguments.first else { throw unreadable }
        var draft = HTTPRequestDraft(url: url), notes: [String] = []
        if arguments.count > 1 {
            guard case .object(let options) = arguments[1] else { throw unreadable }
            if case .string(let method)? = options["method"] { draft.method = method.uppercased() }
            if case .object(let headers)? = options["headers"] { draft.headers = headers.map { "\($0.key): \($0.value.scalarText)" }.joined(separator: "\n") }
            if case .string(let body)? = options["body"] { draft.body = body }
            if case .string("include")? = options["credentials"] { notes.append("Your browser's cookies are not included.") }
        }
        _ = try draft.request()
        return Reading(draft: draft, notes: notes)
    }
}
