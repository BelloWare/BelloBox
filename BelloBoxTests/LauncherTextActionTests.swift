import XCTest
@testable import BelloBox

@MainActor
final class LauncherTextActionTests: XCTestCase {
    private var defaults: UserDefaults!
    private var board: NSPasteboard!

    override func setUp() async throws {
        defaults = throwawayDefaults("LauncherTextActionTests")
        board = NSPasteboard(name: .init("LauncherTextActionTests.\(UUID().uuidString)"))
    }
    override func tearDown() async throws { board.releaseGlobally() }

    private func model(_ text: String = "", pid: pid_t? = nil) -> LauncherModel {
        let store = SnippetStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/Snippets.json"))
        let model = LauncherModel(selection: TextSelection(text: text, anchorRect: nil, appName: nil, bundleID: nil, pid: pid),
                                  snippets: store, defaults: defaults, settings: AppSettings(defaults: defaults))
        model.pasteboard = board
        return model
    }
    private func first(_ model: LauncherModel) -> LauncherActionResult? {
        guard case .action(let result)? = model.results.first else { return nil }
        return result
    }

    func testATransformWorksOnTheSelectionAndCopies() {
        let model = model("hello")
        defer { model.cancelAll() }
        var closed = false
        model.onClose = { closed = true }
        model.query = "sha256"
        XCTAssertEqual(first(model)?.output, "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        model.openSelected()
        XCTAssertEqual(board.string(forType: .string), "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        XCTAssertTrue(closed)
    }

    func testTextTypedAfterTheNameIsUsedInsteadOfTheSelection() {
        let model = model("ignored")
        defer { model.cancelAll() }
        model.query = "base64 Hello World"
        XCTAssertEqual(first(model)?.output, "SGVsbG8gV29ybGQ=")
        model.query = "base64 decode SGVsbG8gV29ybGQ"
        XCTAssertEqual(first(model)?.output, "Hello World")
        XCTAssertEqual(model.results.filter { if case .action = $0 { return true }; return false }.count, 1, "The word “decode” is never encoded")
    }

    func testWithoutTextTheActionOpensItsToolAndCopiesNothing() {
        let model = model()
        defer { model.cancelAll() }
        var opened: (LauncherCommand, TextToolsHandoff?)?
        model.onCommand = { opened = ($0, $2.textTools) }
        model.query = "snake case"
        XCTAssertNil(first(model)?.output)
        model.openSelected()
        XCTAssertEqual(opened?.0, .textTools)
        XCTAssertEqual(opened?.1?.caseStyle, .snake)
        XCTAssertNil(board.string(forType: .string))
    }

    func testReplacingNeedsASelectionInAnotherApp() {
        let plain = model("some words")
        defer { plain.cancelAll() }
        plain.query = "uppercase"
        XCTAssertNil(plain.pasteAction)
        let model = model("some words", pid: 4_242)
        defer { model.cancelAll() }
        var pasted: (String, pid_t)?
        model.pasteBack = { pasted = ($0, $1) }
        model.query = "uppercase"
        XCTAssertEqual(model.pasteAction, .replaceSelection(4_242))
        model.pasteSelected()
        XCTAssertEqual(pasted?.0, "SOME WORDS")
        XCTAssertEqual(pasted?.1, 4_242)
        XCTAssertNil(board.string(forType: .string))
    }

    /// Nothing selected: a new value, an answer or a snippet goes to the cursor of the app underneath.
    func testWithoutASelectionTheResultGoesToTheCursor() throws {
        let model = model()
        defer { model.cancelAll() }
        var pasted: [String] = [], closed = 0
        model.pasteBack = { pasted.append("\($1) \($0)") }
        model.onClose = { closed += 1 }
        model.query = "uuid"
        XCTAssertNil(model.pasteAction, "No app underneath")
        model.insertionTarget = (77, "Notes")
        XCTAssertEqual(model.pasteAction, .insert(77, app: "Notes"))
        let value = try XCTUnwrap(first(model)?.output)
        model.pasteSelected()
        model.query = "12*8.5"
        model.pasteSelected()
        XCTAssertEqual(pasted, ["77 " + value, "77 102"])
        XCTAssertEqual(closed, 2)
        model.query = "world clock"
        XCTAssertNil(model.pasteAction, "A tool has nothing to insert")
    }

    func testAGeneratedValueStaysTheSameWhileThePaletteIsOpen() throws {
        let model = model()
        defer { model.cancelAll() }
        model.query = "password 24"
        let shown = try XCTUnwrap(first(model)?.output)
        XCTAssertEqual(shown.count, 24)
        model.toggleFavorite(.json)
        model.setApps(LauncherAppIndex())
        XCTAssertEqual(first(model)?.output, shown)
        model.openSelected()
        XCTAssertEqual(board.string(forType: .string), shown, "What was shown is what is copied")
    }

    func testIdentifiersAreWellFormed() throws {
        let now = Date(timeIntervalSince1970: 1_645_557_742)
        XCTAssertTrue(try DeveloperGenerator.uuid7(now: now).hasPrefix("017f22e2-79b0-7"), "The time in RFC 9562's own example")
        XCTAssertTrue("89ab".contains(Array(try DeveloperGenerator.uuid7())[19]))
        // 01ARYZ6S41 is the time in the ULID specification's example.
        let ulid = try DeveloperGenerator.ulid(now: Date(timeIntervalSince1970: 1_469_918_176.385))
        XCTAssertEqual(ulid.count, 26)
        XCTAssertTrue(ulid.hasPrefix("01ARYZ6S41"), ulid)
        for _ in 0..<50 {
            let password = try DeveloperGenerator.password(length: 8)
            XCTAssertTrue(password.contains(where: \.isNumber) && password.contains(where: \.isUppercase) && password.contains(where: \.isLowercase))
        }
    }

    func testALargeSelectionIsOnlyWorkedOutWhenAskedFor() {
        let model = model(String(repeating: "a line\n", count: 20_000))
        defer { model.cancelAll() }
        model.query = "uppercase"
        XCTAssertNil(first(model)?.output)
        XCTAssertEqual(first(model)?.isDeferred, true)
        model.openSelected()
        XCTAssertEqual(board.string(forType: .string)?.hasPrefix("A LINE\nA LINE"), true)
    }

    func testPastedDocumentsAreInputAndWordsAreSearches() {
        for text in ["{\"a\":1}", "two\nlines", "https://example.com/a?b=c", String(repeating: "word ", count: 30)] { XCTAssertTrue(LauncherSelectionContext.readsAsInput(text), text) }
        for text in ["json", "world clock", "12 * 4", "5 km", "#ff8800", ""] { XCTAssertFalse(LauncherSelectionContext.readsAsInput(text), text) }
    }

    func testUsingTheClipboardKeepsTheSearch() {
        let model = model()
        defer { model.cancelAll() }
        model.query = "md5"
        model.useClipboard("hello")
        XCTAssertEqual(first(model)?.output, "5d41402abc4b2a76b9719d911017c592")
    }

    // MARK: Search

    func testEverydaySearchesFindTheTool() {
        let model = model()
        defer { model.cancelAll() }
        for (query, command) in [("yaml to json", LauncherCommand.convert), ("json to typescript", .jsonCode), ("hex to decimal", .numberBase), ("colour", .color),
                                 ("timezone", .worldClock), ("cidr", .subnet), ("dotenv", .envFile), ("ssl certificate", .certificate), ("translate", .ai),
                                 ("preferences", .settings), ("emoji", .unicode), ("average", .statistics)] {
            model.query = query
            XCTAssertEqual(model.commands.first, command, query)
        }
    }

    func testASpellingMistakeStillFindsTheTool() {
        let model = model()
        defer { model.cancelAll() }
        for (query, command) in [("jsno", LauncherCommand.json), ("regx", .regex), ("timestmap", .time), ("markdwon", .markdown), ("screnshot", .screenshot)] {
            model.query = query
            XCTAssertEqual(model.commands.first, command, query)
        }
        model.query = "zzzzqq"
        XCTAssertTrue(model.results.isEmpty)
    }
}
