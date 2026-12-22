import CoreGraphics
import Foundation
import Vision

/// What "Copy Text from Screen" found in the selected area.
struct ScreenText: Equatable {
    var text: String
    /// The text came from a QR code or barcode, not from written words.
    var isCode = false

    /// A web address in a code can be opened, but only when the user asks.
    var link: URL? {
        guard isCode, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else { return nil }
        return url
    }

    var summary: String {
        isCode ? "Copied the code's content" : "Copied \(counted(text.count, "character"))"
    }
}

/// Reads words or a QR code from a screenshot with Apple Vision. Nothing leaves the Mac.
struct ScreenTextReader {
    /// A code filling this much of the selection is what the user pointed at; a
    /// smaller one next to written text is not.
    static let codeShare: CGFloat = 0.2
    var ocr: OCRService = MacVisionOCRService()

    func read(_ document: ScreenshotDocument, options: OCROptions = .default) async throws -> ScreenText {
        let codes = await Self.codes(in: document.baseImage)
        let payload = codes.map(\.payload).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: "\n")
        if codes.reduce(0, { $0 + $1.share }) >= Self.codeShare { return ScreenText(text: payload, isCode: true) }
        do {
            return ScreenText(text: try await ocr.recognize(document: document, options: options).plainText)
        } catch OCRError.noTextFound where !payload.isEmpty {
            return ScreenText(text: payload, isCode: true)
        }
    }

    private static func codes(in image: CGImage) async -> [(payload: String, share: CGFloat)] {
        await Task.detached(priority: .userInitiated) {
            // The newer readers can come back empty on Macs without the hardware they
            // expect, without reporting an error; the first one works everywhere.
            for revision in [VNDetectBarcodesRequest.defaultRevision, VNDetectBarcodesRequestRevision1] {
                let request = VNDetectBarcodesRequest()
                request.revision = revision
                // A failed code search must not stop the words from being read.
                try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                let found = (request.results ?? []).compactMap { code in
                    code.payloadStringValue.map { ($0, code.boundingBox.width * code.boundingBox.height) }
                }
                if !found.isEmpty { return found }
            }
            return []
        }.value
    }
}
