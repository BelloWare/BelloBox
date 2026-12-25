import AppKit

/// Layer-hosting chrome shared by the capture overlays: an optional frozen display
/// snapshot, four dim bands around the active selection, the selection border and the
/// size label.
///
/// Everything here is a plain Core Animation layer. Moving the selection only changes a
/// few GPU-composited quads, which avoids re-rasterising a full-screen `draw(_:)` view on
/// every mouse event. The old drawing path flickered while dragging and could leave a
/// large Retina display without its dim layer at all.
final class CaptureDimmingView: NSView {
    static let dimColor = NSColor.black.withAlphaComponent(0.34)
    static let selectionColor = NSColor(calibratedRed: 0.95, green: 0.42, blue: 0.08, alpha: 1)
    static let labelHeight: CGFloat = 20

    /// The size badge shown next to a selection, in device pixels ("640 × 400").
    static func sizeLabel(for selection: CGRect, scale: CGFloat) -> String {
        "\(Int(selection.width * scale)) × \(Int(selection.height * scale))"
    }

    private let snapshotLayer = CALayer()
    private let snapshotMask = CAShapeLayer()
    private let dimLayers: [CALayer] = (0..<4).map { _ in CALayer() }
    private let borderLayer = CAShapeLayer()
    private let labelContainer = CALayer()
    private let labelLayer = CATextLayer()
    private let loupeLayer = CALayer()
    private let loupeImageLayer = CALayer()
    private let loupePixelLayer = CALayer()
    private let hintContainer = CALayer()
    private let hintLayer = CATextLayer()
    private let contentsScale: CGFloat
    /// Magnified image pixels per side of the loupe, and points per magnified pixel.
    static let loupePixels: CGFloat = 21
    static let loupePixelSize: CGFloat = 5
    static let loupeSide = loupePixels * loupePixelSize

    /// One quiet line about what can be done now, at the bottom of the display.
    var hint: String? { didSet { if hint != oldValue { layoutHint() } } }
    /// The pointer while an area is dragged out (this view's coordinates): the pixels around
    /// it are shown enlarged next to it. Only a frozen display has pixels to show.
    var loupePoint: CGPoint? { didSet { if loupePoint != oldValue { layoutLoupe() } } }

    /// The dim band frames in this view's coordinates (bottom-left origin).
    private(set) var dimBandFrames: [CGRect] = []
    /// The selection cut-out in this view's coordinates, or nil when everything is dimmed.
    private(set) var selectionFrame: CGRect?
    private var borderWidth: CGFloat = 2
    private var labelText: String?
    /// When set, the frozen snapshot is cut away inside the selection so the live
    /// content underneath shows through, and the border is drawn outside the selection
    /// so it never ends up in a captured frame.
    private(set) var showsLiveContentInSelection = false

#if DEBUG
    /// The four dim band layers, for tests that assert the dim is really attached.
    var debugDimLayers: [CALayer] { dimLayers }
    var debugSnapshotIsMasked: Bool { snapshotLayer.mask != nil }
#endif

    var snapshotImage: CGImage? {
        didSet {
            performWithoutAnimation {
                snapshotLayer.contents = snapshotImage
                loupeImageLayer.contents = snapshotImage
                snapshotLayer.isHidden = snapshotImage == nil
            }
        }
    }

    init(frame: CGRect, contentsScale: CGFloat) {
        self.contentsScale = max(contentsScale, 1)
        super.init(frame: frame)

        let root = CALayer()
        root.masksToBounds = true
        layer = root
        wantsLayer = true
        autoresizingMask = [.width, .height]

        snapshotLayer.contentsGravity = .resize
        snapshotLayer.contentsScale = self.contentsScale
        snapshotLayer.minificationFilter = .trilinear
        snapshotLayer.isHidden = true
        snapshotMask.fillRule = .evenOdd
        snapshotMask.contentsScale = self.contentsScale
        root.addSublayer(snapshotLayer)

        for dimLayer in dimLayers {
            dimLayer.backgroundColor = Self.dimColor.cgColor
            root.addSublayer(dimLayer)
        }

        borderLayer.fillColor = nil
        borderLayer.strokeColor = Self.selectionColor.cgColor
        borderLayer.lineWidth = borderWidth
        borderLayer.contentsScale = self.contentsScale
        borderLayer.isHidden = true
        root.addSublayer(borderLayer)

        labelContainer.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        labelContainer.cornerRadius = 4
        labelContainer.isHidden = true
        labelLayer.contentsScale = self.contentsScale
        labelLayer.alignmentMode = .center
        labelLayer.truncationMode = .end
        labelLayer.isWrapped = false
        labelContainer.addSublayer(labelLayer)
        root.addSublayer(labelContainer)

        loupeLayer.isHidden = true
        loupeLayer.bounds = CGRect(x: 0, y: 0, width: Self.loupeSide, height: Self.loupeSide)
        loupeLayer.shadowOpacity = 0.35
        loupeLayer.shadowRadius = 6
        loupeLayer.shadowOffset = CGSize(width: 0, height: -2)
        loupeLayer.shadowPath = CGPath(roundedRect: loupeLayer.bounds, cornerWidth: 10, cornerHeight: 10, transform: nil)
        loupeImageLayer.frame = loupeLayer.bounds
        loupeImageLayer.magnificationFilter = .nearest
        loupeImageLayer.contentsGravity = .resize
        loupeImageLayer.cornerRadius = 10
        loupeImageLayer.masksToBounds = true
        loupeImageLayer.borderWidth = 1.5
        loupeImageLayer.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        loupePixelLayer.frame = CGRect(x: (Self.loupeSide - Self.loupePixelSize) / 2 - 1, y: (Self.loupeSide - Self.loupePixelSize) / 2 - 1,
                                       width: Self.loupePixelSize + 2, height: Self.loupePixelSize + 2)
        loupePixelLayer.borderWidth = 1
        loupePixelLayer.borderColor = Self.selectionColor.cgColor
        loupeLayer.addSublayer(loupeImageLayer)
        loupeLayer.addSublayer(loupePixelLayer)
        root.addSublayer(loupeLayer)

        hintContainer.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        hintContainer.cornerRadius = 8
        hintContainer.isHidden = true
        hintLayer.contentsScale = self.contentsScale
        hintLayer.alignmentMode = .center
        hintContainer.addSublayer(hintLayer)
        root.addSublayer(hintContainer)

        applyGeometry()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { false }
    override var isOpaque: Bool { false }

    /// The chrome is purely decorative; mouse events belong to the overlay view behind it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyGeometry()
        layoutHint()
    }

    private func layoutHint() {
        performWithoutAnimation {
            guard let hint else { hintContainer.isHidden = true; return }
            let text = NSAttributedString(string: hint, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white])
            let size = text.size()
            let width = min(ceil(size.width) + 24, bounds.width - 24), height: CGFloat = 28
            hintContainer.isHidden = false
            hintContainer.frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: 96, width: width, height: height)
            hintLayer.string = text
            hintLayer.frame = CGRect(x: 0, y: (height - ceil(size.height)) / 2, width: width, height: ceil(size.height))
        }
    }

    private func layoutLoupe() {
        performWithoutAnimation {
            guard let loupePoint, let snapshotImage, bounds.width > 0, bounds.height > 0 else { loupeLayer.isHidden = true; return }
            let pixels = CGSize(width: snapshotImage.width, height: snapshotImage.height)
            // The pixel under the pointer, in the middle.
            let x = (loupePoint.x * pixels.width / bounds.width).rounded(.down) - (Self.loupePixels - 1) / 2
            let y = (loupePoint.y * pixels.height / bounds.height).rounded(.down) - (Self.loupePixels - 1) / 2
            loupeImageLayer.contentsRect = CGRect(x: x / pixels.width, y: y / pixels.height, width: Self.loupePixels / pixels.width, height: Self.loupePixels / pixels.height)
            loupeLayer.frame = Self.loupeFrame(for: loupePoint, in: bounds)
            loupeLayer.isHidden = false
        }
    }

    /// Below and to the right of the pointer, on the other side near an edge.
    static func loupeFrame(for point: CGPoint, in bounds: CGRect) -> CGRect {
        let gap: CGFloat = 18, side = loupeSide
        let x = point.x + gap + side <= bounds.maxX - 4 ? point.x + gap : point.x - gap - side
        let y = point.y - gap - side >= bounds.minY + 4 ? point.y - gap - side : point.y + gap
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// Converts between the flipped overlay coordinates (top-left origin) and this view's
    /// bottom-left origin. The conversion is its own inverse.
    static func flip(_ rect: CGRect, height: CGFloat) -> CGRect {
        let rect = rect.standardized
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    /// `selection` is expressed in this view's own (bottom-left origin) coordinates.
    func update(selection: CGRect?, borderWidth: CGFloat = 2, label: String? = nil, showsLiveContentInSelection: Bool = false) {
        var clipped = selection?.standardized.intersection(bounds)
        if let candidate = clipped, candidate.isNull || candidate.isEmpty {
            clipped = nil
        }
        selectionFrame = clipped
        self.borderWidth = borderWidth
        labelText = label
        self.showsLiveContentInSelection = showsLiveContentInSelection && clipped != nil
        applyGeometry()
    }

    private func applyGeometry() {
        performWithoutAnimation {
            snapshotLayer.frame = bounds
            let bands = CaptureOverlayDimGeometry.bands(bounds: bounds, selection: selectionFrame)
            dimBandFrames = bands
            for (dimLayer, band) in zip(dimLayers, bands) {
                dimLayer.frame = band
                dimLayer.isHidden = band.isEmpty
            }

            guard let selection = selectionFrame else {
                snapshotLayer.mask = nil
                borderLayer.isHidden = true
                labelContainer.isHidden = true
                return
            }
            if showsLiveContentInSelection {
                let path = CGMutablePath()
                path.addRect(bounds)
                path.addRect(selection)
                snapshotMask.frame = bounds
                snapshotMask.path = path
                snapshotLayer.mask = snapshotMask
            } else {
                snapshotLayer.mask = nil
            }
            borderLayer.isHidden = false
            borderLayer.frame = bounds
            borderLayer.lineWidth = borderWidth
            let borderRect = showsLiveContentInSelection
                ? selection.insetBy(dx: -borderWidth / 2, dy: -borderWidth / 2)
                : selection
            borderLayer.path = CGPath(rect: borderRect, transform: nil)
            layoutLabel(around: selection)
        }
    }

    private func layoutLabel(around selection: CGRect) {
        guard let text = labelText, !text.isEmpty else {
            labelContainer.isHidden = true
            return
        }
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let attributed = NSAttributedString(
            string: text,
            attributes: [.font: font, .foregroundColor: NSColor.white]
        )
        let textSize = attributed.size()
        let width = ceil(textSize.width) + 12
        let height = Self.labelHeight
        var origin = CGPoint(x: selection.minX + 8, y: selection.maxY + 4)
        if origin.y + height > bounds.maxY - 4 {
            origin.y = selection.maxY - height - 6
        }
        origin.x = min(max(origin.x, bounds.minX + 4), max(bounds.minX + 4, bounds.maxX - width - 4))

        labelContainer.isHidden = false
        labelContainer.frame = CGRect(x: origin.x, y: origin.y, width: width, height: height)
        labelLayer.string = attributed
        let textHeight = ceil(textSize.height)
        labelLayer.frame = CGRect(x: 0, y: (height - textHeight) / 2, width: width, height: textHeight)
    }

    private func performWithoutAnimation(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}
