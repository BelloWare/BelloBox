import AppKit
import SwiftUI
import XCTest
@testable import BelloBox

/// Undo, find, closing and reopening, driven through the native views people type in.
@MainActor
final class KeyboardFlowTests: XCTestCase {
    private final class TextBox: ObservableObject { @Published var text = "" }
    private struct EditorHost: View {
        @ObservedObject var box: TextBox
        var body: some View { LiteralTextEditor(text: $box.text, label: "Test", focusesWhenAttached: true) }
    }
    private var windows: [NSWindow] = []
    private var defaultsNames: [String] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        defaultsNames.forEach { UserDefaults().removePersistentDomain(forName: $0) }
        super.tearDown()
    }
    private func settings() -> AppSettings {
        let name = "BelloBoxTests.Keyboard.\(UUID().uuidString)"
        defaultsNames.append(name)
        return AppSettings(defaults: UserDefaults(suiteName: name)!)
    }
    private func window(_ view: NSView, size: NSSize = NSSize(width: 500, height: 400)) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        return window
    }
    private func pump(_ seconds: TimeInterval = 0.08) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private func descendants(of view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants(of: $0) } }
    private func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }
    private func selection(_ text: String) -> BelloBox.TextSelection { BelloBox.TextSelection(text: text, anchorRect: nil, appName: nil, bundleID: nil, pid: nil) }
    private func model(_ command: LauncherCommand, _ text: String = "") -> UtilityWorkbenchModel {
        UtilityWorkbenchModel(command: command, selection: selection(text), snippets: SnippetStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("keyboard-\(UUID()).json")))
    }

    // MARK: Undo

    func testClearingTextFromAButtonIsOneUndoStepAndKeepsEarlierTyping() throws {
        let box = TextBox()
        let window = window(NSHostingView(rootView: EditorHost(box: box)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        let editor = try XCTUnwrap(descendants(of: try XCTUnwrap(window.contentView)).compactMap { $0 as? LiteralTextView }.first)
        window.makeFirstResponder(editor)
        // One group per step, as the app's event loop makes for each key and click.
        let undo = try XCTUnwrap(editor.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        editor.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        undo.endUndoGrouping()
        XCTAssertEqual(box.text, "typed")
        undo.beginUndoGrouping()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        box.text = "" // Clear
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        undo.endUndoGrouping()
        XCTAssertEqual(editor.string, "")
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, "typed")
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, "", "Typing before Clear is still undoable")
        editor.undoManager?.redo()
        XCTAssertEqual(editor.string, "typed")
        editor.undoManager?.redo()
        XCTAssertEqual(editor.string, "")
    }

    func testToolButtonsUndoTheWholeDraft() throws {
        let window = window(NSView())
        let undo = try XCTUnwrap(window.undoManager)
        undo.groupsByEvent = false
        func step(_ change: () -> Void) { undo.beginUndoGrouping(); change(); undo.endUndoGrouping() }
        let model = model(.regex, "abc")
        model.hostWindow = { window }
        model.regexPattern = "a"
        step { model.edit("Clear") { model.input = ""; model.regexPattern = "" } }
        XCTAssertEqual(undo.undoActionName, "Clear")
        undo.undo()
        XCTAssertEqual(model.input, "abc")
        XCTAssertEqual(model.regexPattern, "a")
        undo.redo()
        XCTAssertEqual(model.input, "")
        XCTAssertEqual(model.regexPattern, "")
        undo.undo()
        XCTAssertEqual(model.input, "abc")
        undo.removeAllActions()
        model.edit("Nothing") {}
        XCTAssertFalse(undo.canUndo, "A button that changed nothing adds no step")
    }

    func testPromptReturnSendsAndNeverTypesALine() {
        let editor = LiteralTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 60))
        editor.string = "question"
        var sent = 0
        editor.onSubmit = { sent += 1 }
        editor.insertNewline(nil)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(editor.string, "question")
        editor.onSubmit = nil
        editor.insertNewline(nil)
        XCTAssertTrue(editor.string.contains("\n"))
    }

    func testPromptMeasuresItsLinesInBothDirections() async throws {
        let editor = LiteralTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        editor.isVerticallyResizable = true
        editor.font = .systemFont(ofSize: 13)
        var heights: [CGFloat] = []
        editor.onHeightChange = { heights.append($0) }
        editor.insertText("one\ntwo\nthree", replacementRange: NSRange(location: 0, length: 0))
        try await pump()
        editor.selectAll(nil)
        editor.insertText("one", replacementRange: editor.selectedRange())
        try await pump()
        XCTAssertGreaterThan(try XCTUnwrap(heights.max()), 45)
        XCTAssertLessThan(try XCTUnwrap(heights.last), 30, "The box shrinks again when lines go away")
    }

    // MARK: Popups

    func testPopupClosesAndMinimizesFromTheKeyboard() throws {
        let panel = PopupPanel(contentRect: NSRect(x: 100, y: 100, width: 300, height: 200))
        windows.append(panel)
        panel.makeKeyAndOrderFront(nil)
        try XCTSkipUnless(panel.isKeyWindow, "Needs the keyboard")
        var closed = 0, minimized = 0
        panel.onClose = { closed += 1 }
        panel.onToggleMinimized = { minimized += 1 }
        XCTAssertTrue(panel.performKeyEquivalent(with: try key("w", code: 13, modifiers: .command, in: panel)))
        XCTAssertTrue(panel.performKeyEquivalent(with: try key("m", code: 46, modifiers: .command, in: panel)))
        XCTAssertEqual([closed, minimized], [1, 1])
        _ = panel.performKeyEquivalent(with: try key("w", code: 13, modifiers: [.command, .shift], in: panel))
        XCTAssertEqual(closed, 1)
    }

    func testClosedToolsReopenNewestFirstAndKeepOneScreenshot() {
        let closed = ClosedTools()
        var log: [String] = []
        for index in 0..<7 { closed.add("Tool \(index)") { log.append("Tool \(index)") } }
        XCTAssertEqual(closed.items.count, ClosedTools.limit)
        closed.add("Screenshot", replacesSame: true) { log.append("old") }
        closed.add("Screenshot", replacesSame: true) { log.append("new") }
        XCTAssertEqual(closed.items.filter { $0.title == "Screenshot" }.count, 1)
        XCTAssertTrue(closed.reopenLatest())
        XCTAssertTrue(closed.reopenLatest())
        XCTAssertEqual(log, ["new", "Tool 6"])
        while closed.reopenLatest() {}
        XCTAssertNil(closed.latest)
    }

    // MARK: Tool windows

    func testAClosedToolWindowComesBackWithItsTextAndName() async throws {
        while ClosedTools.shared.latest != nil { ClosedTools.shared.discardLatest() }
        let windows = UtilityWorkbenchWindows(onSearchTools: {})
        let untouched = windows.open(model(.json, "{}"), settings: settings())
        untouched.close()
        XCTAssertNil(ClosedTools.shared.latest, "Nothing was typed, so nothing is kept")
        let controller = windows.open(model(.json, "{}"), settings: settings())
        let title = controller.window?.title
        controller.model.input = #"{"kept":1}"#
        controller.close()
        XCTAssertEqual(ClosedTools.shared.latest?.title, LauncherCommand.json.title)
        XCTAssertTrue(windows.windows.isEmpty)
        ClosedTools.shared.reopenLatest()
        let reopened = try XCTUnwrap(windows.windows.first)
        XCTAssertEqual(reopened.model.input, #"{"kept":1}"#)
        XCTAssertEqual(reopened.window?.title, title)
        reopened.model.input = ""
        reopened.close()
        XCTAssertNil(ClosedTools.shared.latest)
    }

    func testAClosedHMACToolForgetsItsKey() throws {
        while ClosedTools.shared.latest != nil { ClosedTools.shared.discardLatest() }
        let command = try XCTUnwrap(LauncherCommand.allCases.first { $0.additionalTool == .hmac })
        let windows = UtilityWorkbenchWindows(onSearchTools: {})
        let controller = windows.open(model(command), settings: settings())
        controller.model.input = "message"
        controller.model.secondInput = "secret"
        controller.close()
        ClosedTools.shared.reopenLatest()
        let reopened = try XCTUnwrap(windows.windows.first)
        XCTAssertEqual(reopened.model.input, "message")
        XCTAssertEqual(reopened.model.secondInput, "")
        reopened.model.input = ""
        reopened.close()
    }

    func testFindSearchesTheResultUnlessALongInputHasTheKeyboard() async throws {
        let windows = UtilityWorkbenchWindows(onSearchTools: {})
        let model = model(.json, #"{"a":1}"#)
        let controller = windows.open(model, settings: settings())
        defer { model.input = ""; controller.close() }
        let window = try XCTUnwrap(controller.window)
        for _ in 0..<200 where model.result == nil || model.busy { try await pump(0.01) }
        try await pump()
        let views = descendants(of: try XCTUnwrap(window.contentView))
        let input = try XCTUnwrap(views.compactMap { $0 as? LiteralTextView }.first)
        window.makeFirstResponder(input)
        XCTAssertTrue(TextFind.target(in: window) is LauncherOutputTextView, "A one-line input is not what gets searched")
        model.input = String(repeating: "line\n", count: 400)
        try await pump(0.2)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(TextFind.target(in: window) === input)
        XCTAssertTrue(views.contains { $0 is SearchableScrollView })
    }

    // MARK: Home

    func testTypingAnywhereInHomeGoesToSearchAndArrowsReachTheResults() throws {
        let window = HomeWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        let field = NSTextField(frame: NSRect(x: 10, y: 100, width: 300, height: 24))
        field.stringValue = "js"
        window.contentView?.addSubview(field)
        let keyboard = HomeKeyboard()
        var moves: [HomeKeyboard.Move] = []
        keyboard.onMove = { moves.append($0); return true }
        window.keyboard = keyboard
        window.makeFirstResponder(nil)
        window.sendEvent(try key("o", code: 31, in: window))
        XCTAssertEqual(field.stringValue.isEmpty ? field.currentEditor()?.string : field.currentEditor()?.string, "jso", "The letter continues the query")
        window.sendEvent(try key("\u{F701}", code: 125, in: window))
        XCTAssertEqual(moves, [.down])
        window.makeFirstResponder(nil)
        window.sendEvent(try key(" ", code: 49, in: window))
        XCTAssertNil(field.currentEditor(), "Space belongs to a focused button")
    }

    func testSwappingTextsCanBeUndone() {
        let model = model(.compare, "one")
        model.secondInput = "two"
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        model.hostWindow = { window }
        model.swapTexts()
        XCTAssertEqual([model.input, model.secondInput], ["two", "one"])
        window.undoManager?.undo()
        XCTAssertEqual([model.input, model.secondInput], ["one", "two"])
    }

    func testSavedSnippetsAreFoundByNameAndCopiedOrFilledIn() throws {
        let base = ProcessInfo.processInfo.environment["BELLOBOX_TEST_TMP_DIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let url = base.appendingPathComponent("palette-snippets-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = SnippetStore(url: url)
        try store.save(DeveloperSnippet(name: "Support sign-off", template: "Kind regards,\nThe team"))
        try store.save(DeveloperSnippet(name: "Support greeting", template: "Hello {{name}}"))
        try store.save(DeveloperSnippet(name: "Quote", template: "> {{selection}}"))
        let suite = "KeyboardFlow-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pasteboard = NSPasteboard(name: .init("BelloBox-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        func palette(_ text: String) -> LauncherModel {
            let model = LauncherModel(selection: .init(text: text, anchorRect: nil, appName: nil, bundleID: nil, pid: nil),
                                      snippets: store, defaults: defaults)
            model.pasteboard = pasteboard
            return model
        }
        func names(_ model: LauncherModel) -> [String] {
            model.results.compactMap { if case .snippet(let snippet) = $0 { return snippet.name }; return nil }
        }
        let model = palette("")
        var opened: UtilityWorkbenchModel?
        var closed = false
        model.onOpenWorkbench = { opened = $0 }
        model.onClose = { closed = true }
        XCTAssertTrue(names(model).isEmpty)
        model.query = "s"
        XCTAssertTrue(names(model).isEmpty, "One letter is not a name")
        model.query = "sign off"
        XCTAssertEqual(names(model), ["Support sign-off"])
        model.openSelected()
        XCTAssertEqual(pasteboard.string(forType: .string), "Kind regards,\nThe team")
        XCTAssertTrue(closed); XCTAssertNil(opened)

        model.query = "support greeting"
        model.openSelected()
        XCTAssertEqual(opened?.input, "Hello {{name}}")
        XCTAssertEqual(opened?.snippetName, "Support greeting")
        XCTAssertEqual(opened?.startsInFields, true)
        XCTAssertEqual(pasteboard.string(forType: .string), "Kind regards,\nThe team", "Nothing unfinished is copied")

        let quoting = palette("A line")
        quoting.query = "quote"
        guard case .snippet(let quote)? = quoting.selectedResult else { return XCTFail("The whole name comes first") }
        XCTAssertTrue(quoting.isReady(quote))
        XCTAssertFalse(model.isReady(quote), "Without a selection there is nothing to quote")
        quoting.openSelected()
        XCTAssertEqual(pasteboard.string(forType: .string), "> A line")
    }
    func testResettingTheLearnedOrderCanBeUndone() throws {
        let suite = "KeyboardFlow-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        LauncherUsageStore(defaults: defaults).record(.json, kind: .text)
        let learned = try XCTUnwrap(defaults.data(forKey: LauncherUsageStore.defaultsKey))
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping(); settings.resetLearnedToolOrder(undo: undo); undo.endUndoGrouping()
        XCTAssertNil(defaults.data(forKey: LauncherUsageStore.defaultsKey))
        XCTAssertTrue(settings.learnedOrderWasReset)
        undo.undo()
        XCTAssertEqual(defaults.data(forKey: LauncherUsageStore.defaultsKey), learned)
        XCTAssertFalse(settings.learnedOrderWasReset)
        undo.redo()
        XCTAssertNil(defaults.data(forKey: LauncherUsageStore.defaultsKey))
        undo.undo()
        XCTAssertEqual(defaults.data(forKey: LauncherUsageStore.defaultsKey), learned)
    }
    func testToolWindowsLeaveNothingBehindAndCredentialsAreLetGo() throws {
        for command in [LauncherCommand.http, .jwt, .hmac] {
            XCTAssertEqual(ClosedTools.lifetime(for: command), ClosedTools.credentialLifetime)
        }
        XCTAssertNil(ClosedTools.lifetime(for: .json))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        XCTAssertTrue(window.isRestorable, "AppKit's default would write window state to disk")
        AppWindowChrome.size(window, content: .init(width: 400, height: 300), minimum: .init(width: 300, height: 200))
        XCTAssertFalse(window.isRestorable)

        let closed = ClosedTools()
        for number in 0..<20 { closed.add("Tool \(number)") {} }
        XCTAssertEqual(closed.items.map(\.title), (15..<20).map { "Tool \($0)" }, "Only the last few are kept")
    }
    /// Pinyin, Kana and dead keys: while a word is being composed, keys belong to it.
    func testKeysBelongToAWordBeingComposed() throws {
        func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                           context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        func compose(in editor: NSTextView) {
            editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        let home = HomeWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        home.isReleasedWhenClosed = false
        defer { home.close() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        home.contentView?.addSubview(field)
        let keyboard = HomeKeyboard()
        var moves = 0
        keyboard.onMove = { _ in moves += 1; return true }
        home.keyboard = keyboard
        home.makeFirstResponder(field)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        compose(in: editor)
        home.sendEvent(try key(125, "\u{F701}", in: home))
        XCTAssertEqual(moves, 0, "The arrows choose among the candidates")
        editor.unmarkText()
        home.sendEvent(try key(125, "\u{F701}", in: home))
        XCTAssertEqual(moves, 1)

        let prompt = LiteralTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        prompt.placeholder = "Ask Bello Box to…"
        XCTAssertEqual(prompt.visiblePlaceholder, "Ask Bello Box to…")
        compose(in: prompt)
        XCTAssertNil(prompt.visiblePlaceholder, "The hint never shows through a word being composed")
        prompt.unmarkText()
        prompt.string = ""
        XCTAssertNotNil(prompt.visiblePlaceholder)

        var text = "", submitted = 0, escaped = 0
        let host = NSHostingView(rootView: ToolField("Name", text: Binding(get: { text }, set: { text = $0 }),
                                                     onSubmit: { submitted += 1 }, onEscape: { escaped += 1 }).frame(width: 300))
        home.contentView = host
        host.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> LauncherSearchTextField? { (view as? LauncherSearchTextField) ?? view.subviews.lazy.compactMap(find).first }
        let tool = try XCTUnwrap(find(host))
        home.makeFirstResponder(tool)
        let toolEditor = try XCTUnwrap(tool.currentEditor() as? NSTextView)
        let coordinator = try XCTUnwrap(tool.delegate as? LauncherSearchField.Coordinator)
        compose(in: toolEditor)
        for command in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:))] {
            XCTAssertFalse(coordinator.control(tool, textView: toolEditor, doCommandBy: command))
        }
        coordinator.adoptBoundText(in: tool)
        XCTAssertTrue(toolEditor.hasMarkedText(), "An update from elsewhere leaves the composition alone")
        XCTAssertEqual([submitted, escaped], [0, 0])
        toolEditor.unmarkText()
        XCTAssertTrue(coordinator.control(tool, textView: toolEditor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(submitted, 1)
    }
    func testAScreenshotIsLetGoAfterAWhile() async throws {
        let closed = ClosedTools()
        closed.add("QR Code") {}
        closed.add("Screenshot", replacesSame: true, keepFor: 0.05) {}
        XCTAssertEqual(closed.latest?.title, "Screenshot")
        for _ in 0 ..< 100 where closed.items.count > 1 { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(closed.items.map(\.title), ["QR Code"])
    }

    func testReturnInAFormFieldIsLeftToTheDefaultButton() throws {
        func handles(_ submit: (() -> Void)?, escape: (() -> Void)? = nil,
                     command: Selector = #selector(NSResponder.insertNewline(_:))) throws -> Bool {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = NSHostingView(rootView: ToolField("Name", text: .constant("a"), onSubmit: submit, onEscape: escape).frame(width: 300))
            window.contentView?.layoutSubtreeIfNeeded()
            func find(_ view: NSView) -> LauncherSearchTextField? { (view as? LauncherSearchTextField) ?? view.subviews.lazy.compactMap(find).first }
            let field = try XCTUnwrap(find(window.contentView!))
            window.makeFirstResponder(field)
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            let coordinator = try XCTUnwrap(field.delegate as? LauncherSearchField.Coordinator)
            return coordinator.control(field, textView: editor, doCommandBy: command)
        }
        XCTAssertFalse(try handles(nil))
        var sent = 0
        XCTAssertTrue(try handles { sent += 1 })
        XCTAssertEqual(sent, 1)
        let escape = #selector(NSResponder.cancelOperation(_:))
        XCTAssertFalse(try handles(nil, command: escape), "Escape in a popup's field still closes the popup")
        var escaped = 0
        XCTAssertTrue(try handles(nil, escape: { escaped += 1 }, command: escape))
        XCTAssertEqual(escaped, 1)
    }

    // MARK: World Clock and Settings

    func testRemovingALocationCanBeUndone() {
        let defaults = UserDefaults(suiteName: "BelloBoxTests.Keyboard.clock.\(UUID().uuidString)")!
        let model = WorldClockViewModel(settings: settings(), preferences: WorldClockPreferencesStore(defaults: defaults))
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = { undo }
        func step(_ change: () -> Void) { undo.beginUndoGrouping(); change(); undo.endUndoGrouping() }
        let added = ["Asia/Tokyo", "Europe/Paris"].first { !model.zoneIDs.contains($0) }!
        step { model.addZone(added) }
        let zones = model.zoneIDs, reference = model.anchorZoneID
        step { model.removeZone(reference) }
        XCTAssertNotEqual(model.anchorZoneID, reference)
        undo.undo()
        XCTAssertEqual(model.zoneIDs, zones)
        XCTAssertEqual(model.anchorZoneID, reference)
        undo.undo()
        XCTAssertFalse(model.zoneIDs.contains(added))
        undo.redo()
        undo.redo()
        XCTAssertFalse(model.zoneIDs.contains(reference))
        XCTAssertNil(model.unsavedPlan, "Nothing to reopen while it follows live time")
        let planned = Date(timeIntervalSince1970: 1_800_000_000)
        model.focus(on: planned)
        XCTAssertEqual(model.unsavedPlan?.instant, planned)
        step { model.goToNow() }
        undo.undo()
        XCTAssertEqual(model.selectedInstant, planned)
        XCTAssertFalse(model.isFollowingNow)
    }

    func testFieldTypingAndAButtonsChangeAreSeparateSteps() throws {
        final class Box: ObservableObject { @Published var text = "old" }
        struct Host: View { @ObservedObject var box: Box; var body: some View { ToolField("Name", text: $box.text).frame(width: 300) } }
        let box = Box()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(box: box))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }
        func find(_ view: NSView) -> LauncherSearchTextField? { (view as? LauncherSearchTextField) ?? view.subviews.lazy.compactMap(find).first }
        let field = try XCTUnwrap(find(window.contentView!))
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(box.text, "typed")
        let undo = try XCTUnwrap(window.undoManager)
        NativeTextInputs.commitTyping(in: window)
        undo.registerSeparateStep {
            undo.registerUndo(withTarget: box) { $0.text = "typed" }
            box.text = ""
        }
        XCTAssertTrue(editor.undoManager is FieldUndoManager)
        editor.undoManager?.undo()
        XCTAssertEqual(box.text, "typed", "The button's change comes back first")
        editor.undoManager?.undo()
        XCTAssertEqual(box.text, "old", "Then the typing")
        XCTAssertEqual(editor.undoManager?.canUndo, false)
    }

    func testReplacedSettingsComeBackWithUndo() {
        let settings = settings()
        settings.openAIBaseURL = "http://localhost:1234/v1"
        let undo = UndoManager()
        settings.replace(\.openAIBaseURL, with: ProviderKind.openAI.defaultBaseURL, name: "Default Endpoint", undo: undo)
        XCTAssertEqual(settings.openAIBaseURL, ProviderKind.openAI.defaultBaseURL)
        undo.undo()
        XCTAssertEqual(settings.openAIBaseURL, "http://localhost:1234/v1")
        undo.redo()
        XCTAssertEqual(settings.openAIBaseURL, ProviderKind.openAI.defaultBaseURL)
    }

    func testCopyingAResultLeavesFontsBehind() {
        let view = LauncherOutputTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        view.string = "result"
        view.selectAll(nil)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("BelloBoxTests.copy.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        view.copySelection(to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "result")
        XCTAssertNil(pasteboard.data(forType: .rtf))
    }

    func testCopyFallsBackToWhatTheWindowIsAbout() {
        let panel = PopupPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100))
        let item = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        XCTAssertFalse(panel.validateMenuItem(item))
        var copies = 0
        panel.onCopy = { copies += 1 }
        XCTAssertTrue(panel.validateMenuItem(item))
        panel.copy(nil)
        XCTAssertEqual(copies, 1)
    }

    func testAReopenedConverterKeepsItsClip() async throws {
        let movie = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: movie) }
        try await SyntheticMediaFixture.writeMovie(to: movie, size: CGSize(width: 160, height: 120), duration: 2, framesPerSecond: 10)
        let model = VideoToGIFViewModel()
        var clip = GIFExportOptions.default
        clip.trimStart = 0.5
        clip.trimEnd = 1
        model.load(movie, clip: clip)
        for _ in 0 ..< 100 where model.sourceInfo == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotNil(model.sourceInfo)
        XCTAssertEqual(model.options.trimStart, 0.5)
        XCTAssertEqual(model.options.trimEnd, 1)
        model.close()
    }

    // MARK: Screenshot labels

    private func editor() -> ScreenshotPopupViewModel {
        ScreenshotPopupViewModel(document: ScreenshotDocument(baseImage: ScreenshotTestHelpers.image(width: 400, height: 240), scale: 1,
                                                              source: .importedClipboard), settings: settings())
    }

    func testADrawingCanBePickedMovedNudgedAndDeleted() throws {
        let document = ScreenshotDocument(baseImage: ScreenshotTestHelpers.image(width: 400, height: 300), scale: 1, source: .importedClipboard)
        let model = ScreenshotPopupViewModel(document: document, settings: settings())
        model.addVisibleAnnotation(.rectangle(CGRect(x: 40, y: 40, width: 100, height: 60)))
        model.addVisibleAnnotation(.arrow(start: CGPoint(x: 200, y: 50), end: CGPoint(x: 300, y: 50)))
        let drawn = model.document.annotations
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        func press(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
            model.handleEditKey(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: code)))
        }
        XCTAssertFalse(try press(51), "With nothing picked, Delete is not ours")
        XCTAssertFalse(model.selectAnnotation(atVisiblePoint: CGPoint(x: 90, y: 70), tolerance: 4), "An outline is not picked through its middle")
        XCTAssertTrue(model.selectAnnotation(atVisiblePoint: CGPoint(x: 41, y: 70), tolerance: 4))
        XCTAssertEqual(model.selectedAnnotationID, drawn[0].id)

        model.beginMovingSelectedAnnotation()
        for x in stride(from: CGFloat(5), through: 30, by: 5) { model.moveSelectedAnnotation(by: CGSize(width: x, height: 0)) }
        model.endMovingSelectedAnnotation()
        XCTAssertEqual(model.document.annotations[0].kind, .rectangle(CGRect(x: 70, y: 40, width: 100, height: 60)))
        model.undo()
        XCTAssertEqual(model.document.annotations, drawn, "One drag is one step")
        XCTAssertEqual(model.selectedAnnotationID, drawn[0].id)

        XCTAssertTrue(try press(124)); XCTAssertTrue(try press(124)); XCTAssertTrue(try press(125, .shift))
        XCTAssertEqual(model.document.annotations[0].kind, .rectangle(CGRect(x: 42, y: 50, width: 100, height: 60)))
        XCTAssertFalse(try press(124, .command), "⌘→ is something else")
        model.undo()
        XCTAssertEqual(model.document.annotations, drawn, "Presses in a row are one step")

        model.beginMovingSelectedAnnotation()
        model.moveSelectedAnnotation(by: CGSize(width: 5_000, height: 5_000))
        model.endMovingSelectedAnnotation()
        let edge = try XCTUnwrap(model.visibleSelectedAnnotationFrame)
        XCTAssertEqual(edge.midX, 400, accuracy: 0.5, "Its middle stays in the picture, so it can always be picked again")
        XCTAssertEqual(edge.midY, 300, accuracy: 0.5)
        model.undo()

        XCTAssertTrue(try press(51))
        XCTAssertEqual(model.document.annotations.map(\.id), [drawn[1].id])
        XCTAssertNil(model.selectedAnnotationID)
        model.undo()
        XCTAssertEqual(model.document.annotations, drawn)

        var closed = false
        model.onClose = { closed = true }
        model.selectAnnotation(id: drawn[1].id)
        model.handleEscape()
        XCTAssertNil(model.selectedAnnotationID, "Escape lets go of the drawing first")
        XCTAssertFalse(closed || model.showDiscardCloseConfirmation)
        model.selectAnnotation(id: drawn[1].id)
        model.activeTool = .pen
        XCTAssertNil(model.selectedAnnotationID)
        model.selectAnnotation(id: drawn[1].id)
        XCTAssertNil(model.selectedAnnotationID, "Only Select picks")
    }

    func testEditingAnExistingLabelIsOneUndoStep() throws {
        let viewModel = editor()
        viewModel.beginTextAnnotation(atVisiblePoint: CGPoint(x: 20, y: 30))
        viewModel.updateEditingText("First")
        viewModel.endTextEditing()
        let id = try XCTUnwrap(viewModel.document.annotations.first?.id)
        viewModel.editTextAnnotation(id: id)
        viewModel.endTextEditing()
        viewModel.editTextAnnotation(id: id)
        XCTAssertEqual(viewModel.textForEditingAnnotation(), "First")
        viewModel.updateEditingText("Second")
        viewModel.handleEscape()
        guard case let .text(text, _, _) = viewModel.document.annotations[0].kind else { return XCTFail("No label") }
        XCTAssertEqual(text, "Second")
        viewModel.undo()
        guard case let .text(old, _, _) = viewModel.document.annotations[0].kind else { return XCTFail("No label") }
        XCTAssertEqual(old, "First")
        viewModel.undo()
        XCTAssertTrue(viewModel.document.annotations.isEmpty, "Opening a label without changing it added no step")
    }

    func testAClosedScreenshotKeepsItsEditsUntilTheyAreDiscarded() {
        let viewModel = editor()
        XCTAssertFalse(viewModel.hasUnsavedEdits)
        viewModel.addVisibleAnnotation(.rectangle(CGRect(x: 10, y: 10, width: 30, height: 20)))
        XCTAssertTrue(viewModel.hasUnsavedEdits)
        var closes = 0
        viewModel.onClose = { closes += 1 }
        viewModel.close()
        XCTAssertFalse(viewModel.wasDiscarded)
        viewModel.prepareToReopen()
        viewModel.undo()
        XCTAssertFalse(viewModel.hasUnsavedEdits)
        viewModel.redo()
        viewModel.requestClose()
        XCTAssertTrue(viewModel.showDiscardCloseConfirmation)
        viewModel.confirmDiscardAndClose()
        XCTAssertTrue(viewModel.wasDiscarded)
        XCTAssertEqual(closes, 2)
    }

    func testTabLeavesTheTextOfAQRCode() async throws {
        let model = QRCodePopupViewModel(text: "hello")
        let panel = PopupPanel(contentRect: NSRect(x: 100, y: 100, width: 560, height: 660))
        defer { panel.close() }
        panel.contentView = NSHostingView(rootView: QRCodePopupView(viewModel: model))
        panel.makeKeyAndOrderFront(nil)
        for _ in 0..<100 where !(panel.firstResponder is LiteralTextView) { try await Task.sleep(nanoseconds: 20_000_000) }
        let editor = try XCTUnwrap(panel.firstResponder as? LiteralTextView)
        editor.selectAll(nil)
        editor.insertTab(nil)
        XCTAssertEqual(model.text, "hello", "A tab never replaces what the code says")
    }

    func testCommandReturnReplacesTheSelectionExceptWhereItSends() async throws {
        let windows = UtilityWorkbenchWindows(onSearchTools: {})
        for (command, input, replaces) in [(LauncherCommand.json, "{\"b\":1}", true), (.http, "curl http://127.0.0.1:9/", false)] {
            let selection = TextSelection(text: input, anchorRect: nil, appName: nil, bundleID: nil, pid: ProcessInfo.processInfo.processIdentifier)
            let model = UtilityWorkbenchModel(command: command, selection: selection, snippets: SnippetStore())
            var replaced: [String] = []
            let controller = windows.open(model, settings: settings())
            model.onReplace = { replaced.append($0) }
            let window = try XCTUnwrap(controller.window)
            window.makeKeyAndOrderFront(nil)
            for _ in 0..<100 where model.busy || !window.isKeyWindow || !(window.firstResponder is LiteralTextView) { try await Task.sleep(nanoseconds: 20_000_000) }
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            XCTAssertTrue(window.performKeyEquivalent(with: event))
            XCTAssertEqual(replaced.count, replaces ? 1 : 0, "\(command)")
            model.cancel()
            controller.close()
            while ClosedTools.shared.latest != nil { ClosedTools.shared.discardLatest() }
        }
    }

    func testCommandReturnReplacesWithTheResultOnScreen() async throws {
        let source = TextSelection(text: "{\"a\":1}\n", anchorRect: nil, appName: nil, bundleID: nil, pid: 1)
        let model = TextToolsPopupViewModel(selection: source, settings: settings(), accessibility: AccessibilityService())
        var pasted: [String] = []
        model.pasteBack = { text, _ in pasted.append(text) }
        let panel = PopupPanel(contentRect: NSRect(x: 100, y: 100, width: 720, height: 660))
        defer { panel.close() }
        panel.contentView = NSHostingView(rootView: TextToolsPopupView(viewModel: model))
        panel.makeKeyAndOrderFront(nil)
        for _ in 0..<100 where !(panel.firstResponder is LiteralTextView && panel.isKeyWindow) { try await Task.sleep(nanoseconds: 20_000_000) }
        model.category = .pretty
        try await Task.sleep(nanoseconds: 200_000_000)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: panel.windowNumber,
                                                   context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(panel.performKeyEquivalent(with: event))
        for _ in 0..<50 where pasted.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(pasted, ["{\n  \"a\": 1\n}\n"], "Not what the tool before it showed")
    }

    // MARK: Ask AI

    func testASentInstructionIsSelectedSoTypingStartsTheNext() async throws {
        let settings = settings()
        settings.openAIBaseURL = "http://127.0.0.1:9/v1" // nothing answers there
        let viewModel = ActionPopupViewModel(selection: selection("text"), settings: settings, client: AIClient(), accessibility: AccessibilityService())
        let panel = PopupPanel(contentRect: NSRect(x: 100, y: 100, width: 720, height: 600))
        defer { viewModel.cancel(); panel.close() }
        panel.contentView = NSHostingView(rootView: ActionPopupView(viewModel: viewModel, settings: settings))
        panel.makeKeyAndOrderFront(nil)
        for _ in 0..<100 where !(panel.firstResponder is LiteralTextView && panel.isKeyWindow) { try await Task.sleep(nanoseconds: 20_000_000) }
        let editor = try XCTUnwrap(panel.firstResponder as? LiteralTextView)
        editor.insertNewline(nil)
        XCTAssertFalse(viewModel.didRun, "Nothing to send")
        editor.insertText("make it formal", replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
        XCTAssertTrue(viewModel.didRun)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 14))
        editor.insertText("shorter", replacementRange: editor.selectedRange())
        XCTAssertEqual(viewModel.instruction, "shorter")
    }

    func testEscapeStopsAnAnswerBeforeItClosesAndEarlierAnswersStay() {
        let viewModel = ActionPopupViewModel(selection: selection("text"), settings: settings(), client: AIClient(), accessibility: AccessibilityService())
        var closes = 0
        viewModel.onClose = { closes += 1 }
        XCTAssertFalse(viewModel.hasWork)
        viewModel.debugStart(instruction: "one", partial: "First answer")
        viewModel.handleEscape()
        XCTAssertEqual(closes, 0, "The first Escape only stops")
        XCTAssertTrue(viewModel.wasStopped)
        XCTAssertEqual(viewModel.resultText, "First answer")
        XCTAssertTrue(viewModel.hasWork)
        viewModel.debugStart(instruction: "two", partial: "Second answer")
        viewModel.cancel()
        XCTAssertEqual(viewModel.answers.map { $0.text }, ["First answer", "Second answer"])
        viewModel.showAnswer(0)
        XCTAssertEqual(viewModel.resultText, "First answer")
        viewModel.showAnswer(5)
        XCTAssertEqual(viewModel.answerIndex, 0)
        viewModel.handleEscape()
        XCTAssertEqual(closes, 1)
    }

    // MARK: Result text

    func testArrivingTextIsAppendedWithoutMovingTheReader() async throws {
        final class Box: ObservableObject { @Published var text = "" }
        struct Host: View {
            @ObservedObject var box: Box
            var body: some View { LauncherOutputText(text: box.text, label: "Result", monospaced: false, fontSize: 13, growsInPlace: true) }
        }
        let box = Box()
        box.text = (0..<200).map { "line \($0)" }.joined(separator: "\n")
        let window = window(NSHostingView(rootView: Host(box: box)))
        try await pump()
        let view = try XCTUnwrap(descendants(of: try XCTUnwrap(window.contentView)).compactMap { $0 as? LauncherOutputTextView }.first)
        view.setSelectedRange(NSRange(location: 3, length: 6))
        view.scroll(NSPoint(x: 0, y: 200))
        let place = view.enclosingScrollView?.contentView.bounds.origin.y
        box.text += "\nmore 👩🏽‍💻"
        try await pump()
        XCTAssertEqual(view.string, box.text)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 3, length: 6))
        XCTAssertEqual(view.enclosingScrollView?.contentView.bounds.origin.y, place)
        box.text = "other"
        try await pump()
        XCTAssertEqual(view.string, "other")
    }
}
