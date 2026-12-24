import AppKit
import SwiftUI

final class CaptureOverlayWindow: CopyingPanel {
#if DEBUG
    private(set) var debugOrderOutCount = 0
    override func orderOut(_ sender: Any?) {
        debugOrderOutCount += 1
        super.orderOut(sender)
    }
#endif
    var onEscape: (() -> Void)?

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: CaptureOverlayPanelConfiguration.styleMask,
            backing: .buffered,
            defer: false
        )
        CaptureOverlayPanelConfiguration.apply(to: self)
        setFrame(screen.frame, display: true)
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

final class CaptureOverlayView: NSView {
    let screen: NSScreen
    let snapshot: DisplaySnapshot?
    let windows: [CaptureWindow]
    let policy: CaptureSelectionPolicy

    var onSelection: ((CaptureSelection) -> Void)?
    var onCancel: (() -> Void)?

    private let dimmingView: CaptureDimmingView
    private var startPoint: CGPoint?
    private var currentPoint: CGPoint?
    private var hoveredWindow: CaptureWindow?
    private var lockedSelection: CaptureSelection?
    private var lockedLocalRect: CGRect?
    /// Once any display locks a selection, every overlay stops accepting new drags so a
    /// second editor can never be opened from another screen.
    private var interactionLocked = false
    /// Scroll-to-capture: the selection shows the live content instead of the snapshot.
    private var isLiveSelection = false
    private var accessoryView: NSView?
    private var trackingArea: NSTrackingArea?
    var hasLockedSelection: Bool { lockedSelection != nil }
    var currentLockedSelection: CaptureSelection? { lockedSelection }
    var dimBandFrames: [CGRect] { dimmingView.dimBandFrames }
    var visibleSelectionFrame: CGRect? {
        dimmingView.selectionFrame.map { CaptureDimmingView.flip($0, height: bounds.height) }
    }

    /// The picked area in Cocoa screen coordinates.
    var pictureScreenFrame: CGRect? {
        dimmingView.selectionFrame.map { $0.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY) }
    }

    init(screen: NSScreen, snapshot: DisplaySnapshot?, windows: [CaptureWindow], policy: CaptureSelectionPolicy) {
        self.screen = screen
        self.snapshot = snapshot
        self.windows = windows
        self.policy = policy
        let frame = CGRect(origin: .zero, size: screen.frame.size)
        dimmingView = CaptureDimmingView(frame: frame, contentsScale: ScreenCoordinateSpace.backingScale(for: screen))
        super.init(frame: frame)
        wantsLayer = true
        dimmingView.snapshotImage = snapshot?.image
        addSubview(dimmingView)
        refreshChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard !interactionLocked else { return }
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func cursorUpdate(with event: NSEvent) {
        if interactionLocked {
            super.cursorUpdate(with: event)
        } else {
            NSCursor.crosshair.set()
        }
    }

    /// Locks every overlay. The selected display shows its selection; the others keep a
    /// full dim and stop reacting to the mouse.
    func lock(selection: CaptureSelection?) {
        lockedSelection = selection
        lockedLocalRect = selection.map { localRect(for: $0.cocoaRect) }
        interactionLocked = true
        startPoint = nil
        currentPoint = nil
        hoveredWindow = nil
        window?.invalidateCursorRects(for: self)
        refreshChrome()
    }

    /// Called by the inline editor whenever the user resizes or moves the selection.
    func updateLockedSelection(localRect: CGRect) {
        guard interactionLocked, lockedSelection != nil else { return }
        lockedLocalRect = localRect.intersection(bounds).standardized
        refreshChrome()
    }

    func showScreenshotEditor(
        viewModel: ScreenshotPopupViewModel,
        settings: AppSettings,
        selection: CaptureSelection,
        onScrollCapture: (() -> Void)? = nil
    ) {
        installHostingView(
            CaptureScreenshotOverlaySurface(
                viewModel: viewModel,
                screenFrame: screen.frame,
                selectionFrame: selection.cocoaRect,
                onSelectionFrameChanged: { [weak self] localRect in
                    self?.updateLockedSelection(localRect: localRect)
                },
                onScrollCapture: onScrollCapture,
                onCancel: viewModel.handleEscape
            ).windowSurfacePreferences(settings)
        )
    }

    /// Hides the editor and cuts the frozen snapshot away inside `localRect` so the live
    /// content shows through; the border moves outside the region so captured frames
    /// never contain it.
    func enterScrollCaptureMode(localRect: CGRect) {
        lockedLocalRect = localRect.intersection(bounds).standardized
        isLiveSelection = true
        accessoryView?.isHidden = true
        refreshChrome()
    }

    func exitScrollCaptureMode() {
        isLiveSelection = false
        accessoryView?.isHidden = false
        refreshChrome()
    }

    var showsLiveSelection: Bool { isLiveSelection }

    func showRecordingOptions(
        settings: AppSettings,
        initialOptions: RecordingOptions,
        targetLabel: String,
        selection: CaptureSelection,
        onStart: @escaping (RecordingOptions) -> Void,
        onCancel: @escaping () -> Void
    ) {
        installHostingView(
            CaptureRecordingOverlaySurface(
                settings: settings,
                initialOptions: initialOptions,
                targetLabel: targetLabel,
                screenFrame: screen.frame,
                selectionFrame: selection.cocoaRect,
                onStart: onStart,
                onCancel: onCancel
            ).windowSurfacePreferences(settings)
        )
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        guard !interactionLocked else { return }
        updateHover(at: localPoint(for: event))
    }

    override func mouseExited(with event: NSEvent) {
        guard !interactionLocked else { return }
        if hoveredWindow != nil {
            hoveredWindow = nil
            refreshChrome()
        }
    }

    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseDown(with event: NSEvent) {
        guard !interactionLocked else { return }
        let point = localPoint(for: event)
        updateHover(at: point)
        startPoint = point
        currentPoint = point
        refreshChrome()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !interactionLocked else { return }
        currentPoint = localPoint(for: event)
        refreshChrome()
    }

    override func mouseUp(with event: NSEvent) {
        guard !interactionLocked else { return }
        currentPoint = localPoint(for: event)
        guard let displayID = ScreenCoordinateSpace.displayID(for: screen),
              let selection = CaptureSelectionResolver.resolve(
                startLocal: startPoint,
                endLocal: currentPoint ?? localPoint(for: event),
                hoveredWindow: hoveredWindow,
                screenFrame: screen.frame,
                displayID: displayID,
                policy: policy
              )
        else {
            resetInteraction(at: currentPoint ?? localPoint(for: event))
            return
        }
        onSelection?(selection)
    }

    private var activeRect: CGRect? {
        if interactionLocked {
            return lockedLocalRect
        }
        switch policy {
        case .displayOnly:
            return nil
        case .windowOnly:
            guard let frame = hoveredWindow?.frame else { return nil }
            return RegionCaptureGeometry.globalCocoaRectToLocalFlipped(frame, screenFrame: screen.frame).intersection(bounds)
        case .areaOnly:
            return visibleDragRect
        case .areaOrWindow, .any:
            if let selection = visibleDragRect {
                return selection
            }
            guard let frame = hoveredWindow?.frame else { return selectionRect }
            return RegionCaptureGeometry.globalCocoaRectToLocalFlipped(frame, screenFrame: screen.frame).intersection(bounds)
        }
    }

    private var selectionRect: CGRect? {
        guard let startPoint, let currentPoint else { return nil }
        return RegionCaptureGeometry.clampedSelectionRect(from: startPoint, to: currentPoint, bounds: bounds)
    }

    private var visibleDragRect: CGRect? {
        guard let selection = selectionRect,
              selection.width >= RegionCaptureGeometry.dragThreshold || selection.height >= RegionCaptureGeometry.dragThreshold
        else { return nil }
        return selection
    }

    /// Pushes the current selection into the layer-backed chrome. Cheap enough to call on
    /// every mouse event; nothing is rasterised.
    private func refreshChrome() {
        let selection = activeRect.flatMap { $0.isNull || $0.isEmpty ? nil : $0 }
        var label: String?
        if let selection, !interactionLocked {
            let scale = snapshot?.scale ?? ScreenCoordinateSpace.backingScale(for: screen)
            label = CaptureDimmingView.sizeLabel(for: selection, scale: scale)
        }
        dimmingView.update(
            selection: selection.map { CaptureDimmingView.flip($0, height: bounds.height) },
            borderWidth: interactionLocked ? 2.5 : 2,
            label: isLiveSelection ? nil : label,
            showsLiveContentInSelection: isLiveSelection
        )
    }

    private func localPoint(for event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    private func localRect(for cocoaRect: CGRect) -> CGRect {
        RegionCaptureGeometry.globalCocoaRectToLocalFlipped(cocoaRect, screenFrame: screen.frame)
            .intersection(bounds)
            .standardized
    }

    private func updateHover(at point: CGPoint) {
        guard startPoint == nil else { return }
        guard policy == .any || policy == .windowOnly || policy == .areaOrWindow else {
            if hoveredWindow != nil {
                hoveredWindow = nil
                refreshChrome()
            }
            return
        }
        let cocoa = RegionCaptureGeometry.localFlippedPointToGlobalCocoa(point, screenFrame: screen.frame)
        let previousHover = hoveredWindow
        hoveredWindow = windows.first { window in
            guard let frame = window.frame else { return false }
            return frame.contains(cocoa)
        }
        if previousHover != hoveredWindow {
            refreshChrome()
        }
    }

    func updateHoverFromGlobalMouseLocation(_ point: CGPoint) {
        guard !interactionLocked else { return }
        let local = RegionCaptureGeometry.globalCocoaPointToLocalFlipped(point, screenFrame: screen.frame)
        guard bounds.contains(local) else {
            if hoveredWindow != nil {
                hoveredWindow = nil
                refreshChrome()
            }
            return
        }
        updateHover(at: local)
    }

    private func resetInteraction(at point: CGPoint) {
        startPoint = nil
        currentPoint = nil
        hoveredWindow = nil
        updateHover(at: point)
        refreshChrome()
    }

    private func installHostingView<Content: View>(_ content: Content) {
        accessoryView?.removeFromSuperview()
        let hostingView = NSHostingView(rootView: content)
        hostingView.frame = bounds
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(hostingView)
        accessoryView = hostingView
    }
}
