import Foundation

struct HTTPRequestDraft: Equatable {
    var method = "GET"
    var url = ""
    var headers = ""
    var body = ""

    func request() throws -> URLRequest {
        guard let parsed = URL(string: url), ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""), parsed.host != nil else {
            throw UtilityError("Enter a complete http:// or https:// request URL.")
        }
        let method = method.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !method.isEmpty, method.utf8.allSatisfy({ (65...90).contains($0) || $0 == 45 }) else { throw UtilityError("Enter a valid HTTP method.") }
        try UtilityLimits.check(body)
        var request = URLRequest(url: parsed)
        request.httpMethod = method
        request.timeoutInterval = 30
        for line in headers.components(separatedBy: "\n") where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            guard !line.contains("\r"), let colon = line.firstIndex(of: ":") else { throw UtilityError("Use one header per line: Name: value.") }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            let tokens = "!#$%&'*+-.^_`|~"
            guard !name.isEmpty, name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || tokens.utf8.contains($0) }) else { throw UtilityError("Invalid HTTP header name.") }
            guard value.unicodeScalars.allSatisfy({ ($0.value >= 32 && $0.value != 127) || $0.value == 9 }) else { throw UtilityError("HTTP header values cannot contain control characters.") }
            // Let URLSession determine framing for the actual edited body.
            guard !["content-length", "transfer-encoding"].contains(name.lowercased()) else { continue }
            request.addValue(value, forHTTPHeaderField: name)
        }
        if !body.isEmpty { request.httpBody = Data(body.utf8) }
        return request
    }

    /// The same request for a terminal; importing it again gives this draft back.
    func curlCommand() -> String {
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let method = method.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = ["curl " + (method == "HEAD" ? "-I " : method == (body.isEmpty ? "GET" : "POST") ? "" : "-X \(method) ") + quoted(url)]
        parts += headers.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { "-H " + quoted($0) }
        if !body.isEmpty { parts.append("--data-raw " + quoted(body)) }
        return parts.joined(separator: " \\\n  ")
    }
}

enum HTTPResponsePart: String, CaseIterable { case body = "Body", headers = "Headers" }

struct HTTPInspectionResult {
    var code = 200
    let status: String
    let headers: String
    let body: String
    func text(_ part: HTTPResponsePart) -> String { part == .body ? body : headers }
    /// The words that go with common codes, always in English like the rest of the app.
    static func reason(_ code: Int) -> String? {
        [200: "OK", 201: "Created", 202: "Accepted", 204: "No Content", 206: "Partial Content", 301: "Moved Permanently", 302: "Found", 303: "See Other",
         304: "Not Modified", 307: "Temporary Redirect", 308: "Permanent Redirect", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
         405: "Method Not Allowed", 406: "Not Acceptable", 408: "Request Timeout", 409: "Conflict", 410: "Gone", 413: "Content Too Large", 415: "Unsupported Media Type",
         418: "I'm a Teapot", 422: "Unprocessable Content", 429: "Too Many Requests", 500: "Internal Server Error", 501: "Not Implemented", 502: "Bad Gateway",
         503: "Service Unavailable", 504: "Gateway Timeout"][code]
    }
}
final class RequestRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // Show 3xx and Location; sending the next request is an explicit action.
    }
}
enum HTTPRequestTool {
    static func send(_ draft: HTTPRequestDraft, configuration: URLSessionConfiguration = .ephemeral) async throws -> HTTPInspectionResult {
        let request = try draft.request()
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration, delegate: RequestRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let start = ProcessInfo.processInfo.systemUptime
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw UtilityError("The server did not return an HTTP response.") }
        var data = Data(), truncated = false
        for try await byte in bytes {
            try Task.checkCancellation()
            if data.count >= 2_000_000 { truncated = true; break }
            data.append(byte)
        }
        let duration = ProcessInfo.processInfo.systemUptime - start
        let headers = http.allHeaderFields.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\n")
        var body = String(data: data, encoding: .utf8) ?? "Binary response (\(data.count.formatted()) bytes)."
        if !truncated, (try? DeveloperJSON.parse(body)) != nil { body = DeveloperJSON.reformatted(body) }
        let status = "HTTP \(http.statusCode)" + (HTTPInspectionResult.reason(http.statusCode).map { " " + $0 } ?? "") + " · \(String(format: "%.0f", duration * 1_000)) ms · \(data.count.formatted()) bytes" + (truncated ? " · preview limited to 2 MB" : "")
        return HTTPInspectionResult(code: http.statusCode, status: status, headers: headers, body: body)
    }
}
