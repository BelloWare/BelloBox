#if DEBUG
import AppKit

final class E2EErrorBox {
    var message: String?
}

final class E2EScrollFinishedBox {
    var document: ScreenshotDocument?
    var error: String?
}

/// A borderless window with a scroll view over a tall document made of coloured bands,
/// each carrying its number and a ruler of ticks whose lengths vary row by row, so the
/// stitcher can only match frames at their true offset.
final class E2EScrollFixtureWindow: NSWindow {
    let bandColors: [NSColor]
    private let scrollView = NSScrollView()

    init(frame: CGRect, documentHeight: CGFloat, bandHeight: CGFloat) {
        let bandCount = Int((documentHeight / bandHeight).rounded(.up))
        bandColors = (0..<bandCount).map { index in
            NSColor(calibratedHue: CGFloat((index * 5) % 12) / 12, saturation: 0.75, brightness: 0.85, alpha: 1)
        }
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isOpaque = true
        backgroundColor = .white
        hasShadow = false
        isReleasedWhenClosed = false

        let document = E2EScrollFixtureDocumentView(
            frame: CGRect(x: 0, y: 0, width: frame.width, height: documentHeight),
            bandHeight: bandHeight,
            colors: bandColors
        )
        scrollView.frame = CGRect(origin: .zero, size: frame.size)
        scrollView.documentView = document
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalScrollElasticity = .none
        scrollView.drawsBackground = true
        let container = NSView(frame: CGRect(origin: .zero, size: frame.size))
        container.addSubview(scrollView)
        // A fixed bar over the bottom, like a status or input bar, which the stitcher
        // must keep only once at the end and see through for the content under it.
        let footer = E2ESolidColorView(
            color: NSColor(calibratedRed: 0.10, green: 0.10, blue: 0.12, alpha: 1),
            frame: CGRect(x: 0, y: 0, width: frame.width, height: Self.footerHeight)
        )
        container.addSubview(footer)
        contentView = container
        scroll(toTopOffset: 0)
        orderFrontRegardless()
        displayIfNeeded()
    }

    static let footerHeight: CGFloat = 36

    func scroll(toTopOffset offset: CGFloat) {
        let maximum = max(0, (scrollView.documentView?.frame.height ?? 0) - scrollView.contentView.bounds.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, offset), maximum)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        scrollView.displayIfNeeded()
        displayIfNeeded()
    }

    var topOffset: CGFloat { scrollView.contentView.bounds.origin.y }

    /// The window's content rendered to a bitmap at `scale`, the way the display would
    /// show it, so a capture engine can sample it without Screen Recording permission.
    func snapshotImage(scale: CGFloat) -> CGImage? {
        guard let view = contentView else { return nil }
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        guard let image = rep.cgImage else { return nil }
        let width = Int((bounds.width * scale).rounded()), height = Int((bounds.height * scale).rounded())
        guard image.width != width || image.height != height,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

final class E2EScrollFixtureDocumentView: NSView {
    private let bandHeight: CGFloat
    private let colors: [NSColor]

    init(frame: CGRect, bandHeight: CGFloat, colors: [NSColor]) {
        self.bandHeight = bandHeight
        self.colors = colors
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        for (index, color) in colors.enumerated() {
            let band = CGRect(x: 0, y: CGFloat(index) * bandHeight, width: bounds.width, height: bandHeight)
            color.setFill()
            band.fill()
            let label = "\(index + 1)" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 44, weight: .bold),
                .foregroundColor: NSColor.black.withAlphaComponent(0.55),
            ]
            let size = label.size(withAttributes: attributes)
            label.draw(at: CGPoint(x: band.midX - size.width / 2, y: band.midY - size.height / 2), withAttributes: attributes)
        }
        NSColor.black.withAlphaComponent(0.35).setFill()
        var y: CGFloat = 0
        var row = 0
        while y < bounds.height {
            let width = 14 + CGFloat((row * 7) % 11) * 6
            CGRect(x: 6, y: y, width: width, height: 1).fill()
            y += 8
            row += 1
        }
    }
}

final class E2ESnapshotPhaseBox {
    var windowCountWhenSnapshotsCompleted: Int?
    var snapshotCountWhenCompleted: Int?
}

final class E2ESolidColorView: NSView {
    private let color: NSColor

    init(color: NSColor, frame frameRect: NSRect) {
        self.color = color
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = color.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        bounds.fill()
    }
}

final class E2ERecordingPulseView: NSView {
    private var timer: Timer?
    private var tick = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            guard let self else { return }
            tick += 1
            needsDisplay = true
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        timer?.invalidate()
    }

    override func draw(_ dirtyRect: NSRect) {
        let palette: [NSColor] = [.systemOrange, .systemBlue, .systemGreen, .systemPink]
        palette[tick % palette.count].setFill()
        bounds.fill()

        NSColor.white.withAlphaComponent(0.9).setStroke()
        let inset = CGFloat(8 + (tick % 6) * 3)
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset))
        ring.lineWidth = 6
        ring.stroke()
    }
}
#endif
