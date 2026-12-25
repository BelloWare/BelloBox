import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ImageExportError: LocalizedError, Equatable {
    case encodingFailed(String)
    case pasteboardFailed
    case saveCancelled

    var errorDescription: String? {
        switch self {
        case let .encodingFailed(type):
            return "Could not encode image as \(type)."
        case .pasteboardFailed:
            return "Could not copy the image to the pasteboard."
        case .saveCancelled:
            return "Save was cancelled."
        }
    }
}

/// A PNG that is encoded once, away from the main thread. A full Retina screen takes about
/// a third of a second, a tall scrolling capture over a second; whoever needs the bytes
/// first waits, everyone else carries on.
final class PNGEncoding: @unchecked Sendable {
    let image: CGImage
    private let group = DispatchGroup()
    private var result: Result<Data, Error> = .failure(ImageExportError.encodingFailed("PNG"))

    init(_ image: CGImage, scale: CGFloat) {
        self.image = image
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            result = Result { try ImageExportService.pngData(from: image, scale: scale) }
            group.leave()
        }
    }

    func data() throws -> Data {
        group.wait()
        return try result.get()
    }

    @MainActor func whenDone(_ body: @escaping @MainActor (Result<Data, Error>) -> Void) {
        group.notify(queue: .main) { MainActor.assumeIsolated { body(self.result) } }
    }
}

/// Puts a picture on the clipboard at once and hands over its bytes when they are ready.
/// TIFF is only made for an app that asks for it: uncompressed, it is five times the size
/// of everything else.
private final class ClipboardPicture: NSObject, NSPasteboardItemDataProvider {
    private let png: PNGEncoding
    private let scale: CGFloat

    init(_ png: PNGEncoding, scale: CGFloat) {
        self.png = png
        self.scale = scale
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if type == .tiff {
            let bitmap = NSBitmapImageRep(cgImage: png.image)
            bitmap.size = NSSize(width: CGFloat(png.image.width) / scale, height: CGFloat(png.image.height) / scale)
            if let data = bitmap.tiffRepresentation(using: .lzw, factor: 0) { item.setData(data, forType: .tiff) }
        } else if let data = try? png.data() {
            item.setData(data, forType: type)
        }
    }
}

enum ImageExportService {
    /// `scale` is the picture's pixels per point: it is written as the resolution, so a
    /// Retina screenshot lands in a document at the size it had on screen.
    static func pngData(from image: CGImage, scale: CGFloat = 1) throws -> Data {
        let resolution = 72 * scale
        return try encodedData(from: image, type: UTType.png.identifier, properties: scale == 1 ? nil : [
            kCGImagePropertyDPIWidth as String: resolution,
            kCGImagePropertyDPIHeight as String: resolution,
        ])
    }

    static func jpegData(from image: CGImage, quality: CGFloat, scale: CGFloat = 1) throws -> Data {
        try encodedData(
            from: image,
            type: UTType.jpeg.identifier,
            properties: [
                kCGImageDestinationLossyCompressionQuality as String: quality,
                kCGImagePropertyDPIWidth as String: 72 * scale,
                kCGImagePropertyDPIHeight as String: 72 * scale,
            ]
        )
    }

    /// Returns right away; an app that pastes before the PNG is ready waits for it.
    @MainActor
    @discardableResult
    static func copyToPasteboard(_ image: CGImage, scale: CGFloat = 1, pasteboard: NSPasteboard = .general) throws -> PNGEncoding {
        let png = PNGEncoding(image, scale: scale)
        let item = NSPasteboardItem()
        guard item.setDataProvider(ClipboardPicture(png, scale: scale), forTypes: [.png, .tiff]) else { throw ImageExportError.pasteboardFailed }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { throw ImageExportError.pasteboardFailed }
        // On quitting, AppKit asks for what was promised and waits for it (checked with a copy
        // followed at once by terminate). The finished PNG replaces the promise much earlier.
        let mine = pasteboard.changeCount
        png.whenDone { result in
            if pasteboard.changeCount == mine, let data = try? result.get() { item.setData(data, forType: .png) }
        }
        return png
    }

    static func resized(_ image: CGImage, by factor: CGFloat) throws -> CGImage {
        let width = max(1, Int((CGFloat(image.width) * factor).rounded())), height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ImageExportError.encodingFailed("PNG") }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw ImageExportError.encodingFailed("PNG") }
        return result
    }

    /// "Safari 2026-12-25 at 14.05.09": sorts by time and says what it shows.
    static func fileName(for document: ScreenshotDocument, timeZone: TimeZone = .current) -> String {
        var subject = "Screenshot"
        if case let .window(_, owner?, _) = document.source {
            let clean = owner.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespaces))
            if !clean.isEmpty { subject = String(clean.prefix(60)) }
        }
        return "\(subject) \(stamp(document.createdAt, timeZone: timeZone))"
    }

    static func stamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: date)
    }

    @MainActor
    static func savePNG(
        _ image: CGImage, scale: CGFloat = 1, suggestedName: String, in window: NSWindow? = nil,
        savePanel: NSSavePanel? = nil,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let panel = savePanel ?? NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = suggestedName.hasSuffix(".png") ? suggestedName : "\(suggestedName).png"
        // Encoded while the name is being typed.
        let png = PNGEncoding(image, scale: scale)

        WindowDialogPresenter.present(panel, for: window) { response in
            guard response == .OK, let url = panel.url else {
                completion(.failure(ImageExportError.saveCancelled))
                return
            }
            completion(Result { try png.data().write(to: url, options: .atomic) })
        }
    }

    private static func encodedData(from image: CGImage, type: String, properties: [String: Any]?) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else {
            throw ImageExportError.encodingFailed(type)
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary?)
        guard CGImageDestinationFinalize(destination) else {
            throw ImageExportError.encodingFailed(type)
        }
        return data as Data
    }
}
