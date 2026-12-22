import AppKit
import Carbon
import XCTest
@testable import BelloBox

@MainActor
final class AppShortcutTests: XCTestCase {
    private func app(_ name: String = "Calculator") throws -> AppShortcut {
        try XCTUnwrap(AppShortcut(url: URL(fileURLWithPath: "/System/Applications/\(name).app")))
    }

    private func store() -> UserDefaults {
        let name = "BelloBoxTests.AppShortcuts.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testDiscoveryIncludesNestedApplicationsAndDeduplicatesOverlappingRoots() async throws {
        let system = URL(fileURLWithPath: "/System/Applications")
        let found = await AppShortcutCatalog.discover(in: [system, system.appendingPathComponent("Utilities")])
        let calculator = try app()
        let monitor = try app("Utilities/Activity Monitor")
        XCTAssertTrue(found.contains { $0.id == calculator.id })
        XCTAssertTrue(found.contains { $0.id == monitor.id })
        XCTAssertEqual(Set(found.map(\.id)).count, found.count)
        XCTAssertFalse(found.contains { $0.path.contains(".app/Contents/") })
    }

    func testCatalogMergesRunningAndSavedAppsAndFiltersWithoutSaving() throws {
        let defaults = store()
        let settings = AppSettings(defaults: defaults)
        let calc = try app()
        let calendar = try app("Calendar")
        let music = try app("Music")
        func results(_ query: String = "", _ filter: AppShortcutCatalog.Filter = .all) -> [AppShortcut] {
            AppShortcutCatalog.rows(installed: [calendar, calc], running: [calc, music],
                                    saved: settings.appShortcuts, query: query, filter: filter)
        }
        XCTAssertEqual(results().map(\.name), [calc, calendar, music].map(\.name).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        })
        XCTAssertEqual(results("   COM.APPLE.CALCULATOR  "), [calc])
        XCTAssertEqual(results("com.apple.calculator", .running), [calc])
        XCTAssertEqual(Set(results("", .running).map(\.id)), [calc.id, music.id])
        XCTAssertEqual(results("", .assigned), [])
        XCTAssertTrue(settings.appShortcuts.isEmpty)
        XCTAssertNil(defaults.data(forKey: "appShortcuts.v1"))

        let key = GlobalHotkey(keyCode: 46, modifiers: [.control, .option])
        settings.assignShortcut(key, to: calc)
        settings.assignShortcut(key, to: calendar)
        XCTAssertEqual(settings.appShortcuts.count, 1)
        XCTAssertEqual(results("", .assigned).first?.hotkey, key)
        XCTAssertEqual(AppSettings(defaults: defaults).appShortcuts, settings.appShortcuts)
        settings.appShortcuts[0].enabled = false
        XCTAssertEqual(results("", .assigned).first?.enabled, false)
        settings.assignShortcut(.init(keyCode: 0, modifiers: [.shift]), to: calc)
        XCTAssertEqual(settings.appShortcuts.first?.hotkey, key)
        settings.appShortcuts.removeAll()
        XCTAssertTrue(results("", .assigned).isEmpty)
        XCTAssertEqual(results().count, 3)
    }

    func testRejectsTypingAndBareModifierKeys() {
        XCTAssertFalse(AppShortcut.accepts(.init(keyCode: 0, modifiers: [.shift])))
        XCTAssertFalse(AppShortcut.accepts(.init(keyCode: 63, modifiers: [.command])))
        XCTAssertFalse(AppShortcut.accepts(.init(keyCode: 53, modifiers: [.option])))
        XCTAssertTrue(AppShortcut.accepts(.init(keyCode: 0, modifiers: [.command, .shift])))
    }

    func testSavedAssignmentsSurviveReorderDisableAndRemoval() throws {
        let defaults = store()
        let settings = AppSettings(defaults: defaults)
        let calculator = try app()
        settings.addApplication(calculator)
        XCTAssertNil(settings.appShortcuts.first?.hotkey)
        let key = GlobalHotkey(keyCode: 40, modifiers: [.command, .option])
        settings.appShortcuts[0].hotkey = key
        settings.appShortcuts[0].enabled = false
        settings.addApplication(try app("Calendar"))
        settings.addApplication(calculator)
        let restored = AppSettings(defaults: defaults)
        XCTAssertEqual(restored.appShortcuts.count, 2)
        XCTAssertEqual(restored.appShortcuts.first?.id, calculator.id)
        XCTAssertEqual(restored.appShortcuts.first?.hotkey, key)
        XCTAssertEqual(restored.appShortcuts.first?.enabled, false)
        restored.appShortcuts.removeAll()
        XCTAssertTrue(AppSettings(defaults: defaults).appShortcuts.isEmpty)
    }

    func testRejectsNonAppsAndValidatesRelocatedBundleIdentity() throws {
        XCTAssertNil(AppShortcut(url: URL(string: "https://example.org/foo.app")!))
        XCTAssertNil(AppShortcut(url: URL(fileURLWithPath: "/usr/bin/true")))
        XCTAssertTrue(AppShortcut.load(Data("invalid".utf8)).isEmpty)
        let calculator = try app()
        let url = URL(fileURLWithPath: calculator.path)
        XCTAssertEqual(calculator.resolve { _ in XCTFail("Should prefer selected path"); return nil }, url)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(calculator)) as? [String: Any])
        json["path"] = try app("Calendar").path
        let data = try JSONSerialization.data(withJSONObject: [json, json])
        let loaded = AppShortcut.load(data)
        XCTAssertEqual(loaded.count, 1)
        let moved = try XCTUnwrap(loaded.first)
        XCTAssertNil(moved.resolve { _ in URL(fileURLWithPath: moved.path) })
        XCTAssertEqual(moved.resolve { id in XCTAssertEqual(id, calculator.id); return url }, url)
    }

    func testConflictsRespectEnabledStateAndExcludeEditedApp() throws {
        let settings = AppSettings(defaults: store())
        var calculator = try app()
        calculator.hotkey = .defaultScreenshot
        settings.addApplication(calculator)
        settings.screenshotHotkeyEnabled = true
        XCTAssertEqual(settings.shortcutConflict(.defaultScreenshot, excluding: calculator.id), "Screenshot")
        XCTAssertTrue(settings.hotkeyConflictMessages.contains { $0.contains(calculator.name) })
        settings.screenshotHotkeyEnabled = false
        XCTAssertNil(settings.shortcutConflict(.defaultScreenshot, excluding: calculator.id))
        XCTAssertEqual(settings.shortcutConflict(.defaultScreenshot, excluding: "other"), calculator.name)
        settings.appShortcuts[0].enabled = false
        XCTAssertNil(settings.shortcutConflict(.defaultScreenshot, excluding: "other"))
    }

    func testUnavailableRegistrationCanBeRetried() throws {
        let monitor = SelectionMonitor(accessibility: AccessibilityService())
        monitor.hotkeyEnabled = false
        var target = try app()
        let key = GlobalHotkey(keyCode: 107, modifiers: [.control, .command, .shift, .option])
        target.hotkey = key
        var other: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key.keyCode), key.carbonModifiers,
                                         EventHotKeyID(signature: 0x54455354, id: 1),
                                         GetApplicationEventTarget(), 0, &other)
        let registration = try XCTUnwrap(other)
        XCTAssertEqual(status, noErr)
        var unavailable = Set<String>()
        monitor.onUnavailableApps = { unavailable = $0 }
        monitor.appShortcuts = [target]
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(unavailable, [target.id])
        UnregisterEventHotKey(registration)
        monitor.hotkeysSuspended = true
        monitor.hotkeysSuspended = false
        XCTAssertTrue(unavailable.isEmpty)
    }

    func testCarbonRoutingWhileEditingAndAfterReassignment() async throws {
        let monitor = SelectionMonitor(accessibility: AccessibilityService())
        monitor.hotkeyEnabled = false
        var calculator = try app()
        calculator.hotkey = GlobalHotkey(keyCode: 113, modifiers: [.command, .option, .shift, .control])
        var received: [String] = []
        var unavailable = Set<String>()
        monitor.onAppShortcut = { received.append($0.id) }
        monitor.onUnavailableApps = { unavailable = $0 }
        monitor.appShortcuts = [calculator]
        monitor.start()
        defer { monitor.stop() }
        XCTAssertTrue(unavailable.isEmpty)
        try await send(5)
        XCTAssertEqual(received, [calculator.id])
        monitor.hotkeysSuspended = true
        try await send(5)
        monitor.hotkeysSuspended = false
        var calendar = try app("Calendar")
        calendar.hotkey = calculator.hotkey
        monitor.appShortcuts = [calendar, calculator]
        XCTAssertEqual(unavailable, [calculator.id])
        try await send(5)
        try await send(6)
        try await send(7)
        XCTAssertEqual(received, [calculator.id, calendar.id])
        monitor.appShortcuts = []
        try await send(7)
        XCTAssertTrue(unavailable.isEmpty)
        XCTAssertEqual(received.count, 2)
    }

    func testScreenTextShortcutIsOptInRoutedAndReportsClashes() async throws {
        let suite = "BelloBoxTests.ScreenTextShortcut.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.screenTextHotkeyEnabled)
        XCTAssertEqual(settings.screenTextHotkey.displayString, "⌃⌥⌘T")
        settings.setScreenTextHotkey(settings.globalHotkey)
        settings.screenTextHotkeyEnabled = true
        XCTAssertEqual(settings.hotkeyConflictMessages.count, 1)
        XCTAssertEqual(AppSettings(defaults: defaults).screenTextHotkey, settings.globalHotkey)

        let monitor = SelectionMonitor(accessibility: AccessibilityService())
        monitor.hotkeyEnabled = false
        monitor.screenTextHotkey = GlobalHotkey(keyCode: 106, modifiers: [.command, .option, .shift, .control])
        var fired = 0
        monitor.onScreenTextHotkey = { fired += 1 }
        monitor.start()
        defer { monitor.stop() }
        try await send(4)
        XCTAssertEqual(fired, 0)
        monitor.screenTextHotkeyEnabled = true
        try await send(4)
        XCTAssertEqual(fired, 1)
        monitor.recordingHotkey = monitor.screenTextHotkey
        monitor.recordingHotkeyEnabled = true
        try await send(4)
        XCTAssertEqual(fired, 1, "A combination already used by Recording is not registered twice")
    }

    /// Deliver only to this test process, without synthesizing system keystrokes.
    private func send(_ id: UInt32) async throws {
        var event: EventRef?
        let result = CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                                 GetCurrentEventTime(), 0, &event)
        XCTAssertEqual(result, noErr)
        let press = try XCTUnwrap(event)
        defer { ReleaseEvent(press) }
        var key = EventHotKeyID(signature: 0x42425848, id: id)
        XCTAssertEqual(SetEventParameter(press, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                         MemoryLayout<EventHotKeyID>.size, &key), noErr)
        SendEventToEventTarget(press, GetApplicationEventTarget())
        try await Task.sleep(nanoseconds: 30_000_000)
    }
}
