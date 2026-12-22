import AppKit
import XCTest
@testable import BelloBox

@MainActor
final class LauncherInteractionTests: XCTestCase {
    private func withModel(_ text: String, _ test: (LauncherModel) throws -> Void) rethrows {
        let suite = "LauncherInteraction.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let selection = TextSelection(text: text, anchorRect: nil, appName: "Editor", bundleID: "example.editor", pid: 123)
        let model = LauncherModel(selection: selection, snippets: SnippetStore(), defaults: defaults)
        defer { model.cancelAll() }
        try test(model)
    }

    func testQuickAnswersWorkOutSumsUnitsColorsAndTimes() {
        let utc = TimeZone(identifier: "UTC")!
        func answer(_ query: String) -> String? { LauncherQuickAnswer.make(query, zone: utc)?.text }
        for (query, expected) in [
            ("12*8.5", "102"), ("0.1 + 0.2", "0.3"), ("(125 + 75) × 1.08 =", "216"), ("1,200 * 3", "3600"), ("2**10", "1024"),
            ("max(3, 9) - 1", "8"), ("20% of 80", "16"), ("15% off 200", "170"), ("200 + 10%", "220"), ("99.99 - 50%", "49.995"),
            ("5 km to mi", "3.10685596119 mi"), ("5km in miles", "3.10685596119 mi"), ("72f to c", "22.2222222222 °C"),
            ("5 in in cm", "12.7 cm"), ("1,500 m -> km", "1.5 km"), ("2 GiB to MiB", "2048 MiB"),
            ("#ff6600", "rgb(255 102 0)"), ("rgb(255 102 0)", "#FF6600"), ("1700000000", "2023-11-14 22:13:20 +00:00"),
            ("1700000000000", "2023-11-14 22:13:20 +00:00")
        ] { XCTAssertEqual(answer(query), expected, query) }
        for query in ["", "42", "1.2.3", "json", "base64", "2026-12-23", "12/23/2026", "2026-12", "c++", "vs code (beta)", "10/0", "1,2 + 3",
                      "5 km to kg", "5 km to km", "0123456789", "#zzz", "sqrt", "-5", "-300 c to f"] {
            XCTAssertNil(answer(query), query)
        }
    }

    func testQuickAnswersCountDays() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        // Late on 23 December 2026 in New York, already the 24th in UTC.
        let now = Date(timeIntervalSince1970: 1_798_086_600)
        func answer(_ query: String) -> LauncherQuickAnswer? { LauncherQuickAnswer.make(query, zone: zone, now: now) }
        for (query, expected, detail) in [
            ("today + 30 days", "2027-01-22", "Friday, 30 days after today"),
            ("Tomorrow - 1 week", "2026-12-17", "Thursday, 1 week before 2026-12-24 · 7 days"),
            ("2027-01-31 + 1 month", "2027-02-28", "Sunday, 1 month after 2027-01-31 · 28 days"),
            ("in 2 weeks", "2027-01-06", "Wednesday, 2 weeks after today · 14 days"),
            ("90 days from now", "2027-03-23", "Tuesday, 90 days after today"),
            ("3 years ago", "2023-12-23", "Saturday, 3 years before today · 1096 days"),
            ("days until 2027-01-15", "23 days", "Friday, 15 January 2027 · 3 weeks and 2 days"),
            ("how many days until dec 25", "2 days", "Friday, 25 December 2026"),
            ("days until 1 March", "68 days", "Monday, 1 March 2027 · 9 weeks and 5 days"),
            ("days until feb 29", "433 days", "Tuesday, 29 February 2028 · 61 weeks and 6 days"),
            ("days since sept 1", "113 days", "Tuesday, 1 September 2026 · 16 weeks and 1 day"),
            ("days until 2026-12-22", "1 day ago", "Tuesday, 22 December 2026"),
            ("2026-12-23 to 2027-01-15", "23 days", "2026-12-23 to 2027-01-15 · 3 weeks and 2 days"),
            // Clocks change on 14 March 2027; a day stays a day.
            ("2027-03-13 to 2027-03-15", "2 days", "2027-03-13 to 2027-03-15")
        ] {
            XCTAssertEqual(answer(query)?.text, expected, query)
            XCTAssertEqual(answer(query)?.detail, detail, query)
        }
        for query in ["today", "2026-12-23", "dec 25", "5 days", "2026-02-30 + 1 day", "days until 2026-13-01", "days until launch", "days until feb 30",
                      "notes to self", "2027-01-15 + 99999 years", "in 5", "today + 0.5 days", "week"] {
            XCTAssertNil(answer(query), query)
        }
        XCTAssertEqual(answer("7 days to h")?.text, "168 h")
        // Cairo skips midnight itself on 24 April 2026, so that day has 23 hours.
        let cairo = try XCTUnwrap(TimeZone(identifier: "Africa/Cairo"))
        XCTAssertEqual(LauncherQuickAnswer.make("2026-04-24 to 2026-04-25", zone: cairo, now: now)?.text, "1 day")
        XCTAssertEqual(LauncherQuickAnswer.make("2026-04-23 + 1 day", zone: cairo, now: now)?.text, "2026-04-24")
    }

    func testQuickAnswersTellTheTimeInOtherPlaces() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Singapore"))
        // 09:30 on 23 December 2026 in Singapore.
        let now = Date(timeIntervalSince1970: 1_797_989_400)
        func answer(_ query: String) -> LauncherQuickAnswer? { LauncherQuickAnswer.make(query, zone: zone, now: now) }
        for (query, expected, detail) in [
            ("time in tokyo", "10:30", "Tokyo · Wednesday, 23 December · 1 hour ahead"),
            ("San Francisco time", "17:30", "San Francisco · Tuesday, 22 December · 16 hours behind"),
            ("what time is it in Mumbai", "07:00", "Mumbai · Wednesday, 23 December · 2 hours 30 minutes behind"),
            ("time in kuala lumpur", "09:30", "Kuala Lumpur · Wednesday, 23 December · same time as here"),
            ("15:00 london", "23:00", "Here, when it is 15:00 in London"),
            ("6pm new york", "07:00 next day", "Here, when it is 18:00 in New York"),
            ("9am in tokyo", "10:00", "Tokyo, when it is 09:00 here"),
            ("8:15 to PST", "16:15 previous day", "PST, when it is 08:15 here"),
            ("time in washington dc", "20:30", "Washington DC · Tuesday, 22 December · 13 hours behind"),
            ("12am utc", "08:00", "Here, when it is 00:00 in UTC"),
            ("15:00 london to new york", "10:00", "New York, when it is 15:00 in London"),
            ("12:30pm sao paulo in berlin", "16:30", "Berlin, when it is 12:30 in Sao Paulo")
        ] {
            XCTAssertEqual(answer(query)?.text, expected, query)
            XCTAssertEqual(answer(query)?.detail, detail, query)
        }
        for query in ["time", "screen time", "time in", "time in narnia", "15 london", "25:00 london", "13pm london", "9:75 tokyo", "cst time",
                      "lon time", "tokyo", "12:30", "3d printer"] {
            XCTAssertNil(answer(query), query)
        }
        XCTAssertEqual(WorldClockZoneCatalog.search("boston", excluding: []).map(\.id), ["America/New_York"])
        XCTAssertEqual(WorldClockZoneCatalog.search("bay area", excluding: []).map(\.id), ["America/Los_Angeles"])
    }

    @MainActor
    func testReturnCopiesAQuickAnswerAndClosesThePalette() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BelloBoxTests.answer.\(UUID().uuidString)"))
        let model = LauncherModel(selection: TextSelection(text: "", anchorRect: nil, appName: nil, bundleID: nil, pid: nil),
                                  snippets: SnippetStore(), defaults: defaults)
        let pasteboard = NSPasteboard(name: .init("BelloBoxTests.answer.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        model.pasteboard = pasteboard
        var closed = 0
        model.onClose = { closed += 1 }
        model.query = "12*8.5"
        XCTAssertEqual(model.selectedID, "answer")
        XCTAssertNil(model.expandedCommand)
        model.openSelected()
        XCTAssertEqual(pasteboard.string(forType: .string), "102")
        XCTAssertEqual(closed, 1)
        model.query = "json"
        XCTAssertFalse(model.results.contains { $0.id == "answer" })
        XCTAssertEqual(model.selectedCommand, .json)
    }

    func testAppSearchMatchesNamesPrefixesInitialsAndRunningAppsWithoutDuplicates() throws {
        let calculator = try XCTUnwrap(AppShortcut(url: URL(fileURLWithPath: "/System/Applications/Calculator.app")))
        let activity = try XCTUnwrap(AppShortcut(url: URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")))
        let index = LauncherAppIndex(installed: [calculator, activity], running: [activity], saved: [calculator])
        XCTAssertTrue(index.matches("   ", hasSelection: false).isEmpty)
        XCTAssertTrue(index.matches("!!!", hasSelection: false).isEmpty)
        for query in ["ACT MON", "AcTiViTyMoN", "  am  ", "monitor", "activity monitor.app"] {
            XCTAssertEqual(index.matches(query, hasSelection: false).map(\.result), [.application(activity)], query)
        }
        XCTAssertEqual(index.matches("calc", hasSelection: false).map(\.result), [.application(calculator)])
        XCTAssertEqual(index.runningIDs, [activity.id])
    }

    func testMixedResultsNavigateAndOpeningAnAppDoesNotTeachOrSendText() throws {
        let calculator = try XCTUnwrap(AppShortcut(url: URL(fileURLWithPath: "/System/Applications/Calculator.app")))
        let index = LauncherAppIndex(installed: [calculator])
        withModel("") { model in
            let original = model.results
            let recents = model.recents
            model.setApps(index)
            XCTAssertEqual(model.results, original)
            model.query = "calculator"
            XCTAssertEqual(model.selectedResult, .application(calculator))
            XCTAssertNil(model.expandedSession)
            XCTAssertEqual(Set(model.results.map(\.id)).count, model.results.count)
            let appHeight = model.paletteSize.height
            model.move(1)
            XCTAssertEqual(model.selectedCommand, .calculator)
            XCTAssertNotNil(model.expandedSession)
            XCTAssertGreaterThan(model.paletteSize.height, appHeight)
            model.setApps(index)
            XCTAssertEqual(model.selectedCommand, .calculator, "Refreshing must preserve arrow navigation")
            model.move(-1)
            var opened: [AppShortcut] = []
            model.onOpenApp = { opened.append($0) }
            model.onCommand = { _, _, _ in XCTFail("App activation must not run a tool") }
            model.onOpenWorkbench = { _ in XCTFail("App activation must not open the calculator workbench") }
            model.openSelected()
            XCTAssertEqual(opened, [calculator])
            XCTAssertEqual(model.recents, recents)
            model.query = "no-such-app-123"
            model.openSelected()
            XCTAssertEqual(opened.count, 1)
            model.query = ""
            XCTAssertEqual(model.results, original)
        }
        withModel("12 + 9") { model in
            model.setApps(index)
            XCTAssertEqual(model.bestMatch, .calculator)
            model.query = "calculator"
            XCTAssertEqual(model.selectedCommand, .calculator)
            model.move(1)
            XCTAssertEqual(model.selectedResult, .application(calculator))
            model.move(-1)
            XCTAssertEqual(model.selectedCommand, .calculator)
        }
    }

    func testLateDiscoveryFollowsCurrentSearchAndKeepsAnActiveEditor() throws {
        let calculator = try XCTUnwrap(AppShortcut(url: URL(fileURLWithPath: "/System/Applications/Calculator.app")))
        withModel("") { model in
            model.query = "calculator"
            model.setApps(LauncherAppIndex(installed: [calculator]), keepFocus: true)
            XCTAssertEqual(model.selectedCommand, .calculator)
            model.query = "calculator.app"
            model.setApps(LauncherAppIndex())
            XCTAssertTrue(model.results.isEmpty)
            model.setApps(LauncherAppIndex(installed: [calculator]))
            XCTAssertEqual(model.selectedResult, .application(calculator))
            model.query = "json"
            XCTAssertEqual(model.selectedCommand, .json)
        }
    }

    func testSearchFieldReturnClosesPaletteBeforeLaunchingApp() async throws {
        try await settleHostStartup()
        let controller = LauncherWindowController()
        defer { controller.close() }
        _ = await controller.appCatalog.refreshIfNeeded()?.value
        let panel = try await showKeyPalette(controller, text: "selected text")
        let model = try XCTUnwrap(controller.model)
        let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
        var opened: [String] = []
        controller.openApp = { [weak controller] app in
            XCTAssertFalse(controller?.isVisible ?? true)
            opened.append(app.id)
        }
        editor.insertText("calculator.app", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(model.selectedID, "app:com.apple.calculator")
        XCTAssertTrue(controller.isSearchFieldFocused)
        XCTAssertTrue(opened.isEmpty)
        XCTAssertTrue(controller.handleKeyEvent(try keyEvent(36, "\r", in: panel)))
        XCTAssertEqual(opened, ["com.apple.calculator"])
        XCTAssertFalse(controller.isVisible)
    }

    func testLargeSelectionKeepsTheEntireDocumentButBoundsItsPreview() {
        let text = "{\"body\":\"" + String(repeating: "long text ", count: 30_000) + "\",\"tail\":true}"
        withModel(text) { model in
            var opened: [UtilityWorkbenchModel] = []
            model.onOpenWorkbench = { opened.append($0) }
            defer { opened.forEach { $0.cancel() } }
            XCTAssertFalse(model.context.exceedsLimit)
            XCTAssertLessThanOrEqual(model.context.preview.unicodeScalars.count, 160)
            XCTAssertEqual(model.context.characterCount, text.count)
            XCTAssertEqual(model.suggestions.first, .json)
            for query in ["regex", "clock", "json", "url"] { model.query = query }
            model.open(.json)
            XCTAssertEqual(opened.last?.input, text)
            XCTAssertEqual(opened.last?.selection.pid, 123)
        }
    }
    func testOversizedSelectionNeverBecomesAPartialDocumentOrReplacement() {
        withModel(String(repeating: "x", count: UtilityLimits.inputBytes + 1)) { model in
            var opened: [UtilityWorkbenchModel] = []
            model.onOpenWorkbench = { opened.append($0) }
            defer { opened.forEach { $0.cancel() } }
            XCTAssertTrue(model.context.exceedsLimit)
            XCTAssertTrue(model.context.hasText)
            XCTAssertTrue(model.selection.text.isEmpty)
            XCTAssertNil(model.selection.pid)
            model.open(.json)
            XCTAssertTrue(opened.last!.input.isEmpty)
            XCTAssertEqual(opened.last?.inputNotice, LauncherSelectionContext.limitNotice)
            XCTAssertFalse(opened.last!.canReplace)
            model.open(.generate)
            XCTAssertEqual(opened.last?.command, .generate)
        }
    }
    func testLimitUsesUTF8BytesAndPreviewBoundsCombiningCharacters() {
        let text = "e" + String(repeating: "\u{301}", count: UtilityLimits.inputBytes / 2)
        let context = LauncherSelectionContext(text: text)
        XCTAssertTrue(context.exceedsLimit)
        XCTAssertLessThanOrEqual(context.preview.unicodeScalars.count, 160)
        let exact = LauncherSelectionContext(text: String(repeating: "a", count: UtilityLimits.inputBytes))
        XCTAssertFalse(exact.exceedsLimit)
    }
    func testClipboardReplacesOversizedContextAndClearingRemovesItsTarget() {
        withModel(String(repeating: "x", count: UtilityLimits.inputBytes + 1)) { model in
            model.useClipboard("{\"clipboard\":true}")
            XCTAssertFalse(model.context.exceedsLimit)
            XCTAssertEqual(model.suggestions.first, .json)
            XCTAssertNil(model.selection.pid)
            model.clearSelection()
            XCTAssertFalse(model.context.hasText)
            XCTAssertTrue(model.selection.text.isEmpty)
            XCTAssertNil(model.selection.pid)
        }
    }
    func testPaletteAdaptsToResultsAndArrowNavigationWraps() {
        withModel("{}") { model in
            var opened: [UtilityWorkbenchModel] = []
            model.onOpenWorkbench = { opened.append($0) }
            defer { opened.forEach { $0.cancel() } }
            let fullHeight = model.paletteSize.height
            model.query = "  regex  "
            XCTAssertEqual(model.commands, [.regex])
            XCTAssertLessThan(model.paletteSize.height, fullHeight)
            model.move(1)
            XCTAssertEqual(model.selectedID, "regex")
            model.query = "no-such-tool"
            XCTAssertTrue(model.commands.isEmpty)
            XCTAssertGreaterThan(model.paletteSize.height, 200)
            model.move(1)
            model.openSelected()
            XCTAssertNil(opened.last)
        }
    }
    func testNativeSearchDelegateNavigatesAndOpensWithoutMouseFocus() {
        withModel("{}") { model in
            var opened: [UtilityWorkbenchModel] = []
            model.onOpenWorkbench = { opened.append($0) }
            defer { opened.forEach { $0.cancel() } }
            var query = ""
            let search = LauncherSearchField(text: .init(get: { query }, set: { query = $0 }),
                onMove: model.move, onSubmit: model.openSelected, onEscape: model.onClose, onReady: { _ in })
            let coordinator = search.makeCoordinator()
            let field = LauncherSearchTextField()
            let editor = NSTextView()
            XCTAssertTrue(field.needsPanelToBecomeKey)
            XCTAssertTrue(coordinator.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
            XCTAssertEqual(model.selectedID, "compare")
            XCTAssertTrue(coordinator.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
            XCTAssertEqual(opened.last?.command, .compare)
            XCTAssertFalse(coordinator.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveLeft(_:))))
        }
    }
    func testPanelAcceptsKeyboardFocusAndRecognizesItsChildDialogs() {
        let panel = LauncherPanel()
        defer { panel.close() }
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.becomesKeyOnlyIfNeeded)
        let child = NSWindow()
        child.isReleasedWhenClosed = false
        panel.addChildWindow(child, ordered: .above)
        XCTAssertTrue(LauncherWindowController.belongsToPanel(child, panel: panel))
        XCTAssertTrue(LauncherWindowController.belongsToPanel(panel, panel: panel))
        XCTAssertFalse(LauncherWindowController.belongsToPanel(nil, panel: panel))
        panel.removeChildWindow(child)
        child.close()
    }
    /// The test host is the real app, which opens Home or onboarding about
    /// 0.3 s after launch and takes key focus. Palettes opened before that
    /// would be dismissed as "focus lost" mid-test, and a palette that never
    /// became key cannot exercise first-responder handling at all.
    private func settleHostStartup() async throws {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, !NSApp.windows.contains(where: { $0.isVisible && !($0 is LauncherPanel) }) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        // Activation lands asynchronously and hands key focus to the Home
        // window; a palette shown before that settles would be dismissed.
        NSApp.activate(ignoringOtherApps: true)
        let activation = Date().addingTimeInterval(2)
        while Date() < activation, !(NSApp.isActive && NSApp.keyWindow != nil) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
    }

    private func showKeyPalette(_ controller: LauncherWindowController, text: String) async throws -> LauncherPanel {
        controller.show(selection: TextSelection(text: text, anchorRect: nil, appName: text.isEmpty ? nil : "Editor", bundleID: nil, pid: nil))
        let panel = try XCTUnwrap(controller.panel)
        for _ in 0..<100 where !panel.isKeyWindow { try await Task.sleep(nanoseconds: 20_000_000) }
        if !panel.isKeyWindow { throw XCTSkip("The test host could not take key focus; first-responder behavior cannot be verified here") }
        return panel
    }

    private func keyEvent(_ keyCode: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode))
    }

    func testCopilotFieldKeepsEnterAndArrowsWhileEscapeReturnsToSearch() async throws {
        try await settleHostStartup()
        let controller = LauncherWindowController()
        defer { controller.close() }
        let panel = try await showKeyPalette(controller, text: "")
        for _ in 0..<100 where !controller.isSearchFieldFocused { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(controller.isSearchFieldFocused, "The palette focuses search when it opens")
        XCTAssertFalse(controller.isSecondaryTextInputFocused(in: panel))
        XCTAssertTrue(controller.handleKeyEvent(try keyEvent(125, "", in: panel)), "Arrows navigate while search is focused")

        let question = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 22))
        panel.contentView?.addSubview(question)
        XCTAssertTrue(panel.makeFirstResponder(question))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(controller.isSecondaryTextInputFocused(in: panel), "Nothing steals focus from a field the user is typing in")
        controller.model?.onPreviewResize()
        controller.model?.onPresentationChange()
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertTrue(controller.isSecondaryTextInputFocused(in: panel), "Resizing for the transcript must not refocus search")
        XCTAssertTrue(controller.isVisible)
        XCTAssertFalse(controller.handleKeyEvent(try keyEvent(36, "\r", in: panel)), "Enter sends the question instead of opening a tool")
        XCTAssertFalse(controller.handleKeyEvent(try keyEvent(125, "", in: panel)))
        XCTAssertFalse(controller.handleKeyEvent(try keyEvent(124, "", in: panel)))
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.handleKeyEvent(try keyEvent(53, "\u{1B}", in: panel)), "Escape leaves the copilot field")
        for _ in 0..<100 where !controller.isSearchFieldFocused { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(controller.isVisible, "The first Escape only returns to search")
        XCTAssertTrue(controller.isSearchFieldFocused)
        XCTAssertTrue(controller.handleKeyEvent(try keyEvent(53, "\u{1B}", in: panel)))
        XCTAssertFalse(controller.isVisible, "The second Escape closes the palette")
    }

    func testOpeningAnEditorClosesOnlySearchAndNewSearchGetsFocus() async throws {
        try await settleHostStartup()
        let controller = LauncherWindowController()
        defer {
            controller.close()
            controller.workspaces.windows.forEach { $0.close() }
        }
        _ = try await showKeyPalette(controller, text: "")
        controller.model?.open(.json)
        let workspace = try XCTUnwrap(controller.workspaces.windows.first)
        let window = try XCTUnwrap(workspace.window)
        for _ in 0..<100 where !(window.firstResponder is LiteralTextView) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(window.firstResponder is LiteralTextView)
        XCTAssertFalse(controller.isVisible, "Opening a developer tool transfers it out of search")
        workspace.onSearchTools()
        for _ in 0..<100 where !controller.isSearchFieldFocused {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(controller.isSearchFieldFocused)
        XCTAssertTrue(window.isVisible, "Searching keeps the original tool window open")
        XCTAssertEqual(controller.workspaces.windows.count, 1)
    }

    func testArrowKeysNudgeTheClockPreviewOnlyWhileSearchIsEmpty() async throws {
        try await settleHostStartup()
        let controller = LauncherWindowController()
        defer { controller.close() }
        let panel = try await showKeyPalette(controller, text: "2026-09-07T12:00:00Z")
        let model = try XCTUnwrap(controller.model)
        for _ in 0..<200 where model.clockPreview == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        let clock = try XCTUnwrap(model.clockPreview)
        let start = clock.selectedInstant
        let height = panel.frame.height
        XCTAssertTrue(controller.handleKeyEvent(try keyEvent(124, "", in: panel)))
        XCTAssertEqual(clock.selectedInstant, start.addingTimeInterval(15 * 60))
        XCTAssertTrue(controller.handleKeyEvent(try keyEvent(123, "", modifiers: .option, in: panel)))
        XCTAssertEqual(clock.selectedInstant, start.addingTimeInterval(-45 * 60))
        XCTAssertTrue(controller.handleKeyEvent(try keyEvent(124, "", modifiers: .shift, in: panel)))
        XCTAssertEqual(clock.selectedInstant, start.addingTimeInterval(24 * 3_600 - 45 * 60), "Shift moves a whole day")
        XCTAssertEqual(model.selectedCommand, .worldClock, "Time keys never move the command selection")
        XCTAssertEqual(panel.frame.height, height, "Scrubbing never resizes the palette")
        model.query = "j"
        XCTAssertFalse(controller.handleKeyEvent(try keyEvent(124, "", in: panel)), "With a query the arrows edit the search text")
    }

    func testPaletteHeightIsClampedToTheVisibleScreen() {
        let tall = NSRect(x: 0, y: 0, width: 1_920, height: 1_055)
        XCTAssertEqual(LauncherWindowController.fittedSize(NSSize(width: 680, height: 754), visibleFrame: tall),
                       NSSize(width: 680, height: 754))
        let small = NSRect(x: 0, y: 0, width: 1_280, height: 700)
        let fitted = LauncherWindowController.fittedSize(NSSize(width: 680, height: 754), visibleFrame: small)
        XCTAssertEqual(fitted.width, 680)
        XCTAssertEqual(fitted.height, 700 - LauncherWindowController.screenMargin * 2, "A 720/768-row display keeps the footer on screen")
        XCTAssertEqual(LauncherWindowController.fittedSize(NSSize(width: 680, height: 754), visibleFrame: NSRect(x: 0, y: 0, width: 800, height: 200)).height, 320,
                       "A tiny frame still leaves a usable palette")
    }

    func testDismissalTearsDownPanelAndCanReopen() async throws {
        let controller = LauncherWindowController()
        let selection = TextSelection(text: "", anchorRect: nil, appName: nil, bundleID: nil, pid: nil)
        controller.show(selection: selection)
        let original = try XCTUnwrap(controller.panel)
        controller.close(reason: "outsideClick")
        XCTAssertFalse(controller.isVisible)
        XCTAssertNil(controller.panel)
        controller.show(selection: selection)
        XCTAssertFalse(controller.panel === original)
        controller.close()
    }
    func testLosingKeyFocusDismissesButOwnedChildWindowsDoNot() async throws {
        let controller = LauncherWindowController()
        defer { controller.close() }
        controller.show(selection: TextSelection(text: "", anchorRect: nil, appName: nil, bundleID: nil, pid: nil))
        let panel = try XCTUnwrap(controller.panel)
        let child = PopupPanel(contentRect: NSRect(x: 100, y: 100, width: 150, height: 100))
        panel.addChildWindow(child, ordered: .above)
        child.makeKeyAndOrderFront(nil)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(controller.isVisible, "A tool's own dialog must not dismiss the palette")
        panel.removeChildWindow(child)
        child.close()
        panel.makeKeyAndOrderFront(nil)
        let other = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 200, height: 100),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        other.makeKeyAndOrderFront(nil)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(controller.isVisible, "Moving keyboard focus outside must dismiss the palette")
    }
}
