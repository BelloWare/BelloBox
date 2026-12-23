import AppKit
import XCTest
@testable import BelloBox

@MainActor
final class WorkspaceNavigationTests: XCTestCase {
    func testOpeningToolsInTestsLeavesThePersonsListsAlone() {
        let keys = ["launcherRecents", "launcherFavorites"]
        let before = keys.map { UserDefaults.standard.stringArray(forKey: $0) }
        let recents = LauncherStoredLists.recents(in: .standard), favorites = LauncherStoredLists.favorites(in: .standard)
        defer {
            LauncherStoredLists.save(recents: recents, in: .standard)
            LauncherStoredLists.save(favorites: favorites, in: .standard)
        }
        let shelf = HomeShelf(defaults: .standard)
        LauncherStoredLists.save(recents: ["cron", "review-only"], in: .standard)
        shelf.toggleFavorite(.cron)
        XCTAssertEqual(LauncherStoredLists.recents(in: .standard), ["cron", "review-only"])
        XCTAssertEqual(keys.map { UserDefaults.standard.stringArray(forKey: $0) }, before)
    }

    func testEveryToolCanBeFoundFromHomeWithoutUsingThePalette() {
        let tools = Set(HomeCategory.allCases.flatMap(\.commands))
        XCTAssertEqual(tools, Set(LauncherCommand.allCases.filter { $0 != .home && $0 != .settings }))
        for category in HomeCategory.allCases {
            XCTAssertEqual(category.commands.count, Set(category.commands).count)
        }
    }

    func testHomeShelfFollowsThePaletteAndNeverListsAToolTwice() {
        let name = "HomeShelf.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let shelf = HomeShelf(defaults: defaults)
        XCTAssertEqual(Set(shelf.favorites), [.json, .compare, .screenshot, .worldClock])
        XCTAssertTrue(shelf.recents.isEmpty)

        LauncherStoredLists.save(recents: ["settings", "json", "qr", "removedTool", "regex"], in: defaults)
        shelf.reload()
        XCTAssertEqual(shelf.recents, [.qr, .regex], "Favorites, app pages and unknown IDs are left out")
        shelf.toggleFavorite(.qr)
        XCTAssertTrue(shelf.isFavorite(.qr))
        XCTAssertEqual(shelf.recents, [.regex])
        XCTAssertTrue(LauncherModel(selection: TextSelection(text: "", anchorRect: nil, appName: nil, bundleID: nil, pid: nil), snippets: SnippetStore(), defaults: defaults).favorites.contains("qr"), "The palette sees the same list")
        shelf.toggleFavorite(.qr)
        XCTAssertFalse(LauncherStoredLists.favorites(in: defaults).contains("qr"))
    }

    func testEveryToolHasAFamilyColorAndSharedSymbolsAgree() {
        for command in LauncherCommand.allCases {
            XCTAssertNotNil(ToolFamily.bySymbol[command.symbol], command.id)
        }
        XCTAssertEqual(LauncherCommand.screenshot.family, .capture)
        XCTAssertEqual(LauncherCommand.jsonSchema.family, .data)
        XCTAssertEqual(LauncherCommand.jwt.family, .network)
    }

    func testHomeShowsARegularWindowAndOnlyOpensToolsWhenRequested() throws {
        let name = "WorkspaceNavigation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        let controller = MainWindowController()
        var launches = 0
        let action = { launches += 1 }
        controller.show(settings: settings, canCheckForUpdates: false, onOpenSettings: action,
            onOpenGuide: action, onOpenLauncher: action, onCapture: action, onScrollCapture: action,
            onRecord: action, onOpenQR: action, onOpenTextTools: action, onOpenWorldClock: action,
            onCheckForUpdates: action, onOpenTool: { _ in launches += 1 })
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        XCTAssertTrue(window.styleMask.contains(.titled))
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertEqual(launches, 0)
        controller.hide()
        XCTAssertFalse(window.isVisible)
        controller.show(settings: settings, canCheckForUpdates: false, onOpenSettings: action,
            onOpenGuide: action, onOpenLauncher: action, onCapture: action, onScrollCapture: action,
            onRecord: action, onOpenQR: action, onOpenTextTools: action, onOpenWorldClock: action,
            onCheckForUpdates: action)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(launches, 0)
    }

    func testPageNavigationStaysValidForShortFilteredLists() {
        let name = "WorkspacePages.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let selection = TextSelection(text: "", anchorRect: nil, appName: nil, bundleID: nil, pid: nil)
        let model = LauncherModel(selection: selection, snippets: SnippetStore(), defaults: defaults)
        model.query = "json"
        for direction in [-7, 7, -14, 14] {
            model.move(direction)
            XCTAssertNotNil(model.selectedCommand)
        }
        model.query = "regex"
        model.move(-7)
        XCTAssertEqual(model.selectedCommand, .regex)
    }
}
