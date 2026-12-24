import AppKit
import XCTest
@testable import BelloBox

final class ImageExportServiceTests: XCTestCase {
    func testPNGOutputHasMagicBytes() throws {
        let data = try ImageExportService.pngData(from: ScreenshotTestHelpers.image(width: 8, height: 8))
        XCTAssertEqual(Array(data.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
    }

    func testJPEGOutputHasMagicBytes() throws {
        let data = try ImageExportService.jpegData(from: ScreenshotTestHelpers.image(width: 8, height: 8), quality: 0.8)
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8])
    }

    private func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    func testARetinaPictureKeepsItsSizeOnScreen() throws {
        let image = ScreenshotTestHelpers.image(width: 80, height: 40)
        XCTAssertEqual(try XCTUnwrap(properties(ImageExportService.pngData(from: image, scale: 2))[kCGImagePropertyDPIWidth] as? Double), 144, accuracy: 0.1)
        XCTAssertNil(try properties(ImageExportService.pngData(from: image))[kCGImagePropertyDPIWidth])
    }

    @MainActor
    func testCopyingOffersPNGAndTIFFAndBecomesPlainDataWhenReady() throws {
        let pasteboard = NSPasteboard(name: .init("ImageExportServiceTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let image = ScreenshotTestHelpers.stripedImage(width: 120, height: 60)
        let png = try ImageExportService.copyToPasteboard(image, scale: 2, pasteboard: pasteboard)
        XCTAssertEqual(pasteboard.data(forType: .png), try png.data())
        XCTAssertEqual(NSImage(pasteboard: pasteboard)?.size, NSSize(width: 60, height: 30))
        let ready = expectation(description: "encoded")
        png.whenDone { _ in ready.fulfill() }
        wait(for: [ready], timeout: 5)
        XCTAssertEqual(pasteboard.data(forType: .png), try png.data())
        let tiff = try XCTUnwrap(pasteboard.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:)))
        XCTAssertEqual(tiff.pixelsWide, 120)
        XCTAssertEqual(tiff.size, NSSize(width: 60, height: 30))
    }

    @MainActor
    func testAnotherCopyIsNotOverwrittenByALatePNG() throws {
        let pasteboard = NSPasteboard(name: .init("ImageExportServiceTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let png = try ImageExportService.copyToPasteboard(ScreenshotTestHelpers.image(width: 900, height: 900), pasteboard: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("newer", forType: .string)
        let ready = expectation(description: "encoded")
        png.whenDone { _ in ready.fulfill() }
        wait(for: [ready], timeout: 5)
        XCTAssertEqual(pasteboard.string(forType: .string), "newer")
        XCTAssertNil(pasteboard.data(forType: .png))
    }

    func testNamesSayWhatAndWhen() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        var document = ScreenshotDocument(baseImage: ScreenshotTestHelpers.image(width: 4, height: 4), scale: 1, source: .importedClipboard)
        document.createdAt = Date(timeIntervalSince1970: 1_798_207_509)
        XCTAssertEqual(ImageExportService.fileName(for: document, timeZone: utc), "Screenshot 2026-12-25 at 14.05.09")
        for (owner, name) in [("Safari", "Safari"), ("a/b:c", "a b c"), ("..", "Screenshot"), ("", "Screenshot")] {
            document.source = .window(title: "x", ownerName: owner, windowID: 1)
            XCTAssertEqual(ImageExportService.fileName(for: document, timeZone: utc), "\(name) 2026-12-25 at 14.05.09")
        }
    }

    @MainActor
    func testADraggedPictureIsAPrivateFileThatCanBeTakenBack() throws {
        let url = try DraggedFiles.write(Data([1, 2, 3]), named: "Screenshot.png")
        XCTAssertEqual(try Data(contentsOf: url), Data([1, 2, 3]))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int, 0o700)
        DraggedFiles.remove(url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("ImageExportServiceTests-\(UUID().uuidString)")
        try Data().write(to: other)
        defer { try? FileManager.default.removeItem(at: other) }
        DraggedFiles.remove(other)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "Only its own files")
    }

    @MainActor
    func testAPinShrinksAndGrowsAroundThePointerAndCloses() throws {
        let pins = PinnedScreenshots()
        let pin = pins.pin(ScreenshotTestHelpers.image(width: 400, height: 200), scale: 2, name: "x", frame: CGRect(x: 100, y: 200, width: 200, height: 100), edit: nil)
        XCTAssertEqual(pin.frame, CGRect(x: 100, y: 200, width: 200, height: 100))
        pin.magnify(to: 2, anchor: CGPoint(x: 0, y: 0))
        XCTAssertEqual(pin.frame, CGRect(x: 100, y: 200, width: 400, height: 200))
        pin.magnify(to: 0.0001)
        XCTAssertEqual(pin.frame.height, 40, accuracy: 0.5, "Always large enough to grab")
        pin.close()
        XCTAssertTrue(pins.panels.isEmpty)
    }
}
