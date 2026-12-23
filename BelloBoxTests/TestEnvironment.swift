import AppKit
import XCTest

/// The test bundle's principal class, created before any test runs. The general clipboard
/// belongs to the person at the Mac: tests, the app code they call and AppKit's own copy and
/// paste all get a private one instead. The settings files the tests made go when they are done.
@objc(BelloBoxTestEnvironment)
final class TestEnvironment: NSObject, XCTestObservation {
    override init() {
        super.init()
        _ = TestSuiteFiles.before
        if let real = class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.general)),
           let stand = class_getClassMethod(NSPasteboard.self, #selector(NSPasteboard.boardForTests)) {
            method_exchangeImplementations(real, stand)
        }
        if let real = class_getInstanceMethod(UserDefaults.self, #selector(UserDefaults.removePersistentDomain(forName:))),
           let noted = class_getInstanceMethod(UserDefaults.self, #selector(UserDefaults.removeAndNoteDomain(_:))) {
            method_exchangeImplementations(real, noted)
        }
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        NSPasteboard.privateForTests.releaseGlobally()
        TestSuiteFiles.removeAll()
    }
}

/// macOS leaves an empty settings file behind for every suite a test removes. Only suites this
/// process removed count, and never a file that was there before: other test processes run beside it.
private enum TestSuiteFiles {
    static let folder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Preferences")
    static let before = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    private static let lock = NSLock()
    private static var names: Set<String> = []

    static func note(_ name: String) { lock.withLock { _ = names.insert(name) } }

    static func removeAll() {
        let names: [String] = lock.withLock { self.names.filter { !before.contains($0 + ".plist") } }
        for name in names { CFPreferencesAppSynchronize(name as CFString) }
        // The settings service writes a moment later, so look a few times. It still writes a few
        // dozen after the process has ended, for suites that were in use until then.
        for _ in 0..<4 {
            Thread.sleep(forTimeInterval: 0.4)
            for name in names { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name + ".plist")) }
        }
    }
}

private extension UserDefaults {
    @objc func removeAndNoteDomain(_ name: String) {
        TestSuiteFiles.note(name)
        removeAndNoteDomain(name) // the original, once exchanged
    }
}

extension XCTestCase {
    /// Settings of its own for one test, gone when the test ends.
    func throwawayDefaults(_ label: String) -> UserDefaults {
        let name = "BelloBoxTests.\(label).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }
}

private extension NSPasteboard {
    static let privateForTests = NSPasteboard(name: .init("BelloBoxTests.general.\(ProcessInfo.processInfo.processIdentifier)"))
    @objc class func boardForTests() -> NSPasteboard { privateForTests }
}

final class TestEnvironmentTests: XCTestCase {
    func testTheRealClipboardIsOutOfReach() {
        XCTAssertNotEqual(NSPasteboard.general.name, .general)
        NSPasteboard.general.clearContents()
        XCTAssertTrue(NSPasteboard.general.setString("only here", forType: .string))
        let editor = NSTextView()
        editor.isRichText = false
        editor.paste(nil)
        XCTAssertEqual(editor.string, "only here", "AppKit's own paste reads it too")
    }
}
