import XCTest
@testable import BelloBox

/// Compare for long texts, paths into JSON, and results meant to be read.
final class PlainResultsTests: XCTestCase {
    private func run(_ kind: AdditionalUtilityKind, _ input: String, _ options: [String: String] = [:]) throws -> String {
        try AdditionalUtilityEngine.run(kind, input: input, options: options).text
    }
    private func compact(_ text: String) throws -> String { try DeveloperJSON.parse(text).formatted(pretty: false) }

    // MARK: Compare

    func testLongTextsCompareQuicklyAndExactly() throws {
        var lines = (0..<25_000).map { "line \($0 % 700) \($0)" }
        let left = lines.joined(separator: "\n")
        lines[40] = "changed"; lines.remove(at: 9_000); lines.insert("new", at: 20_000)
        let start = Date(), result = try TextComparison.compare(left, lines.joined(separator: "\n"), mode: .lines, ignoreWhitespace: false)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual([result.added, result.removed], [2, 2])
        XCTAssertEqual(result.rows.filter { $0.kind != .added }.map(\.text).joined(separator: "\n"), left)
        XCTAssertEqual(result.rows.last?.oldLine, 25_000)
        let parts = result.changes()
        XCTAssertLessThan(parts.count, 40)
        XCTAssertEqual(parts.reduce(0) { if case .equal(let range) = $1 { return $0 + range.count }; return $0 + 1 }, result.rows.count)
        guard case .equal(let first)? = parts.first else { return XCTFail("The start is equal") }
        XCTAssertEqual(first, 0..<37)
        XCTAssertGreaterThan(result.changes(opened: [0]).count, parts.count)
        XCTAssertTrue(result.changedText.hasPrefix("⋯ 37 equal lines\n"))
    }

    func testThePatchAppliesWithThePatchTool() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BelloBox-Patch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let long = (0..<60).map { "row \($0)" }
        var other = long; other[3] = "x"; other[8] = "y"; other.remove(at: 40); other.append("end")
        for (index, (a, b)) in [("a\nb\nc\n", "a\nB\nc\n"), ("a\nb", "a\nb\n"), ("a\nb\n", "a\nb"), ("one\n", "one\ntwo\nthree"), (long.joined(separator: "\n") + "\n", other.joined(separator: "\n") + "\n"), ("a\n\n\nb\n", "\na\n\nb\n")].enumerated() {
            let file = folder.appendingPathComponent("f\(index)"), patch = folder.appendingPathComponent("p\(index)")
            try a.write(to: file, atomically: true, encoding: .utf8)
            try TextComparison.patch(a, b).write(to: patch, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/patch")
            process.arguments = ["-s", file.path, patch.path]
            try process.run(); process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "case \(index)")
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), b, "case \(index)")
        }
        XCTAssertEqual(try TextComparison.patch("same\n", "same\n"), "")
    }

    func testAPatchKeepsWindowsLineEndings() throws {
        let patch = try TextComparison.patch("a\r\nb\r\nc\r\n", "a\r\nB\r\nc\r\n")
        XCTAssertEqual(Array(patch.utf8), Array("--- a\n+++ b\n@@ -1,3 +1,3 @@\n a\r\n-b\r\n+B\r\n c\r\n".utf8))
        XCTAssertEqual(try TextComparison.compare("a\r\nb", "a\nb", mode: .lines, ignoreWhitespace: false).notice?.contains("only the first text has Windows line breaks"), true)
    }

    func testTheTwoWaysToWriteAnAccentArePointedOut() throws {
        let result = try TextComparison.compare("a caf\u{E9}", "a cafe\u{301}", mode: .lines, ignoreWhitespace: false)
        XCTAssertEqual([result.added, result.removed], [0, 0])
        XCTAssertEqual(result.notice?.contains("different Unicode characters"), true)
        XCTAssertNil(try TextComparison.compare("a\nb", "b\na", mode: .lines, ignoreWhitespace: false).notice)
        XCTAssertTrue(try TextComparison.patch("caf\u{E9}\n", "cafe\u{301}\n").contains("@@ -1,1 +1,1 @@"), "A patch is about bytes")
    }

    func testAHopelessComparisonGivesUpAndStaysCorrect() async throws {
        var seed: UInt64 = 7
        func lines() -> [Int] { (0..<6_000).map { _ in seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(seed >> 40) % 3 } }
        let a = lines(), b = lines()
        let (removed, inserted, isShortest) = try MyersDifference.changes(from: a, to: b, limit: 200_000, by: ==)
        XCTAssertFalse(isShortest)
        XCTAssertEqual(zip(a, removed).filter { !$1 }.map(\.0), zip(b, inserted).filter { !$1 }.map(\.0))
        let task = Task.detached { try MyersDifference.changes(from: a, to: b, limit: .max, by: ==).isShortest }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled work must stop") } catch { XCTAssertTrue(error is CancellationError) }
    }

    @MainActor func testCopyPatchWorksInTheBackground() async throws {
        let model = UtilityWorkbenchModel(command: .compare, selection: TextSelection(text: "a\nb\n", anchorRect: nil, appName: nil, bundleID: nil, pid: nil), snippets: SnippetStore())
        defer { model.cancel() }
        model.secondInput = "a\nc\n"
        model.copyPatch()
        for _ in 0..<200 where model.message == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "--- a\n+++ b\n@@ -1,2 +1,2 @@\n a\n-b\n+c\n")
    }

    func testCorrectionNeverSwallowsAColor() throws {
        XCTAssertEqual(try compact(XCTUnwrap(JSONRepair.make("{color: #fff, b: 1, c: [#000000, #abcd], d: #ff00ff\n}")).json), ##"{"color":"#fff","b":1,"c":["#000000","#abcd"],"d":"#ff00ff"}"##)
        XCTAssertNil(JSONRepair.make("{color: #tag, b: 1}"), "The value would be lost")
        XCTAssertNil(JSONRepair.make(#"{"a": "unterminated, "b": 1}"#), "b would be lost")
        XCTAssertNil(JSONRepair.make(#"{"a": "unterminated, "c": 1}"#), "c would be lost")
        XCTAssertNotNil(JSONRepair.make(#"{"a": 1, "b"#), "A copy that was cut off")
        XCTAssertEqual(try compact(XCTUnwrap(JSONRepair.make("{a: # note\n 1, # add\n b: [ # bad\n 2]}")).json), #"{"a":1,"b":[2]}"#)
    }

    func testOnlyAnEmptyHeaderIsRemovedFromACurlCommand() throws {
        let draft = try CurlImporter.parse("curl https://example.com -H 'X-Foo: abc:' -H 'Accept:' -H 'X-Bar: '")
        XCTAssertTrue(draft.headers.contains("X-Foo: abc:"))
        XCTAssertFalse(draft.headers.contains("Accept") || draft.headers.contains("X-Bar"))
    }

    // MARK: JSON paths

    private let shop = #"{"store":{"book":[{"title":"A","price":8.95,"tags":["x"]},{"title":"B","price":12,"isbn":"1"},{"title":"C","price":22.5,"isbn":"2"}],"bike":{"price":19.95,"max speed":30}},"limit":10}"#

    func testPathsInTheThreeWaysPeopleWriteThem() throws {
        for (path, expected) in [("$.store.book[*].title", #"["A","B","C"]"#), (".store.book[].title", #"["A","B","C"]"#), ("store.book[0].title", #""A""#), ("/store/book/0/title", #""A""#),
                                 ("$..price", "[8.95,12,22.5,19.95]"), ("$.store.book[-1].title", #""C""#), ("$.store.book[0,2].title", #"["A","C"]"#), ("$.store.book[1:].title", #"["B","C"]"#), ("$.store.book[::-1].title", #"["C","B","A"]"#),
                                 ("$.store.book[?(@.price < $.limit)].title", #"["A"]"#), ("$.store.book[?@.isbn && @.price>15].title", #"["C"]"#), ("$.store.book[?(!@.isbn)].title", #"["A"]"#), ("$.store.book[?(@.title=='B' || @.title == \"C\")].price", "[12,22.5]"),
                                 ("$.store.bike['max speed']", "30"), (".store.bike.\"max speed\"", "30"), ("$.store.bike.*", "[19.95,30]"), ("$", try compact(shop)), (".", try compact(shop)), ("$.store.book[*]['title','price']", #"["A",8.95,"B",12,"C",22.5]"#), ("$..book[0].tags[0]", #"["x"]"#)] {
            XCTAssertEqual(try compact(run(.jsonPointer, shop, ["pointer": path])), expected, path)
        }
    }

    func testAPathThatFindsNothingSaysWhereItStopped() {
        for (path, part) in [("$.store.Book[0]", "Did you mean “book”?"), ("$.store.book.title", "$.store.book is a list"), ("$.store.book[7]", "3 items"), ("$.store.car", "It has book, bike"), ("$.limit.x", "single value"), ("$.store[0]", "is an object"),
                             ("$..nothing", "Nothing in this document"), (".a | .b", "without pipes"), ("$.store.book[?(@.price = 3)]", "=="), ("$.store.book[", "Finish the bracket"), ("$.store.", "Add a name")] {
            XCTAssertThrowsError(try run(.jsonPointer, shop, ["pointer": path]), path) { XCTAssertTrue($0.localizedDescription.contains(part), "\(path): \($0.localizedDescription)") }
        }
        let deep = "$" + String(repeating: "..*", count: 12)
        XCTAssertThrowsError(try run(.jsonPointer, "[" + Array(repeating: "[[[1,2,3]]]", count: 200).joined(separator: ",") + "]", ["pointer": deep]))
    }

    // MARK: XML, plist, headers, cookies

    func testXMLAsTheObjectPeopleExpect() throws {
        XCTAssertEqual(try compact(run(.xmlJSON, #"<feed lang="en"><item id="1"><t>One</t></item><item id="2">Two</item><empty/><item/></feed>"#)),
                       ##"{"feed":{"@lang":"en","item":[{"@id":"1","t":"One"},{"@id":"2","#text":"Two"},""],"empty":""}}"##)
        XCTAssertNil(try AdditionalUtilityEngine.run(.xmlJSON, input: "<a>\n  <b>1</b>\n</a>").notice)
        XCTAssertNotNil(try AdditionalUtilityEngine.run(.xmlJSON, input: "<p>Hello <b>Ada</b>!</p>").notice, "The order of text and elements is lost")
    }

    func testPlistsAsOrdinaryJSONAndBack() throws {
        let json = #"{"name":"Bello","count":3,"ratio":0.5,"on":true,"list":["a",{"type":"x","value":1}]}"#
        let xml = try run(.plist, json, ["mode": "JSON → Plist"])
        for part in ["<integer>3</integer>", "<real>0.5</real>", "<true/>"] { XCTAssertTrue(xml.contains(part), part) }
        XCTAssertEqual(try compact(run(.plist, xml)), json)
        XCTAssertThrowsError(try run(.plist, #"{"a":null}"#, ["mode": "JSON → Plist"])) { XCTAssertTrue($0.localizedDescription.contains("no null")) }
    }

    func testHeadersAndCookiesInPlainWords() throws {
        let headers = try run(.httpHeaders, "HTTP/2 200\nCache-Control: private, max-age=7200\nETag: \"x\"\nStrict-Transport-Security: max-age=31536000; includeSubDomains\nContent-Length: 2048")
        for part in ["HTTP/2 200\n\nCache-Control              private", "Cache-Control: stays fresh for 2 hours", "Cache-Control: only the browser", "HTTPS for 365 days, subdomains too"] { XCTAssertTrue(headers.contains(part), part + "\n" + headers) }
        let cookies = try run(.cookies, "Set-Cookie: id=a%20b; Max-Age=3600; Secure; HttpOnly; SameSite=Lax; Path=/api\nother=1; SameSite=None")
        for part in ["id = a%20b\n  decoded: a b\n  Kept for 1 hour", "Sent only over HTTPS", "Hidden from scripts", "Sent only below /api", "⚠︎ SameSite=None needs Secure", "Lasts until the browser quits"] { XCTAssertTrue(cookies.contains(part), part + "\n" + cookies) }
        XCTAssertEqual(try run(.cookies, "Cookie: a=1; b=x=y", ["mode": "Cookie"]), "a = 1\nb = x=y")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(HTTPFieldNotes.cookieNotes([("expires", "Wed, 09 Jun 2021 10:18:14 GMT")], now: now).first?.hasPrefix("Deleted: it expired"), true)
    }

    func testPathsWithExtremeNumbersAndNestingGiveAnAnswer() throws {
        for path in ["$[-9223372036854775808]", "$[::-9223372036854775808]", "$[-9223372036854775808:]", "$[99999999999]", "$[?" + String(repeating: "!", count: 3_000) + "@.a]", "$[?" + Array(repeating: "@", count: 2_000).joined(separator: "||") + "]"] {
            XCTAssertThrowsError(try run(.jsonPointer, "[1,2,3]", ["pointer": path]), String(path.prefix(40)))
        }
        XCTAssertEqual(try compact(run(.jsonPointer, #"[{"a":1},{"b":1}]"#, ["pointer": "$[?!!@.a]"])), #"[{"a":1}]"#)
    }

    func testAliasesThatExpandWithoutEndAreRefused() {
        var yaml = "a0: &a0 [x,x,x,x,x,x,x,x,x]\n"
        for level in 1...9 { yaml += "a\(level): &a\(level) [" + Array(repeating: "*a\(level - 1)", count: 9).joined(separator: ",") + "]\n" }
        let start = Date()
        XCTAssertThrowsError(try DataConversion.convert(yaml, from: .yaml, to: .json))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testFiltersCompareNumbersByEveryDigit() throws {
        let ids = #"[{"id":9007199254740992},{"id":9007199254740993},{"id":1.50}]"#
        for (filter, expected) in [("@.id==9007199254740993", #"[{"id":9007199254740993}]"#), ("@.id>9007199254740992", #"[{"id":9007199254740993}]"#),
                                   ("@.id<=9007199254740992 && @.id!=1.5", #"[{"id":9007199254740992}]"#), ("@.id==15e-1", #"[{"id":1.50}]"#)] {
            XCTAssertEqual(try compact(run(.jsonPointer, ids, ["pointer": "$[?(\(filter))]"])), expected, filter)
        }
    }

    func testRecognizingMarkdownStaysQuickOnAwkwardText() {
        let start = Date()
        for text in ["-", "- ", "|-", "-|x", "`", "**a", "*", " ", "\n", " \n", "1.", "#", "| --- ", "~", "**a `"] { _ = MarkdownTool.isFormatted(String(repeating: text, count: 40_000)) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertFalse(MarkdownTool.isFormatted(String(repeating: "-", count: 5_000)))
        for text in ["5 ** 2 ** 3", "a ** b", "#hashtag", "it's `", "``", "** not bold **", "1.5 liters\n2.5 liters", "-1\n-2"] { XCTAssertFalse(MarkdownTool.isFormatted(text), text) }
        for text in ["see **this one**.", "| a |\n|:--|--:|\n", "   # Title"] { XCTAssertTrue(MarkdownTool.isFormatted(text), text) }
    }

    func testOnlyAnswersWrittenAsMarkdownOfferAFormattedView() {
        for text in ["## Plan\nDo it", "Use **bold** here", "```swift\nlet a = 1\n```", "- one\n- two", "1. one\n2. two", "| a | b |\n|---|---|\n| 1 | 2 |", "Call `run()` first"] { XCTAssertTrue(MarkdownTool.isFormatted(text), text) }
        for text in ["Plain words.", "- a lone dash", "2 * 3 * 4 = 24", "C# is a language", "a | b", "Dear team,\n\nThe release is ready."] { XCTAssertFalse(MarkdownTool.isFormatted(text), text) }
    }
}
