import AppKit

/// Screenshots kept in front of everything else, to look at while working in another app.
/// They live until closed and are never written to disk.
@MainActor
final class PinnedScreenshots {
    static let shared = PinnedScreenshots()
    private(set) var panels: [PinnedScreenshotPanel] = []

    /// `frame` is where the picture was on the screen; without one it goes to the middle of `near`.
    @discardableResult
    func pin(_ image: CGImage, scale: CGFloat, name: String, frame: CGRect?, near: NSScreen? = nil, edit: (() -> Void)?) -> PinnedScreenshotPanel {
        let panel = PinnedScreenshotPanel(image: image, scale: scale, name: name)
        let size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let screen = frame.flatMap { frame in ScreenCoordinateSpace.displayForCocoaRect(frame) }
            ?? near ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? CGRect(origin: .zero, size: size)
        let fit = min(1, visible.width * 0.9 / size.width, visible.height * 0.9 / size.height)
        let fitted = CGSize(width: size.width * fit, height: size.height * fit)
        // Two pins in the middle stay apart.
        let step = CGFloat(panels.count % 6) * 24
        let origin = frame.map(\.origin) ?? CGPoint(x: visible.midX - fitted.width / 2 + step, y: visible.midY - fitted.height / 2 - step)
        panel.show(CGRect(origin: origin, size: fitted), in: visible)
        panel.edit = edit
        panel.onClose = { [weak self, weak panel] in self?.panels.removeAll { $0 === panel } }
        panel.closeAll = { [weak self] in self?.closeAll() }
        panels.append(panel)
        return panel
    }

    func closeAll() {
        for panel in panels { panel.close() }
    }
}

@MainActor
final class PinnedScreenshotPanel: NSPanel {
    let image: CGImage
    let imageScale: CGFloat
    let imageName: String
    var edit: (() -> Void)?
    var onClose: (() -> Void)?
    var closeAll: (() -> Void)?
    private static let shortestSide: CGFloat = 40

    init(image: CGImage, scale: CGFloat, name: String) {
        self.image = image
        imageScale = scale
        imageName = name
        super.init(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        animationBehavior = .none
        title = "Pinned Screenshot"
        contentView = PinnedScreenshotView(panel: self)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func show(_ frame: CGRect, in visible: CGRect) {
        var frame = frame
        // Some of it stays reachable, wherever the picture came from.
        frame.origin.x = min(max(frame.minX, visible.minX - frame.width + 80), visible.maxX - 80)
        frame.origin.y = min(max(frame.minY, visible.minY - frame.height + 80), max(visible.maxY - frame.height, visible.minY - frame.height + 80))
        setFrame(frame, display: true)
        orderFrontRegardless()
    }

    override func close() {
        guard isVisible else { return }
        super.close()
        onClose?()
        onClose = nil
    }

    var magnification: CGFloat { frame.width * imageScale / CGFloat(image.width) }

    /// Grows or shrinks around `anchor` (window points), by default the middle.
    func magnify(to value: CGFloat, anchor: CGPoint? = nil) {
        let natural = CGSize(width: CGFloat(image.width) / imageScale, height: CGFloat(image.height) / imageScale)
        let least = min(1, Self.shortestSide / min(natural.width, natural.height))
        let value = min(max(value, least), 4)
        let size = CGSize(width: natural.width * value, height: natural.height * value)
        let anchor = anchor ?? CGPoint(x: frame.width / 2, y: frame.height / 2)
        let unit = CGPoint(x: anchor.x / frame.width, y: anchor.y / frame.height)
        setFrame(CGRect(x: frame.minX + anchor.x - unit.x * size.width, y: frame.minY + anchor.y - unit.y * size.height, width: size.width, height: size.height), display: true)
        invalidateShadow()
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 else { return }
        let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 300 : event.scrollingDeltaY / 20
        magnify(to: magnification * exp(step), anchor: event.locationInWindow)
    }

    override func magnify(with event: NSEvent) {
        magnify(to: magnification * (1 + event.magnification), anchor: event.locationInWindow)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let plain = modifiers.isSubset(of: .shift), step: CGFloat = modifiers == .shift ? 10 : 1
        switch event.keyCode {
        case 53: close()
        case 123 where plain: setFrameOrigin(CGPoint(x: frame.minX - step, y: frame.minY))
        case 124 where plain: setFrameOrigin(CGPoint(x: frame.minX + step, y: frame.minY))
        case 125 where plain: setFrameOrigin(CGPoint(x: frame.minX, y: frame.minY - step))
        case 126 where plain: setFrameOrigin(CGPoint(x: frame.minX, y: frame.minY + step))
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers {
        case "w": close()
        case "c": copy(nil)
        case "s": save(nil)
        case "0": actualSize(nil)
        case "=", "+": magnify(to: magnification * 1.25)
        case "-": magnify(to: magnification / 1.25)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    @objc func copy(_ sender: Any?) {
        if (try? ImageExportService.copyToPasteboard(image, scale: imageScale)) == nil { NSSound.beep() }
    }

    @objc func save(_ sender: Any?) {
        ImageExportService.savePNG(image, scale: imageScale, suggestedName: imageName, in: self) { result in
            if case let .failure(error) = result, error as? ImageExportError != .saveCancelled { NSSound.beep() }
        }
    }

    @objc func editPicture(_ sender: Any?) {
        guard let edit else { return }
        close()
        edit()
    }

    @objc func actualSize(_ sender: Any?) { magnify(to: 1) }
    @objc func setOpacity(_ sender: NSMenuItem) { alphaValue = CGFloat(sender.tag) / 100 }
    @objc func closePin(_ sender: Any?) { close() }
    @objc func closeAllPins(_ sender: Any?) { closeAll?() }

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        @discardableResult func add(_ title: String, _ action: Selector, _ key: String = "", tag: Int = 0, to menu: NSMenu) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.tag = tag
            return item
        }
        add("Copy Image", #selector(copy(_:)), "c", to: menu)
        add("Save PNG…", #selector(save(_:)), "s", to: menu)
        if edit != nil { add("Edit", #selector(editPicture(_:)), to: menu) }
        menu.addItem(.separator())
        add("Actual Size", #selector(actualSize(_:)), "0", to: menu)
        let opacity = NSMenu()
        for percent in [100, 75, 50, 25] {
            add("\(percent)%", #selector(setOpacity(_:)), tag: percent, to: opacity).state = Int((alphaValue * 100).rounded()) == percent ? .on : .off
        }
        menu.addItem(withTitle: "Opacity", action: nil, keyEquivalent: "").submenu = opacity
        menu.addItem(.separator())
        add("Close", #selector(closePin(_:)), "w", to: menu)
        add("Close All Pinned Screenshots", #selector(closeAllPins(_:)), to: menu)
        return menu
    }
}

private final class PinnedScreenshotView: NSView {
    private unowned let panel: PinnedScreenshotPanel
    private let closeButton = NSButton()

    init(panel: PinnedScreenshotPanel) {
        self.panel = panel
        super.init(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.contents = Self.display(panel.image)
        layer?.contentsGravity = .resize
        layer?.minificationFilter = .trilinear
        layer?.borderWidth = 1
        toolTip = "Drag to move, scroll to resize, right-click for more"

        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .medium).applying(.init(paletteColors: [.white, NSColor(white: 0.12, alpha: 0.85)])))
        closeButton.isBordered = false
        closeButton.target = panel
        closeButton.action = #selector(PinnedScreenshotPanel.closePin(_:))
        closeButton.toolTip = "Close (esc)"
        closeButton.isHidden = true
        closeButton.frame = CGRect(x: 6, y: bounds.height - 28, width: 22, height: 22)
        closeButton.autoresizingMask = [.maxXMargin, .minYMargin]
        addSubview(closeButton)

        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Pinned screenshot")
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Close") { [weak panel] in panel?.close(); return true },
            NSAccessibilityCustomAction(name: "Copy Image") { [weak panel] in panel?.copy(nil); return true },
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// A layer's picture has to fit one texture; a tall scrolling capture does not.
    private static func display(_ image: CGImage) -> CGImage {
        let limit: CGFloat = 8192, longest = CGFloat(max(image.width, image.height))
        guard longest > limit else { return image }
        return (try? ImageExportService.resized(image, by: limit / longest)) ?? image
    }

    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { panel.contextMenu() }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { panel.editPicture(nil) } else { panel.makeKey(); super.mouseDown(with: event) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.borderColor = NSColor.separatorColor.cgColor }
    }
}
