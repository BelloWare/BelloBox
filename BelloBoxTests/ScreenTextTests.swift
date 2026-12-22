import AppKit
import XCTest
@testable import BelloBox

@MainActor
final class ScreenTextTests: XCTestCase {
    private func document(size: CGSize, _ draw: () -> Void) throws -> ScreenshotDocument {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor.white.setFill(); CGRect(origin: .zero, size: size).fill()
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return ScreenshotDocument(baseImage: try XCTUnwrap(context.makeImage()), scale: 2, source: .importedClipboard)
    }
    private func words(_ text: String, at point: CGPoint) {
        (text as NSString).draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: 34), .foregroundColor: NSColor.black])
    }
    private func code(_ text: String, in rect: CGRect) throws {
        try XCTUnwrap(QRCodeGenerator.image(for: text)).draw(in: rect)
    }

    func testReadsWordsAndPrefersACodeOnlyWhenItFillsTheSelection() async throws {
        let reader = ScreenTextReader()
        let plain = try document(size: CGSize(width: 900, height: 200)) { words("Invoice total 128 dollars", at: CGPoint(x: 40, y: 80)) }
        let read = try await reader.read(plain)
        XCTAssertFalse(read.isCode); XCTAssertTrue(read.text.contains("Invoice total 128"), read.text); XCTAssertNil(read.link)

        let large = try document(size: CGSize(width: 500, height: 560)) {
            try? code("https://example.com/menu", in: CGRect(x: 50, y: 100, width: 400, height: 400)); words("Scan me", at: CGPoint(x: 180, y: 30))
        }
        let scanned = try await reader.read(large)
        XCTAssertEqual(scanned, ScreenText(text: "https://example.com/menu", isCode: true))
        XCTAssertEqual(scanned.link?.host, "example.com")

        let small = try document(size: CGSize(width: 1400, height: 700)) {
            words("Opening hours are nine to five", at: CGPoint(x: 60, y: 520)); try? code("https://example.com", in: CGRect(x: 1100, y: 60, width: 240, height: 240))
        }
        let mixed = try await reader.read(small)
        XCTAssertFalse(mixed.isCode); XCTAssertTrue(mixed.text.contains("Opening hours"), mixed.text)
    }

    func testOnlyWebAddressesFromCodesBecomeLinks() {
        XCTAssertNil(ScreenText(text: "https://example.com").link)
        for text in ["WIFI:S:Cafe;;", "javascript:alert(1)", "file:///etc/hosts", "https://", "plain"] { XCTAssertNil(ScreenText(text: text, isCode: true).link, text) }
        XCTAssertEqual(ScreenText(text: "a").summary, "Copied 1 character")
    }

    func testCopiesOnlyWhatWasFoundAndLeavesTheClipboardAloneOtherwise() async throws {
        let pasteboard = NSPasteboard(name: .init("BelloBoxTests.ScreenText.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents(); pasteboard.setString("kept", forType: .string)
        let model = ScreenTextHUDModel(visibleSeconds: 0.2)
        var closed = false
        model.onClose = { closed = true }
        model.start(try document(size: CGSize(width: 400, height: 200)) {}, reader: ScreenTextReader(), options: .default, pasteboard: pasteboard)
        try await wait { model.state != .reading }
        guard case .failed = model.state else { return XCTFail("\(model.state)") }
        XCTAssertEqual(pasteboard.string(forType: .string), "kept")
        try await wait { closed }

        model.hover(true)
        closed = false
        model.start(try document(size: CGSize(width: 900, height: 200)) { words("Meet at the station", at: CGPoint(x: 40, y: 80)) },
                    reader: ScreenTextReader(), options: .default, pasteboard: pasteboard)
        try await wait { model.state != .reading }
        XCTAssertEqual(pasteboard.string(forType: .string), "Meet at the station")
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertFalse(closed, "The card stays while the pointer is on it")
        model.hover(false)
        try await wait { closed }
    }

    /// The overlay hands over exactly the pixels that were selected, already closed.
    func testOverlayHandsOverTheSelectedPixelsInsteadOfOpeningTheEditor() async throws {
        let suite = "BelloBoxTests.ScreenText.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let screen = try XCTUnwrap(NSScreen.main), display = try XCTUnwrap(ScreenCoordinateSpace.displayID(for: screen))
        let area = CGRect(x: screen.frame.minX + 100, y: screen.frame.minY + 120, width: 420, height: 80)
        let frozen = try document(size: CGSize(width: screen.frame.width * 2, height: screen.frame.height * 2)) {
            words("Gate closes at noon", at: CGPoint(x: 240, y: 300))
            words("Somewhere else entirely", at: CGPoint(x: 240, y: 700))
        }
        let controller = CaptureOverlayController(screenCaptureService: ScreenCaptureService(), settings: AppSettings(defaults: defaults), macOCRService: MacVisionOCRService())
        defer { controller.cancel() }
        var picked: (ScreenshotDocument, CGRect)?, windowsWhenPicked: Int?
        controller.onPick = { [weak controller] in picked = ($0, $1); windowsWhenPicked = controller?.debugOverlayWindowCount }
        controller.beginScreenshotForTesting(
            snapshots: [DisplaySnapshot(displayID: display, screenFrame: screen.frame, scale: 2, image: frozen.baseImage)],
            initialSelection: .area(CaptureArea(cocoaRect: area, displayID: display)), onError: { XCTFail($0) })
        let (selected, rect) = try XCTUnwrap(picked)
        XCTAssertEqual(rect, area); XCTAssertEqual(windowsWhenPicked, 0)
        XCTAssertNil(controller.debugActiveScreenshotViewModel)
        XCTAssertEqual(selected.baseImage.width, 840); XCTAssertEqual(selected.baseImage.height, 160)
        let read = try await ScreenTextReader().read(selected)
        XCTAssertEqual(read.text, "Gate closes at noon")
    }

    func testTheCardStaysOnScreenBesideTheSelection() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900), size = CGSize(width: 340, height: 120)
        let middle = CGRect(x: 500, y: 400, width: 300, height: 100)
        XCTAssertEqual(ScreenTextHUDPanel.origin(for: size, beside: middle, visibleFrame: screen), CGPoint(x: 480, y: 268))
        for area in [middle, CGRect(x: 0, y: 0, width: 200, height: 60), screen, CGRect(x: 1400, y: 860, width: 40, height: 40)] {
            XCTAssertTrue(screen.contains(CGRect(origin: ScreenTextHUDPanel.origin(for: size, beside: area, visibleFrame: screen), size: size)), "\(area)")
        }
    }

    private func wait(_ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
