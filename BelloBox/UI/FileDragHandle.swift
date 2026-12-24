import AppKit
import SwiftUI

/// Files made only to be dragged into another app. They are kept until Bello Box quits,
/// because the other app may read them well after the drop.
enum DraggedFiles {
    static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("BelloBoxDrags-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true) }

    private static let clearsAtQuit: Void = {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in clear() }
    }()

    static func write(_ data: Data, named name: String) throws -> URL {
        _ = clearsAtQuit
        let folder = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    static func remove(_ url: URL) {
        guard url.path.hasPrefix(folder.path + "/") else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    static func clear() { try? FileManager.default.removeItem(at: folder) }
}

/// A button-sized handle that drags a file into any app that takes files.
struct FileDragHandle: NSViewRepresentable {
    var label: String
    /// Pressed: a good moment to start encoding.
    var prepare: () -> Void = {}
    var file: () throws -> URL
    var preview: () -> NSImage?
    var onDropped: () -> Void = {}

    func makeNSView(context: Context) -> FileDragHandleView { FileDragHandleView() }

    func updateNSView(_ view: FileDragHandleView, context: Context) {
        view.source = self
        view.toolTip = label
        view.setAccessibilityLabel(label)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FileDragHandleView, context: Context) -> CGSize? { CGSize(width: 28, height: 28) }
}

final class FileDragHandleView: NSView, NSDraggingSource {
    var source: FileDragHandle?
    private var pressed: NSPoint?
    private var dragged: URL?
    private var isHovered = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered {
            NSColor.labelColor.withAlphaComponent(0.07).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium).applying(.init(paletteColors: [.labelColor]))
        guard let symbol = NSImage(systemSymbolName: "hand.draw", accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return }
        symbol.draw(in: NSRect(x: bounds.midX - symbol.size.width / 2, y: bounds.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseDown(with event: NSEvent) {
        pressed = event.locationInWindow
        source?.prepare()
    }

    override func mouseUp(with event: NSEvent) { pressed = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, let source, hypot(event.locationInWindow.x - pressed.x, event.locationInWindow.y - pressed.y) > 3 else { return }
        self.pressed = nil
        guard let url = try? source.file() else { NSSound.beep(); return }
        dragged = url
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let image = source.preview() ?? NSWorkspace.shared.icon(forFile: url.path)
        let fit = min(1, 160 / max(image.size.width, image.size.height, 1))
        let size = NSSize(width: image.size.width * fit, height: image.size.height * fit)
        let point = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation.isEmpty { dragged.map(DraggedFiles.remove) } else { source?.onDropped() }
        dragged = nil
    }
}
