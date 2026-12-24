#if DEBUG
import AppKit
import SwiftUI

/// Exports and markers the end-to-end scripts read after a selection.
extension CaptureOverlayController {
    func writeE2EOverlayExportIfNeeded(viewModel: ScreenshotPopupViewModel, selection: CaptureSelection) {
        let env = ProcessInfo.processInfo.environment
        let outputPath = env["BELLOBOX_E2E_CAPTURE_OVERLAY_OUTPUT"]
        let markerPath = env["BELLOBOX_E2E_CAPTURE_OVERLAY_MARKER"]
        guard outputPath?.isEmpty == false || markerPath?.isEmpty == false else { return }

        do {
            let size = viewModel.visibleImageSize
            let rect = CGRect(
                x: max(4, size.width * 0.08),
                y: max(4, size.height * 0.08),
                width: max(20, min(96, size.width * 0.35)),
                height: max(18, min(64, size.height * 0.25))
            )
            viewModel.addVisibleAnnotation(.rectangle(rect))
            viewModel.beginTextAnnotation(atVisiblePoint: CGPoint(x: rect.minX + 6, y: min(size.height - 34, rect.maxY + 8)))
            viewModel.updateEditingText("E2E")
            viewModel.endTextEditing()

            let rendered = try AnnotationRenderer.render(viewModel.document)
            if let outputPath, !outputPath.isEmpty {
                try Self.writePNG(rendered, to: outputPath)
            }
            let visibleColorTag = Self.colorTag(for: viewModel.basePreviewImage())
            let annotationCount = viewModel.document.annotations.count
            Self.writeE2EMarker(
                markerPath,
                lines: [
                    "kind=capture-overlay-screenshot",
                    "status=success",
                    "selection=\(Self.serialize(selection.cocoaRect))",
                    "selectionDisplayID=\(Self.selectionDisplayID(selection).map { String($0) } ?? "nil")",
                    "documentSource=\(Self.describe(viewModel.document.source))",
                    "baseImageColorTag=\(visibleColorTag)",
                    "imageWidth=\(rendered.width)",
                    "imageHeight=\(rendered.height)",
                    "annotationCount=\(annotationCount)",
                    "fileSize=\(Self.fileSize(at: outputPath))",
                ] + e2eSelectionAdjustmentLines(viewModel: viewModel)
            )
        } catch {
            Self.writeE2EMarker(
                markerPath,
                lines: [
                    "kind=capture-overlay-screenshot",
                    "status=failure",
                    "error=\(error.localizedDescription)",
                ]
            )
        }
        e2eQuitIfRequested()
    }

    /// Exercises the post-capture resize path the same way the handles do: shrink the
    /// selection by 20 px on the right and bottom, render, then undo and render again.
    private func e2eSelectionAdjustmentLines(viewModel: ScreenshotPopupViewModel) -> [String] {
        guard viewModel.supportsSelectionAdjustment else { return ["resizeSupported=false"] }
        do {
            let crop = viewModel.selectionCropRect
            let shrunk = CGRect(
                x: crop.minX,
                y: crop.minY,
                width: max(1, crop.width - 20),
                height: max(1, crop.height - 20)
            )
            viewModel.beginSelectionAdjustment()
            viewModel.setSelectionCropRect(shrunk)
            viewModel.endSelectionAdjustment()
            let resized = try AnnotationRenderer.render(viewModel.document)
            viewModel.undo()
            let restored = try AnnotationRenderer.render(viewModel.document)
            return [
                "resizeSupported=true",
                "resizedImageWidth=\(resized.width)",
                "resizedImageHeight=\(resized.height)",
                "undoRestoredWidth=\(restored.width)",
                "undoRestoredHeight=\(restored.height)",
            ]
        } catch {
            return ["resizeSupported=true", "resizeError=\(error.localizedDescription)"]
        }
    }

    private func e2eQuitIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard env["BELLOBOX_E2E_QUIT_AFTER_HOOKS"] == "1" || env["BELLOBOX_E2E_QUIT_AFTER_E2E"] == "1" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApp.terminate(nil)
        }
    }

    private static func writePNG(_ image: CGImage, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ImageExportService.pngData(from: image).write(to: url, options: .atomic)
    }

    private static func writeE2EMarker(_ path: String?, lines: [String]) {
        guard let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        let payload = (lines + ["timestamp=\(Date().timeIntervalSince1970)"]).joined(separator: "\n")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? payload.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func fileSize(at path: String?) -> Int {
        guard let path, !path.isEmpty,
              let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber
        else { return 0 }
        return size.intValue
    }

    private static func selectionDisplayID(_ selection: CaptureSelection) -> CGDirectDisplayID? {
        switch selection {
        case let .area(area):
            return area.displayID
        case let .display(display):
            return display.displayID
        case .window:
            return nil
        }
    }

    private static func describe(_ source: ScreenshotSource) -> String {
        switch source {
        case let .area(rect, displayID):
            return "area(displayID=\(displayID.map { String($0) } ?? "nil"),rect=\(serialize(rect)))"
        case let .display(displayID):
            return "display(id=\(displayID.map { String($0) } ?? "nil"))"
        case let .window(title, ownerName, windowID):
            return "window(id=\(windowID.map { String($0) } ?? "nil"),owner=\(ownerName ?? ""),title=\(title ?? ""))"
        case let .scrolling(target, frameCount):
            return "scrolling(title=\(target.title ?? ""),frames=\(frameCount))"
        case .importedClipboard:
            return "importedClipboard"
        }
    }

    private static func colorTag(for image: CGImage) -> String {
        let pixel = samplePixel(image)
        if pixel.green > 130, pixel.red < 100, pixel.blue < 120 {
            return "secondary-left"
        }
        if pixel.red > 130, pixel.green < 100, pixel.blue < 100 {
            return "primary"
        }
        if pixel.blue > 130, pixel.red < 100 {
            return "upper"
        }
        return "\(pixel.red),\(pixel.green),\(pixel.blue),\(pixel.alpha)"
    }

    private static func samplePixel(_ image: CGImage) -> (red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) {
        var data = [UInt8](repeating: 0, count: 4)
        guard image.width > 0, image.height > 0,
              let context = CGContext(
                data: &data,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return (0, 0, 0, 0) }
        let x = image.width / 2
        let y = image.height / 2
        context.translateBy(x: CGFloat(-x), y: CGFloat(y - image.height + 1))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (data[0], data[1], data[2], data[3])
    }

}
#endif
