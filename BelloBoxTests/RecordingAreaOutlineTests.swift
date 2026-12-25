import AppKit
import XCTest
@testable import BelloBox

@MainActor
final class RecordingAreaOutlineTests: XCTestCase {
    private let runtime = RecordingRuntimeState(sessionID: RecordingSessionID(), startedAt: Date(), targetDescription: "Area", elapsed: 0,
                                               isMicEnabled: false, isSystemAudioEnabled: false, isInputOverlayEnabled: false, isSecureFieldHidden: false)

    func testTheLineIsOutsideTheAreaAndGoesWithTheRecording() throws {
        let outline = RecordingAreaOutline(), area = CGRect(x: 200, y: 200, width: 300, height: 200)
        outline.update(for: .countingDown(3))
        XCTAssertNil(outline.panel, "A window or a whole display needs no line")
        outline.area = area
        outline.update(for: .countingDown(3))
        let panel = try XCTUnwrap(outline.panel)
        let border = try XCTUnwrap(panel.contentView?.layer).borderWidth
        XCTAssertFalse(panel.frame.insetBy(dx: border, dy: border).intersection(area) != area, "The line never covers the area")
        XCTAssertTrue(panel.ignoresMouseEvents)
        outline.update(for: .recording(runtime))
        XCTAssertTrue(outline.panel === panel)
        outline.update(for: .finishing)
        XCTAssertNil(outline.panel)
        XCTAssertNil(outline.area, "The next recording starts without it")
    }
}
