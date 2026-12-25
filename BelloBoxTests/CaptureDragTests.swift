import AppKit
import XCTest
@testable import BelloBox

final class CaptureDragTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)

    func testAPlainDragIsTheAreaBetweenItsEnds() {
        var drag = CaptureDrag(at: CGPoint(x: 300, y: 200), bounds: bounds)
        drag.drag(to: CGPoint(x: 100, y: 260))
        XCTAssertEqual(drag.rect, CGRect(x: 100, y: 200, width: 200, height: 60))
        drag.drag(to: CGPoint(x: -50, y: 900))
        XCTAssertEqual(drag.rect, CGRect(x: 0, y: 200, width: 300, height: 400), "Stops at the edges of the display")
    }

    func testShiftKeepsItSquareAlsoAtAnEdge() {
        var drag = CaptureDrag(at: CGPoint(x: 300, y: 200), bounds: bounds)
        drag.isSquare = true
        drag.drag(to: CGPoint(x: 400, y: 230))
        XCTAssertEqual(drag.rect, CGRect(x: 300, y: 200, width: 100, height: 100))
        drag.drag(to: CGPoint(x: 250, y: 20))
        XCTAssertEqual(drag.rect, CGRect(x: 120, y: 20, width: 180, height: 180))
        drag.drag(to: CGPoint(x: 990, y: 210))
        XCTAssertEqual(drag.rect, CGRect(x: 300, y: 200, width: 400, height: 400))
    }

    func testOptionGrowsFromTheMiddle() {
        var drag = CaptureDrag(at: CGPoint(x: 500, y: 300), bounds: bounds)
        drag.isCentered = true
        drag.drag(to: CGPoint(x: 600, y: 320))
        XCTAssertEqual(drag.rect, CGRect(x: 400, y: 280, width: 200, height: 40))
        drag.isSquare = true
        drag.drag(to: CGPoint(x: 1000, y: 320))
        XCTAssertEqual(drag.rect, CGRect(x: 200, y: 0, width: 600, height: 600))
    }

    func testSpaceMovesTheWholeAreaAndDraggingGoesOn() {
        var drag = CaptureDrag(at: CGPoint(x: 100, y: 100), bounds: bounds)
        drag.drag(to: CGPoint(x: 200, y: 150))
        drag.isMoving = true
        drag.drag(to: CGPoint(x: 260, y: 170))
        XCTAssertEqual(drag.rect, CGRect(x: 160, y: 120, width: 100, height: 50))
        drag.drag(to: CGPoint(x: 1000, y: 0))
        XCTAssertEqual(drag.rect.size, CGSize(width: 100, height: 50), "Moving never changes its size")
        XCTAssertTrue(bounds.contains(drag.rect))
        drag.isMoving = false
        drag.drag(to: CGPoint(x: 950, y: 300))
        XCTAssertEqual(drag.rect.maxX, 950)
        XCTAssertEqual(drag.rect.maxY, 300)
    }

    func testTheLastAreaIsKeptAndFitsASmallerDisplay() throws {
        let suite = "CaptureDragTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(LastCaptureArea.load(from: defaults))
        LastCaptureArea(rect: CGRect(x: 900, y: 500, width: 200, height: 200), displayID: 7).save(to: defaults)
        let last = try XCTUnwrap(LastCaptureArea.load(from: defaults))
        XCTAssertEqual(last.displayID, 7)
        XCTAssertEqual(last.rect(in: bounds), CGRect(x: 900, y: 500, width: 100, height: 100))
        XCTAssertNil(last.rect(in: CGRect(x: 0, y: 0, width: 800, height: 400)), "Nothing of it is left there")
    }

    func testTheLoupeStaysOnTheDisplay() {
        for x in stride(from: CGFloat(0), through: 1000, by: 50) {
            for y in stride(from: CGFloat(0), through: 600, by: 50) {
                let frame = CaptureDimmingView.loupeFrame(for: CGPoint(x: x, y: y), in: bounds)
                XCTAssertTrue(bounds.contains(frame), "\(x), \(y)")
                XCTAssertFalse(frame.contains(CGPoint(x: x, y: y)))
            }
        }
    }

    @MainActor
    func testArrowsMoveAndResizeTheCapturedAreaInOneUndoStep() throws {
        let suite = "CaptureDragTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var document = ScreenshotDocument(baseImage: ScreenshotTestHelpers.image(width: 400, height: 300), scale: 2, source: .importedClipboard)
        document.cropRect = CGRect(x: 100, y: 100, width: 100, height: 80)
        let model = ScreenshotPopupViewModel(document: document, settings: AppSettings(defaults: defaults), allowsSelectionAdjustment: true)
        func press(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
            XCTAssertTrue(model.handleEditKey(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                context: nil, characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}", isARepeat: false, keyCode: code))))
        }
        try press(124)
        try press(125, .shift)
        XCTAssertEqual(model.document.cropRect, CGRect(x: 102, y: 120, width: 100, height: 80))
        try press(123, .option)
        XCTAssertEqual(model.document.cropRect, CGRect(x: 102, y: 120, width: 98, height: 80))
        model.undo()
        XCTAssertEqual(model.document.cropRect, document.cropRect, "Presses in a row are one step")
        for _ in 0..<60 { try press(125, .shift) }
        XCTAssertEqual(model.document.cropRect, CGRect(x: 100, y: 220, width: 100, height: 80))
    }

    @MainActor
    func testReturnPicksTheLastAreaOnceHoweverLongItIsHeld() throws {
        let suite = "CaptureDragTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let screen = try XCTUnwrap(NSScreen.main), displayID = try XCTUnwrap(ScreenCoordinateSpace.displayID(for: screen))
        settings.lastCaptureArea = LastCaptureArea(rect: CGRect(x: 100, y: 120, width: 200, height: 100), displayID: displayID)
        let controller = CaptureOverlayController(screenCaptureService: ScreenCaptureService(), settings: settings, macOCRService: MacVisionOCRService())
        defer { controller.cancel() }
        let snapshot = DisplaySnapshot(displayID: displayID, screenFrame: screen.frame, scale: 1,
                                       image: ScreenshotTestHelpers.image(width: Int(screen.frame.width), height: Int(screen.frame.height)))
        controller.beginScreenshotForTesting(snapshots: [snapshot], onError: { XCTFail($0) })
        let window = try XCTUnwrap(controller.debugOverlayWindows.first)
        func press(repeated: Bool) throws -> Bool {
            controller.handleKeyEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36)))
        }
        XCTAssertTrue(try press(repeated: false))
        let model = try XCTUnwrap(controller.debugActiveScreenshotViewModel)
        XCTAssertEqual(model.document.cropRect, CGRect(x: 100, y: 120, width: 200, height: 100))
        XCTAssertTrue(try press(repeated: true), "A held key must not finish the screenshot")
        XCTAssertFalse(try press(repeated: false), "The next press belongs to the editor")
    }

    func testACornerLandsOnAWindowEdgeThatCanBeSeen() {
        let front = CGRect(x: 100, y: 100, width: 200, height: 200), back = CGRect(x: 200, y: 50, width: 400, height: 400)
        func snapped(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CaptureSnapping.snapped(CGPoint(x: x, y: y), windows: [front, back], bounds: bounds) }
        XCTAssertEqual(snapped(103, 97), CGPoint(x: 100, y: 100), "Both edges of a corner")
        XCTAssertEqual(snapped(97, 200), CGPoint(x: 100, y: 200))
        XCTAssertEqual(snapped(107, 200), CGPoint(x: 107, y: 200), "Too far away")
        XCTAssertEqual(snapped(203, 200), CGPoint(x: 203, y: 200), "The edge behind the front window can't be seen")
        XCTAssertEqual(snapped(203, 400), CGPoint(x: 200, y: 400))
        let full = CaptureSnapping.snapped(CGPoint(x: 997, y: 300), windows: [bounds], bounds: bounds)
        XCTAssertEqual(full, CGPoint(x: 997, y: 300), "A full-screen window has no edge to land on")
    }
}
