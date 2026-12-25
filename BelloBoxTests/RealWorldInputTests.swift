import XCTest
@testable import BelloBox

/// Input the way it arrives from terminals, browsers, logs and other tools.
final class RealWorldInputTests: XCTestCase {
    private func repaired(_ text: String) throws -> DeveloperJSON { try DeveloperJSON.parse(XCTUnwrap(JSONRepair.make(text), text).json) }

    // MARK: JSON

    func testFieldsKeepTheirOrderInEveryTool() throws {
        let json = #"{"zeta":1,"alpha":{"y":2,"b":3},"mid":[{"k":1,"a":2}]}"#
        XCTAssertEqual(try DeveloperJSON.parse(json).formatted(pretty: false), json)
        XCTAssertEqual(try DeveloperJSON.parse(json).formatted(pretty: false, sortsKeys: true), #"{"alpha":{"b":3,"y":2},"mid":[{"a":2,"k":1}],"zeta":1}"#)
        XCTAssertEqual(try DataConversion.convert("z: 1\na: 2\nm: 3", from: .yaml, to: .json).text, "{\n  \"z\": 1,\n  \"a\": 2,\n  \"m\": 3\n}")
        XCTAssertEqual(try DataConversion.convert(#"[{"z":1,"a":2},{"a":3,"b":4}]"#, from: .json, to: .csv).text.components(separatedBy: .newlines).first, "z,a,b")
        XCTAssertEqual(try DeveloperJSON.parse(#"{"a":1,"b":2}"#), try DeveloperJSON.parse(#"{"b":2,"a":1}"#), "Order never makes two objects different")
    }

    func testAlmostJSONIsCorrected() throws {
        let expected = try DeveloperJSON.parse(#"{"name":"Ada","ok":true,"tags":["x","y"],"none":null}"#)
        for text in [
            "{\n  // who\n  \"name\": \"Ada\", /* fine */\n  \"ok\": true,\n  \"tags\": [\"x\", \"y\",],\n  \"none\": null,\n}",
            "{name: 'Ada', ok: true, tags: ['x', 'y'], none: null}",
            "{'name': 'Ada', 'ok': True, 'tags': ['x', 'y'], 'none': None}",
            "{u'name': u'Ada', 'ok': True, 'tags': ['x', 'y'], 'none': None}",
            "{“name”: “Ada”, “ok”: true, “tags”: [“x”, “y”], “none”: null}",
            "```json\n{\"name\":\"Ada\",\"ok\":true,\"tags\":[\"x\",\"y\"],\"none\":null}\n```",
            "const user = {name: \"Ada\", ok: true, tags: [\"x\", \"y\"], none: undefined};",
            #"{\"name\":\"Ada\",\"ok\":true,\"tags\":[\"x\",\"y\"],\"none\":null}"#,
            #"{"name":"Ada" "ok":true "tags":["x" "y"] "none":null}"#
        ] { XCTAssertEqual(try repaired(text), expected, text) }
        XCTAssertEqual(try repaired("{\"a\":1}\n{\"a\":2}\n"), try DeveloperJSON.parse(#"[{"a":1},{"a":2}]"#))
    }

    func testOtherLanguagesAreNotTurnedIntoJSON() {
        for text in ["SELECT * FROM users", "body { color: red; }", "function f() { return {a: 1}; }", "{{name}}", "Hello, world", "", "   ", "https://example.com/a?b=c"] {
            XCTAssertNil(JSONRepair.make(text), text)
        }
    }

    func testACorrectedCopySaysSoAndValidJSONSaysNothing() throws {
        let corrected = try JSONFormatTool.run("{a: 1,}", mode: "Pretty-print", sortsKeys: false)
        XCTAssertEqual(corrected.text, "{\n  \"a\": 1\n}")
        XCTAssertNotNil(corrected.notice)
        XCTAssertNil(try JSONFormatTool.run(#"{"a":1}"#, mode: "Pretty-print", sortsKeys: false).notice)
        XCTAssertThrowsError(try JSONFormatTool.run("{a: 1,}", mode: "Validate", sortsKeys: false), "Validate stays strict")
    }

    // MARK: cURL and fetch

    func testChromeQuotingImports() throws {
        let command = #"curl 'https://example.invalid/v1?limit=10' \\#n  -H 'accept: application/json' \\#n  -b 'sid=1; theme=dark' \\#n  --data-raw $'{"name":"it\'s \u0021 \ud83d\udc4d\n"}' \\#n  --compressed"#
        let draft = try CurlImporter.parse(command)
        XCTAssertEqual(draft.method, "POST")
        XCTAssertEqual(draft.body, "{\"name\":\"it's ! 👍\n\"}")
        XCTAssertTrue(draft.headers.contains("Cookie: sid=1; theme=dark"))
    }

    func testTerminalAndDocumentationCommandsImport() throws {
        let piped = try CurlImporter.read("$ curl -sSL -XPOST localhost:3000/api -d 'a=1' -d b=2 | jq .")
        XCTAssertEqual(piped.draft, HTTPRequestDraft(method: "POST", url: "http://localhost:3000/api", headers: "Content-Type: application/x-www-form-urlencoded", body: "a=1&b=2"))
        XCTAssertTrue(piped.notes.contains("Only the request is imported, not the commands after it."))
        XCTAssertTrue(piped.notes.contains("Redirects are shown, not followed."))
        XCTAssertEqual(try CurlImporter.parse("curl https://example.invalid/?a=1&b=2 2>/dev/null").url, "https://example.invalid/?a=1&b=2")
        XCTAssertEqual(try CurlImporter.parse("curl -G --data-urlencode 'q=a b&c' https://example.invalid/s").url, "https://example.invalid/s?q=a+b%26c")
        XCTAssertTrue(try CurlImporter.parse("curl -F name=Ada https://example.invalid").body.contains("name=\"name\"\r\n\r\nAda\r\n"))
        XCTAssertThrowsError(try CurlImporter.parse("curl -F file=@a.png https://example.invalid"))
        XCTAssertThrowsError(try CurlImporter.parse("curl https://a.invalid\ncurl https://b.invalid"))
    }

    func testBrowserFetchImports() throws {
        let reading = try CurlImporter.read("fetch(\"https://example.invalid/api\", {\n  \"headers\": { \"accept\": \"*/*\" },\n  \"body\": \"{\\\"a\\\":1}\",\n  \"method\": \"POST\",\n  \"credentials\": \"include\"\n});")
        XCTAssertEqual(reading.draft, HTTPRequestDraft(method: "POST", url: "https://example.invalid/api", headers: "accept: */*", body: #"{"a":1}"#))
        XCTAssertEqual(reading.notes, ["Your browser's cookies are not included."])
        XCTAssertFalse(CurlImporter.recognizes("curly braces are fun"))
    }

    func testARequestBecomesCode() {
        let draft = HTTPRequestDraft(method: "POST", url: "https://example.invalid/a", headers: "X-A: \"q\"", body: "{\"a\":\"é\n\"}")
        for (code, parts) in [
            (HTTPCode.javaScript, [#"fetch("https://example.invalid/a""#, #"method: "POST""#, #""X-A": "\"q\"""#, #"body: "{\"a\":\"é\n\"}""#]),
            (.python, [#"requests.request("POST", "https://example.invalid/a", headers=headers, data=body.encode(), timeout=30)"#]),
            (.go, [#"http.NewRequest("POST", "https://example.invalid/a", strings.NewReader("#, #"req.Header.Add("X-A", "\"q\"")"#]),
            (.swift, [#"request.httpMethod = "POST""#])
        ] { for part in parts { XCTAssertTrue(code.source(draft).contains(part), "\(code.rawValue) lacks \(part)") } }
    }

    // MARK: YAML and CSV

    func testComposeAndKubernetesFilesConvert() throws {
        let compose = "x: &base\n  image: a\n  restart: always\nweb:\n  <<: *base\n  image: b\n8080: yes\n"
        XCTAssertEqual(try DeveloperJSON.parse(DataConversion.convert(compose, from: .yaml, to: .json).text),
                       try DeveloperJSON.parse(#"{"x":{"image":"a","restart":"always"},"web":{"image":"b","restart":"always"},"8080":"yes"}"#))
        XCTAssertEqual(try DeveloperJSON.parse(DataConversion.convert("kind: A\n---\nkind: B\n---\n", from: .yaml, to: .json).text), try DeveloperJSON.parse(#"[{"kind":"A"},{"kind":"B"}]"#))
    }

    func testYAMLIsQuotedOnlyWhereNeededAndReadsBackTheSame() throws {
        let json = #"{"version":"3.8","path":"/usr/bin","note":"hello world","yes":"no","n":"007","at":"@x","dash":"- a","lines":"a\nb\n","lead":" x\ny","hand":"👍","raw":"\\U0001F44D\n👍","empty":"","colon":"a: b"}"#
        let yaml = try DataConversion.convert(json, from: .json, to: .yaml).text
        for line in ["version: \"3.8\"", "path: /usr/bin", "note: hello world", "hand: \"👍\"", "lines: |\n  a\n  b"] { XCTAssertTrue(yaml.contains(line), "\(line) in\n\(yaml)") }
        XCTAssertEqual(try DeveloperJSON.parse(DataConversion.convert(yaml, from: .yaml, to: .json).text), try DeveloperJSON.parse(json))
    }

    func testYAMLMistakesAreExplained() {
        for (text, expected) in [("a:\n\t- 1", "Line 2, column 1: YAML is indented with spaces, not tabs."), ("a: 1\na: 2", "“a”"),
                                 ("a: \"x", "The text ends before a quote or bracket is closed."), ("a: @x", "needs quotes"), ("ok: 1\n---\nb: [", "The text ends")] {
            XCTAssertThrowsError(try DataConversion.convert(text, from: .yaml, to: .json), text) { XCTAssertTrue($0.localizedDescription.contains(expected), $0.localizedDescription) }
        }
    }

    func testSpreadsheetExportsAreRead() throws {
        for (text, separator) in [("a,b\n1,2", ","), ("a;b\n1,5;2", ";"), ("a\tb\n1\t2", "\t"), ("a|b\n1|2", "|"), ("\"x;y\",b\n1,2", ",")] as [(String, Character)] {
            XCTAssertEqual(CSVCodec.delimiter(of: text), separator, text)
        }
        XCTAssertNil(CSVCodec.delimiter(of: "one\ntwo"))
        XCTAssertEqual(try CSVCodec.rows("\u{FEFF}name,size\r\nPipe,5\" wide\r\n\r\n\"\"\r\n"), [["name", "size"], ["Pipe", "5\" wide"], [""]])
        XCTAssertEqual(try CSVCodec.rows((0..<20_000).map { "\($0),x" }.joined(separator: "\n")).count, 20_000)
    }

    func testTheKindOfDataIsRecognized() {
        for (text, format) in [("# a, b\nkey: 1", DataFormat.yaml), ("name: x, y", .yaml), ("- a, b\n- c", .yaml), ("a, b\n1, 2", .csv), ("x;y\n1;2", .csv), ("{\"a\":1}", .json)] {
            XCTAssertEqual(DataConversion.detectFormat(text), format, text)
        }
    }
}
