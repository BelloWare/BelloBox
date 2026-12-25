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
    private var drag: CaptureDrag?
    /// What Return would pick again, in flipped local points.
    var lastArea: CGRect? { didSet { updateHint() } }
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
        drag = nil
        hoveredWindow = nil
        showsHint = false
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
        drag = CaptureDrag(at: areaPoint(for: event), bounds: bounds)
        updateModifiers(event.modifierFlags)
        refreshChrome()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !interactionLocked else { return }
        // Worked out first: areaPoint reads `drag`, which can't be read while it is being changed.
        let point = areaPoint(for: event)
        drag?.drag(to: point)
        updateModifiers(event.modifierFlags)
        refreshChrome()
    }

    /// ⇧ and ⌥ change the area at once, without waiting for the next move.
    func updateModifiers(_ flags: NSEvent.ModifierFlags) {
        guard var drag, !interactionLocked else { return }
        drag.isSquare = flags.contains(.shift)
        drag.isCentered = flags.contains(.option)
        guard drag != self.drag else { return }
        self.drag = drag
        refreshChrome()
    }

    /// The pointer, or the window edge right next to it; ⌘ lets go of edges.
    private func areaPoint(for event: NSEvent) -> CGPoint {
        let point = localPoint(for: event)
        guard !event.modifierFlags.contains(.command), drag?.isMoving != true else { return point }
        return CaptureSnapping.snapped(point, windows: windowFrames, bounds: bounds)
    }

    private lazy var windowFrames: [CGRect] = windows.compactMap(\.frame).map {
        RegionCaptureGeometry.globalCocoaRectToLocalFlipped($0, screenFrame: screen.frame)
    }

    /// While Space is held, the pointer moves the area instead of its corner.
    func setMovesArea(_ moves: Bool) { drag?.isMoving = moves }
    var isDragging: Bool { drag != nil }

    /// Picks an area as if it had been dragged out.
    func pick(area: CGRect) {
        guard !interactionLocked, let displayID = ScreenCoordinateSpace.displayID(for: screen) else { return }
        onSelection?(.area(CaptureArea(cocoaRect: RegionCaptureGeometry.localFlippedRectToGlobalCocoa(area, screenFrame: screen.frame), displayID: displayID)))
    }

    /// Shown on the display the pointer is on, until something is picked.
    var showsHint = false { didSet { if showsHint != oldValue { updateHint() } } }

    private func updateHint() {
        guard showsHint, !interactionLocked else { dimmingView.hint = nil; return }
        if visibleDragRect != nil {
            dimmingView.hint = "Hold Space to move   ⇧ square   ⌥ from the middle   ⌘ no snapping"
            return
        }
        var parts: [String]
        switch policy {
        case .any: parts = ["Drag an area", "Click a window or the desktop"]
        case .areaOrWindow: parts = ["Drag an area", "Click a window"]
        case .areaOnly: parts = ["Drag an area"]
        case .windowOnly: parts = ["Click a window"]
        case .displayOnly: parts = ["Click a display"]
        }
        if lastArea != nil { parts.append("Return for the last area") }
        dimmingView.hint = (parts + ["Esc to cancel"]).joined(separator: "   ·   ")
    }

    override func mouseUp(with event: NSEvent) {
        guard !interactionLocked else { return }
        let point = localPoint(for: event)
        let corner = areaPoint(for: event)
        drag?.drag(to: corner)
        updateModifiers(event.modifierFlags)
        let picked = drag?.rect ?? CGRect(origin: point, size: .zero)
        guard let displayID = ScreenCoordinateSpace.displayID(for: screen),
              let selection = CaptureSelectionResolver.resolve(
                startLocal: picked.origin,
                endLocal: CGPoint(x: picked.maxX, y: picked.maxY),
                hoveredWindow: hoveredWindow,
                screenFrame: screen.frame,
                displayID: displayID,
                policy: policy
              )
        else {
            resetInteraction(at: point)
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
        drag?.rect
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
        // The magnifier is for exact edges: only while an area is being dragged out.
        dimmingView.loupePoint = visibleDragRect == nil || interactionLocked ? nil : drag.map { CGPoint(x: $0.current.x, y: bounds.height - $0.current.y) }
        updateHint()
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
        guard drag == nil else { return }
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
        drag = nil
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
