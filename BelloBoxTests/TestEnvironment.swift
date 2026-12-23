import AppKit
import XCTest

/// The test bundle's principal class, created before any test runs. The general clipboard
/// belongs to the person at the Mac: tests, the app code they call and AppKit's own copy and
/// paste all get a private one instead.
@objc(BelloBoxTestEnvironment)
final class TestEnvironment: NSObject, XCTestObservation {
    override init() {
        super.init()
        if let real = class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.general)),
           let stand = class_getClassMethod(NSPasteboard.self, #selector(NSPasteboard.boardForTests)) {
            method_exchangeImplementations(real, stand)
        }
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleDidFinish(_ testBundle: Bundle) { NSPasteboard.privateForTests.releaseGlobally() }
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
