import AppKit

/// Marks the area being recorded, so it stays clear what will be in the movie. Everything
/// is drawn outside the area and lets clicks through, so none of it is ever recorded or in
/// the way.
@MainActor
final class RecordingAreaOutline {
    static let width: CGFloat = 3
    /// The part being recorded, in Cocoa screen coordinates; nil for windows and displays.
    var area: CGRect? { didSet { if area == nil { hide() } } }
    private(set) var panel: NSPanel?

    func update(for state: RecordingState) {
        switch state {
        case .countingDown, .recording: show(color: CaptureDimmingView.selectionColor)
        case .paused: show(color: .systemGray)
        case .idle, .requestingPermissions, .choosingTarget: hide()
        case .finishing, .convertingToGIF, .reviewing, .failed: area = nil
        }
    }

    private func show(color: NSColor) {
        guard let area else { return }
        let frame = area.insetBy(dx: -Self.width, dy: -Self.width)
        let panel = panel ?? makePanel(frame)
        self.panel = panel
        panel.contentView?.layer?.borderColor = color.cgColor
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    private func makePanel(_ frame: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        // Another app's capture of the screen doesn't need our line either.
        panel.sharingType = .none
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.borderWidth = Self.width - 1
        view.layer?.cornerRadius = 2
        view.setAccessibilityElement(false)
        panel.contentView = view
        return panel
    }
}
