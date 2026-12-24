import AppKit
import SwiftUI

/// Hosts the canvas in an `NSScrollView` sized for the current zoom. The render
/// scale is explicit: "Fit" and "Fit Width" are computed from the real clip size
/// (legacy scrollers deducted), magnifications are applied literally, and the
/// document is padded to the viewport only for centring, which never changes
/// the magnification. The scale actually laid out is reported back so zoom
/// steps and the Fit label follow what is on screen.
struct ZoomableAnnotationCanvas: NSViewRepresentable {
    @ObservedObject var viewModel: ScreenshotPopupViewModel

    func makeNSView(context: Context) -> ZoomableCanvasScrollView {
        ZoomableCanvasScrollView(viewModel: viewModel)
    }

    func updateNSView(_ view: ZoomableCanvasScrollView, context: Context) {
        view.apply(zoom: viewModel.zoom, imageSize: viewModel.visibleImageSize)
    }
}

final class ZoomableCanvasScrollView: NSScrollView {
    private let viewModel: ScreenshotPopupViewModel
    private let hosting: NSHostingView<AnnotationCanvasView>
    private let document = FlippedDocumentView()
    private var zoom: CanvasZoom = .fit
    private var imageSize: CGSize = .zero
    private var laidOut: (bounds: CGSize, zoom: CanvasZoom, image: CGSize)?
    /// The scale the document is currently laid out at (0 until the first layout).
    private(set) var renderScale: CGFloat = 0

    init(viewModel: ScreenshotPopupViewModel) {
        self.viewModel = viewModel
        hosting = NSHostingView(rootView: AnnotationCanvasView(viewModel: viewModel, renderScale: 1))
        super.init(frame: .zero)
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        drawsBackground = false
        hosting.autoresizingMask = [.width, .height]
        document.addSubview(hosting)
        documentView = document
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(zoom: CanvasZoom, imageSize: CGSize) {
        self.zoom = zoom
        self.imageSize = imageSize
        relayout()
    }

    override func layout() {
        super.layout()
        relayout()
    }

    /// The viewport the image can use for `zoom`, deducting legacy scrollers when
    /// the content will overflow that axis.
    static func availableSize(bounds: CGSize, zoom: CanvasZoom, imageSize: CGSize, legacyScrollerWidth: CGFloat) -> CGSize {
        var available = bounds
        guard legacyScrollerWidth > 0, imageSize.width > 0, imageSize.height > 0 else { return available }
        let first = zoom.scale(imageSize: imageSize, available: available)
        if imageSize.height * first > available.height + 0.5 { available.width = max(1, available.width - legacyScrollerWidth) }
        let second = zoom.scale(imageSize: imageSize, available: available)
        if imageSize.width * second > available.width + 0.5 { available.height = max(1, available.height - legacyScrollerWidth) }
        return available
    }

    private func relayout() {
        let full = bounds.size
        guard full.width > 0, full.height > 0, imageSize.width > 0, imageSize.height > 0 else { return }
        if let laidOut, laidOut.bounds == full, laidOut.zoom == zoom, laidOut.image == imageSize { return }
        let legacy = scrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let available = Self.availableSize(bounds: full, zoom: zoom, imageSize: imageSize, legacyScrollerWidth: legacy)
        let scale = zoom.scale(imageSize: imageSize, available: available)
        let content = zoom.contentSize(imageSize: imageSize, available: available)
        // Keep the point at the centre of the viewport where it was, in image terms.
        let visible = contentView.bounds
        let previous = document.frame.size
        let centre = previous.width > 0 && previous.height > 0
            ? CGPoint(x: visible.midX / previous.width, y: visible.midY / previous.height)
            : CGPoint(x: 0.5, y: 0)
        hosting.rootView = AnnotationCanvasView(viewModel: viewModel, renderScale: scale)
        document.frame = CGRect(origin: .zero, size: content)
        hosting.frame = document.bounds
        laidOut = (full, zoom, imageSize)
        renderScale = scale
        let clip = contentView.bounds.size
        let target = CGPoint(x: min(max(0, centre.x * content.width - clip.width / 2), max(0, content.width - clip.width)),
                             y: min(max(0, centre.y * content.height - clip.height / 2), max(0, content.height - clip.height)))
        contentView.scroll(to: target)
        reflectScrolledClipView(contentView)
        let viewModel = self.viewModel
        DispatchQueue.main.async { viewModel.reportDisplayedScale(scale) }
    }
}

/// A flipped document view so a tall image starts at its top, like a page.
final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}
