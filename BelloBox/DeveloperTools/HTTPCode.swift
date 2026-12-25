import Foundation

/// The same request as code to paste into a project.
enum HTTPCode: String, CaseIterable {
    case curl = "cURL", javaScript = "JavaScript (fetch)", python = "Python (requests)", swift = "Swift (URLSession)", go = "Go (net/http)"

    func source(_ request: HTTPRequestDraft) -> String {
        let method = request.method.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let headers = request.headerPairs
        switch self {
        case .curl: return request.curlCommand()
        case .javaScript:
            var options = method == "GET" ? [] : ["  method: \(Self.quoted(method))"]
            if !headers.isEmpty { options.append("  headers: {\n" + headers.map { "    \(Self.quoted($0.name)): \(Self.quoted($0.value))" }.joined(separator: ",\n") + "\n  }") }
            if !request.body.isEmpty { options.append("  body: \(Self.quoted(request.body))") }
            return "const response = await fetch(\(Self.quoted(request.url))" + (options.isEmpty ? "" : ", {\n" + options.joined(separator: ",\n") + "\n}") + ");\nconst text = await response.text();"
        case .python:
            var lines = ["import requests", ""]
            var arguments = [Self.quoted(method), Self.quoted(request.url)]
            if !headers.isEmpty { lines += ["headers = {"] + headers.map { "    \(Self.quoted($0.name)): \(Self.quoted($0.value))," } + ["}"]; arguments.append("headers=headers") }
            if !request.body.isEmpty { lines.append("body = \(Self.quoted(request.body))"); arguments.append("data=body.encode()") }
            if lines.count > 2 { lines.append("") }
            lines += ["response = requests.request(\(arguments.joined(separator: ", ")), timeout=30)", "print(response.status_code, response.text)"]
            return lines.joined(separator: "\n")
        case .swift:
            var lines = ["import Foundation", "", "var request = URLRequest(url: URL(string: \(TextUtility.swiftLiteral(request.url)))!)"]
            if method != "GET" { lines.append("request.httpMethod = \(TextUtility.swiftLiteral(method))") }
            lines += headers.map { "request.addValue(\(TextUtility.swiftLiteral($0.value)), forHTTPHeaderField: \(TextUtility.swiftLiteral($0.name)))" }
            if !request.body.isEmpty { lines.append("request.httpBody = Data(\(TextUtility.swiftLiteral(request.body)).utf8)") }
            lines += ["", "let (data, response) = try await URLSession.shared.data(for: request)", "print((response as! HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))"]
            return lines.joined(separator: "\n")
        case .go:
            let body = request.body.isEmpty ? "nil" : "strings.NewReader(\(Self.quoted(request.body)))"
            var lines = ["package main", "", "import (", "\t\"fmt\"", "\t\"io\"", "\t\"log\"", "\t\"net/http\""]
            if !request.body.isEmpty { lines.append("\t\"strings\"") }
            lines += [")", "", "func main() {", "\treq, err := http.NewRequest(\(Self.quoted(method)), \(Self.quoted(request.url)), \(body))", "\tif err != nil {", "\t\tlog.Fatal(err)", "\t}"]
            lines += headers.map { "\treq.Header.Add(\(Self.quoted($0.name)), \(Self.quoted($0.value)))" }
            lines += ["\tres, err := http.DefaultClient.Do(req)", "\tif err != nil {", "\t\tlog.Fatal(err)", "\t}", "\tdefer res.Body.Close()", "\ttext, err := io.ReadAll(res.Body)", "\tif err != nil {", "\t\tlog.Fatal(err)", "\t}", "\tfmt.Println(res.Status, string(text))", "}"]
            return lines.joined(separator: "\n")
        }
    }

    /// JSON's string syntax is also valid in JavaScript, Python and Go.
    private static func quoted(_ text: String) -> String { DeveloperJSON.quoted(text) }
}

extension HTTPRequestDraft {
    var headerPairs: [(name: String, value: String)] {
        headers.components(separatedBy: .newlines).compactMap { line in
            guard let colon = line.dropFirst().firstIndex(of: ":") else { return nil }
            return (line[..<colon].trimmingCharacters(in: .whitespaces), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
    }
}
