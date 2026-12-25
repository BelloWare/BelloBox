import XCTest
@testable import BelloBox

final class SelectionGestureTests: XCTestCase {
    func testOnlyAPressThatCanSelectTextAsksForASelection() {
        var gesture = SelectionGesture()
        let point = CGPoint(x: 100, y: 100)
        gesture.press(at: point, clickCount: 1, shift: false)
        XCTAssertFalse(gesture.release(at: CGPoint(x: 101, y: 101)), "A plain click selects nothing")
        gesture.press(at: point, clickCount: 1, shift: false)
        XCTAssertTrue(gesture.release(at: CGPoint(x: 104, y: 100)), "One narrow letter")
        gesture.press(at: point, clickCount: 2, shift: false)
        XCTAssertTrue(gesture.release(at: point), "A word")
        gesture.press(at: point, clickCount: 1, shift: true)
        XCTAssertTrue(gesture.release(at: point), "Extended to here")
        XCTAssertTrue(gesture.release(at: point), "The press was not seen")
    }
}
