import SwiftUI

struct AnnotationCanvasView: View {
    @ObservedObject var viewModel: ScreenshotPopupViewModel
    /// When set, dragging the canvas in Select mode moves the whole capture selection.
    var selectionMoveHandler: SelectionMoveGestureHandler? = nil
    /// View points per image pixel when the host decides the magnification (the
    /// zoomable popup). nil fits the image into the view, as the overlays do.
    var renderScale: CGFloat? = nil

    @State private var isMovingSelection = false
    @State private var isErasing = false
    @State private var isMovingAnnotation = false
    @State private var isResizing = false
    /// The current press only ended a label; it does not draw.
    @State private var finishedLabel = false
    @State private var dragStart: CGPoint?
    @State private var dragCurrent: CGPoint?
    @State private var freehandPoints: [CGPoint] = []
    @State private var committedTextDragID: UUID?
    @State private var committedTextDragStartOrigin: CGPoint?
    @State private var editingTextDragStartOrigin: CGPoint?
    /// Pointer location in view points while it hovers the canvas (eraser footprint).
    @State private var hoverLocation: CGPoint?

    var body: some View {
        GeometryReader { geometry in
            let image = viewModel.basePreviewImage()
            let imageSize = viewModel.visibleImageSize
            let viewport = renderScale.map { ImageViewport(imageSize: imageSize, viewSize: geometry.size, scale: $0) }
                ?? ImageViewport(imageSize: imageSize, viewSize: geometry.size)

            ZStack(alignment: .topLeading) {
                BoxTheme.well
                ScreenshotBaseImageView(image: image, displayScale: viewport.scale)
                    .frame(width: viewport.fittedImageRect.width, height: viewport.fittedImageRect.height)
                    .position(x: viewport.fittedImageRect.midX, y: viewport.fittedImageRect.midY)
                    .allowsHitTesting(false)

                if viewModel.ocrPanel.showTextRegions, let result = viewModel.document.activeOCRResult {
                    OCRTextRegionsOverlayView(regions: result.regions, viewport: viewport)
                }

                AnnotationDrawingView(
                    annotations: viewModel.visibleAnnotations + draftAnnotations,
                    imageSize: imageSize
                )
                .frame(width: viewport.fittedImageRect.width, height: viewport.fittedImageRect.height)
                .position(x: viewport.fittedImageRect.midX, y: viewport.fittedImageRect.midY)
                .allowsHitTesting(false)
                cropPreview(viewport: viewport)
                eraserFootprint(viewport: viewport)
                selectedOutline(viewport: viewport)
                draggableTextAnnotationLayer(viewport: viewport)
                resizeHandles(viewport: viewport, geometry: geometry)
                inlineTextEditor(viewport: viewport)
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(viewport: viewport, geometry: geometry))
            .onContinuousHover { phase in
                switch phase {
                case let .active(location): hoverLocation = location
                case .ended: hoverLocation = nil
                }
            }
        }
    }

    /// The in-progress shape uses the same style and renderer as its committed form.
    private var draftAnnotations: [ScreenshotAnnotation] {
        guard let start = dragStart, var end = dragCurrent else { return [] }
        if NSEvent.modifierFlags.contains(.shift) { end = constrained(end, from: start) }
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        let kind: AnnotationKind
        let style: AnnotationStyle
        switch viewModel.activeTool {
        case .pen:
            kind = .freehand(points: freehandPoints)
            style = viewModel.style
        case .arrow:
            kind = .arrow(start: start, end: end)
            style = viewModel.style
        case .rectangle:
            kind = .rectangle(rect)
            style = viewModel.style
        case .highlight:
            kind = .highlight(rect)
            style = viewModel.highlightStyle
        case .step:
            kind = .step(end)
            style = viewModel.style
        case .blur:
            kind = .blur(rect)
            style = viewModel.maskStyle
        default:
            return []
        }
        return [ScreenshotAnnotation(kind: kind, style: style)]
    }

    /// The brush outline follows the pointer while the eraser is active, sized to the
    /// brush in image pixels at the current zoom, so the user sees exactly what a pass
    /// will remove.
    @ViewBuilder
    private func eraserFootprint(viewport: ImageViewport) -> some View {
        if viewModel.activeTool == .eraser, viewModel.editingTextAnnotationID == nil,
           let center = dragCurrent.map(viewport.imagePointToViewPoint) ?? hoverLocation {
            let diameter = max(4, viewModel.eraserWidth * viewport.scale)
            Circle()
                .strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
                .background(Circle().strokeBorder(BoxTheme.accent, lineWidth: 3).opacity(0.85))
                .background(Circle().fill(BoxTheme.accent.opacity(isErasing ? 0.22 : 0.10)))
                .frame(width: diameter, height: diameter)
                .position(center)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// ⇧ keeps boxes square and lines level, upright or diagonal.
    private func constrained(_ point: CGPoint, from start: CGPoint) -> CGPoint {
        let size = viewModel.visibleImageSize
        let result: CGPoint
        switch viewModel.activeTool {
        case .arrow: result = AnnotationResize.snapped(point, from: start)
        case .rectangle, .highlight, .blur, .crop: result = AnnotationResize.squared(point, from: start)
        default: return point
        }
        guard result.x < 0 || result.y < 0 || result.x > size.width || result.y > size.height else { return result }
        // Shorten the whole step at the edge of the picture, so the shape stays exact.
        let dx = result.x - start.x, dy = result.y - start.y
        let fit = min(1, dx > 0 ? (size.width - start.x) / dx : dx < 0 ? start.x / -dx : 1,
                      dy > 0 ? (size.height - start.y) / dy : dy < 0 ? start.y / -dy : 1)
        return CGPoint(x: start.x + dx * fit, y: start.y + dy * fit)
    }

    @ViewBuilder
    private func resizeHandles(viewport: ImageViewport, geometry: GeometryProxy) -> some View {
        if !isMovingAnnotation, dragStart == nil {
            ForEach(viewModel.visibleAnnotationHandles, id: \.handle) { item in
                DrawingHandleView(handle: item.handle)
                    .position(viewport.imagePointToViewPoint(item.point))
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            if !isResizing {
                                isResizing = true
                                viewModel.beginMovingSelectedAnnotation()
                            }
                            let point = viewport.viewPointToImagePoint(Self.localPoint(value.location, origin: geometry.frame(in: .global).origin))
                            viewModel.resizeSelectedAnnotation(item.handle, toVisiblePoint: point, constrained: NSEvent.modifierFlags.contains(.shift))
                        }
                        .onEnded { _ in
                            isResizing = false
                            viewModel.endMovingSelectedAnnotation()
                        })
            }
        }
    }

    @ViewBuilder
    private func selectedOutline(viewport: ImageViewport) -> some View {
        // Grab points already mark a box or an arrow; the frame is for what has none.
        if viewModel.visibleAnnotationHandles.isEmpty, let frame = viewModel.visibleSelectedAnnotationFrame {
            let rect = viewport.imageRectToViewRect(frame).insetBy(dx: -3, dy: -3)
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(BoxTheme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func draggableTextAnnotationLayer(viewport: ImageViewport) -> some View {
        if viewModel.activeTool == .select || viewModel.activeTool == .text {
            ForEach(viewModel.visibleTextAnnotationFrames) { annotation in
                let viewFrame = viewport.imageRectToViewRect(annotation.frame)
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(BoxTheme.accent.opacity(committedTextDragID == annotation.id ? 0.95 : viewModel.activeTool == .text ? 0.42 : 0), lineWidth: 1.5)
                    )
                    .frame(width: max(viewFrame.width, 24) + 6, height: max(viewFrame.height, 18) + 4)
                    .contentShape(Rectangle())
                    .onTapGesture(count: viewModel.activeTool == .text ? 1 : 2) { viewModel.editTextAnnotation(id: annotation.id) }
                    .gesture(committedTextDragGesture(annotation: annotation, viewport: viewport))
                    .simultaneousGesture(TapGesture().onEnded { viewModel.selectAnnotation(id: annotation.id) })
                    .contextMenu {
                        // Whole-object removal stays available here; the eraser only takes parts.
                        Button("Edit Label") { viewModel.editTextAnnotation(id: annotation.id) }
                        Button("Delete Label", role: .destructive) { viewModel.removeAnnotation(id: annotation.id) }
                    }
                    .help("\(viewModel.activeTool == .text ? "Click" : "Double-click") to edit, drag to move. Right-click to delete the whole label; the eraser removes parts.")
                    // Last: `position` fills the canvas, and everything above it would too.
                    .position(x: viewFrame.midX, y: viewFrame.midY)
            }
        }
    }

    private func committedTextDragGesture(annotation: VisibleTextAnnotationFrame, viewport: ImageViewport) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if committedTextDragID != annotation.id {
                    committedTextDragID = annotation.id
                    committedTextDragStartOrigin = annotation.origin
                    viewModel.selectAnnotation(id: annotation.id)
                    viewModel.beginMovingTextAnnotation(id: annotation.id)
                }
                let start = committedTextDragStartOrigin ?? annotation.origin
                let delta = viewport.viewTranslationToImageTranslation(value.translation)
                viewModel.moveTextAnnotation(
                    id: annotation.id,
                    toVisibleOrigin: CGPoint(x: start.x + delta.width, y: start.y + delta.height)
                )
            }
            .onEnded { _ in
                viewModel.endMovingTextAnnotation(id: annotation.id)
                committedTextDragID = nil
                committedTextDragStartOrigin = nil
            }
    }

    @ViewBuilder
    private func cropPreview(viewport: ImageViewport) -> some View {
        if viewModel.activeTool == .crop, let rect = previewRect(viewport: viewport) {
            Rectangle()
                .stroke(BoxTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
        }
    }

    private func dragGesture(viewport: ImageViewport, geometry: GeometryProxy) -> some Gesture {
        // Global coordinates keep `translation` stable while the canvas itself moves
        // during a selection drag; local points are derived from the canvas origin.
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                // A press outside the label finishes it, as in any drawing app.
                if viewModel.isEditingText {
                    finishedLabel = true
                    viewModel.endTextEditing()
                }
                if finishedLabel { return }
                if isMovingAnnotation {
                    viewModel.moveSelectedAnnotation(by: viewport.viewTranslationToImageTranslation(value.translation))
                    return
                }
                if viewModel.activeTool == .select, !isMovingSelection, dragStart == nil {
                    // A drawing under the pointer is picked and moved; anything else stays as it was.
                    let origin = geometry.frame(in: .global).origin
                    let start = viewport.viewPointToImagePoint(Self.localPoint(value.startLocation, origin: origin))
                    if viewModel.selectAnnotation(atVisiblePoint: start, tolerance: 6 / max(viewport.scale, 0.01)) {
                        isMovingAnnotation = true
                        viewModel.beginMovingSelectedAnnotation()
                        return
                    }
                }
                if viewModel.activeTool == .select, let handler = selectionMoveHandler {
                    if !isMovingSelection {
                        isMovingSelection = true
                        handler.onBegin()
                    }
                    handler.onChange(value.translation)
                    return
                }
                let origin = geometry.frame(in: .global).origin
                let point = viewport.viewPointToImagePoint(Self.localPoint(value.location, origin: origin))
                if viewModel.activeTool == .eraser {
                    // Continuous erasing: every pointer move extends the same gesture,
                    // which records one undo step in total.
                    if !isErasing {
                        isErasing = true
                        viewModel.beginErasing()
                        viewModel.erase(toVisiblePoint: viewport.viewPointToImagePoint(Self.localPoint(value.startLocation, origin: origin)))
                    }
                    dragCurrent = point
                    viewModel.erase(toVisiblePoint: point)
                    return
                }
                if dragStart == nil {
                    if viewModel.activeTool != .select { viewModel.letGoOfSelection() }
                    dragStart = viewport.viewPointToImagePoint(Self.localPoint(value.startLocation, origin: origin))
                    freehandPoints = [dragStart ?? point]
                }
                dragCurrent = point
                if viewModel.activeTool == .pen {
                    if freehandPoints.last != point { freehandPoints.append(point) }
                }
            }
            .onEnded { value in
                if isMovingAnnotation {
                    isMovingAnnotation = false
                    viewModel.endMovingSelectedAnnotation()
                    resetDrag()
                    return
                }
                if isMovingSelection {
                    isMovingSelection = false
                    selectionMoveHandler?.onEnd()
                    resetDrag()
                    return
                }
                if finishedLabel {
                    finishedLabel = false
                    resetDrag()
                    return
                }
                let origin = geometry.frame(in: .global).origin
                let end = viewport.viewPointToImagePoint(Self.localPoint(value.location, origin: origin))
                if isErasing {
                    // The mouse-up location is the last point of the pass, like the pen's.
                    isErasing = false
                    viewModel.erase(toVisiblePoint: end)
                    viewModel.endErasing()
                    resetDrag()
                    return
                }
                guard let start = dragStart else { resetDrag(); return }
                if viewModel.activeTool == .pen, freehandPoints.last != end { freehandPoints.append(end) }
                commit(start: start, end: end)
                resetDrag()
            }
    }

    private static func localPoint(_ point: CGPoint, origin: CGPoint) -> CGPoint {
        CGPoint(x: point.x - origin.x, y: point.y - origin.y)
    }

    private func commit(start: CGPoint, end: CGPoint) {
        if viewModel.activeTool == .text || viewModel.activeTool == .step {
            viewModel.handleCanvasTap(visiblePoint: end)
            return
        }
        let end = NSEvent.modifierFlags.contains(.shift) ? constrained(end, from: start) : end
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(start.x - end.x),
            height: abs(start.y - end.y)
        )
        guard viewModel.activeTool == .pen || rect.width >= 3 || rect.height >= 3 else { return }

        switch viewModel.activeTool {
        case .pen:
            guard !freehandPoints.isEmpty else { return }
            viewModel.addVisibleAnnotation(.freehand(points: freehandPoints))
        case .arrow:
            viewModel.addVisibleAnnotation(.arrow(start: start, end: end))
        case .rectangle:
            viewModel.addVisibleAnnotation(.rectangle(rect))
        case .highlight:
            viewModel.addVisibleAnnotation(.highlight(rect))
        case .crop:
            viewModel.applyVisibleCrop(rect)
        case .blur:
            viewModel.addVisibleAnnotation(.blur(rect))
        default:
            break
        }
    }

    private func previewRect(viewport: ImageViewport) -> CGRect? {
        guard let dragStart, let dragCurrent else { return nil }
        let end = NSEvent.modifierFlags.contains(.shift) ? constrained(dragCurrent, from: dragStart) : dragCurrent
        let a = viewport.imagePointToViewPoint(dragStart)
        let b = viewport.imagePointToViewPoint(end)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    private func resetDrag() {
        dragStart = nil
        dragCurrent = nil
        freehandPoints = []
    }

    @ViewBuilder
    private func inlineTextEditor(viewport: ImageViewport) -> some View {
        if let frame = viewModel.visibleTextFrameForEditingAnnotation() {
            let viewFrame = viewport.imageRectToViewRect(frame)
            let fieldWidth = max(viewFrame.width, 30)
            let fieldHeight = max(viewFrame.height, 12)
            ZStack(alignment: .topLeading) {
                InlineAnnotationTextField(
                    text: Binding(
                        get: { viewModel.textForEditingAnnotation() },
                        set: { viewModel.updateEditingText($0) }
                    ),
                    fontSize: viewModel.style.fontSize * viewport.fittedImageRect.width / max(viewport.imageSize.width, 1),
                    color: viewModel.style.labelPlate ? AnnotationRenderer.contrast(to: viewModel.style.strokeColor) : viewModel.style.strokeColor.nsColor,
                    onCommit: { viewModel.endTextEditing() }
                )
                .frame(width: fieldWidth, height: fieldHeight)
                .background {
                    let plate = AnnotationRenderer.platePadding(viewModel.style), scale = viewport.scale
                    RoundedRectangle(cornerRadius: 4)
                        .fill(viewModel.style.labelPlate ? Color(nsColor: viewModel.style.strokeColor.nsColor) : .clear)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(BoxTheme.accent, lineWidth: 1))
                        .padding(EdgeInsets(top: -max(2, plate.height * scale), leading: -max(4, plate.width * scale),
                                            bottom: -max(2, plate.height * scale), trailing: -4))
                }

                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(BoxTheme.accentFill))
                    .overlay(Circle().strokeBorder(.white.opacity(0.45), lineWidth: 1))
                    .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
                    .offset(x: -26, y: -20)
                    .contentShape(Circle())
                    .gesture(editingTextDragGesture(frame: frame, viewport: viewport))
            }
            .frame(width: fieldWidth, height: fieldHeight)
            .position(x: viewFrame.minX + fieldWidth / 2, y: viewFrame.minY + fieldHeight / 2)
        }
    }

    private func editingTextDragGesture(frame: CGRect, viewport: ImageViewport) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if editingTextDragStartOrigin == nil {
                    editingTextDragStartOrigin = frame.origin
                }
                let start = editingTextDragStartOrigin ?? frame.origin
                let delta = viewport.viewTranslationToImageTranslation(value.translation)
                viewModel.moveEditingText(
                    toVisibleOrigin: CGPoint(x: start.x + delta.width, y: start.y + delta.height)
                )
            }
            .onEnded { _ in
                editingTextDragStartOrigin = nil
            }
    }
}

/// The captured pixels, drawn on demand instead of handed to a layer as one huge
/// texture: a tall scrolling capture can exceed what the GPU accepts as a single
/// image, which would leave the canvas blank. AppKit tiles large layer-backed views
/// and asks only for the visible rectangles, and heavy downscaling goes through a
/// cached intermediate so redraws stay cheap.
struct ScreenshotBaseImageView: NSViewRepresentable {
    var image: CGImage
    /// View points per image pixel, so the view can pick a display copy.
    var displayScale: CGFloat

    func makeNSView(context: Context) -> ScreenshotBaseImageNSView {
        let view = ScreenshotBaseImageNSView()
        view.wantsLayer = true
        view.update(image: image, displayScale: displayScale)
        return view
    }

    func updateNSView(_ view: ScreenshotBaseImageNSView, context: Context) {
        view.update(image: image, displayScale: displayScale)
    }
}

final class ScreenshotBaseImageNSView: NSView {
    private var image: CGImage?
    private var displayImage: CGImage?
    private var displayScale: CGFloat = 1
    /// Downscaled copies live in halving steps; a copy is reused across zoom levels
    /// down to half its own resolution.
    private var displayImageStep = 0
    private var displayImageSource: CGImage?

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(image: CGImage, displayScale: CGFloat) {
        let changed = self.image !== image || Self.step(for: displayScale) != displayImageStep || displayImageSource !== image
        self.image = image
        self.displayScale = displayScale
        guard changed else { return }
        displayImageStep = Self.step(for: displayScale)
        displayImageSource = image
        displayImage = Self.displayCopy(of: image, step: displayImageStep)
        needsDisplay = true
    }

    /// 0 draws the original; each step halves the resolution. Only used when the image
    /// is shown at less than half size, so a magnified image is always the original.
    static func step(for displayScale: CGFloat) -> Int {
        guard displayScale > 0, displayScale < 0.5 else { return 0 }
        var step = 0
        var scale = displayScale
        while scale < 0.5, step < 8 {
            scale *= 2
            step += 1
        }
        return step
    }

    /// The bitmap for `step`, bounded so it never exceeds the original and is at
    /// least twice the display size.
    static func displayCopy(of image: CGImage, step: Int) -> CGImage? {
        guard step > 0 else { return nil }
        let factor = CGFloat(1 << step)
        let width = max(1, Int((CGFloat(image.width) / factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) / factor).rounded()))
        guard width < image.width || height < image.height,
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let source = displayImage ?? image else { return }
        context.saveGState()
        context.clip(to: dirtyRect)
        context.interpolationQuality = displayScale >= 1 ? .none : .high
        context.draw(source, in: bounds)
        context.restoreGState()
    }
}

/// A transparent AppKit drawing surface shares Core Graphics rendering with PNG export.
/// Only the annotation layer is redrawn during a gesture, even for a tall scroll capture.
struct AnnotationDrawingView: NSViewRepresentable {
    var annotations: [ScreenshotAnnotation]
    var imageSize: CGSize

    func makeNSView(context: Context) -> AnnotationDrawingNSView {
        let view = AnnotationDrawingNSView()
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: AnnotationDrawingNSView, context: Context) {
        view.annotations = annotations
        view.imageSize = imageSize
        view.needsDisplay = true
    }
}

final class AnnotationDrawingNSView: NSView {
    var annotations: [ScreenshotAnnotation] = []
    var imageSize: CGSize = .zero

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard imageSize.width > 0, imageSize.height > 0,
              let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clear(dirtyRect)
        context.clip(to: dirtyRect)
        context.scaleBy(x: bounds.width / imageSize.width, y: bounds.height / imageSize.height)
        AnnotationRenderer.drawAnnotations(annotations, in: context, imageHeight: imageSize.height)
    }
}

/// Lets the capture overlay move the whole selection when the user drags the canvas in
/// Select mode. Translations are reported in the canvas's point coordinate space.
struct SelectionMoveGestureHandler {
    var onBegin: () -> Void
    var onChange: (CGSize) -> Void
    var onEnd: () -> Void
}

private struct InlineAnnotationTextField: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat
    var color: NSColor
    var onCommit: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        // The label is typed where and how it will be painted: same font, colour and wrapping.
        field.cell = LabelFieldCell(textCell: text)
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.font = .systemFont(ofSize: max(1, fontSize), weight: .semibold)
        field.textColor = color
        field.focusRingType = .none
        field.setAccessibilityLabel("Label text")
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        let font = NSFont.systemFont(ofSize: max(1, fontSize), weight: .semibold)
        if nsView.font != font { nsView.font = font }
        if nsView.textColor != color {
            nsView.textColor = color
            (nsView.currentEditor() as? NSTextView)?.insertionPointColor = color
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onCommit: onCommit)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        @Binding var text: String
        var onCommit: () -> Void

        init(text: Binding<String>, onCommit: @escaping () -> Void) {
            _text = text
            self.onCommit = onCommit
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text = field.stringValue
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            onCommit()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // Return and Escape both leave the label with its words; ⌘Z takes it away.
            guard commandSelector == #selector(NSResponder.insertNewline(_:))
                || commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            // ⇧Return starts a new line, as ⌥Return does by itself.
            if commandSelector == #selector(NSResponder.insertNewline(_:)), NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            text = control.stringValue
            onCommit()
            return true
        }
    }
}

/// Wraps like the finished label and starts at the very edge, so the words don't jump when
/// typing ends.
private final class LabelFieldCell: NSTextFieldCell {
    override init(textCell string: String) {
        super.init(textCell: string)
        wraps = true
        isScrollable = false
        usesSingleLineMode = false
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// AppKit insets the text of a field by two points on each side.
    override func drawingRect(forBounds rect: NSRect) -> NSRect { rect.insetBy(dx: -2, dy: 0) }

    override func setUpFieldEditorAttributes(_ editor: NSText) -> NSText {
        let editor = super.setUpFieldEditorAttributes(editor)
        (editor as? NSTextView)?.insertionPointColor = textColor ?? .labelColor
        return editor
    }
}

private struct DrawingHandleView: View {
    var handle: AnnotationHandle

    var body: some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().strokeBorder(BoxTheme.accent, lineWidth: 1.5))
            .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
            .frame(width: 9, height: 9)
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
            .onHover { inside in (inside ? cursor : NSCursor.arrow).set() }
            .accessibilityHidden(true)
    }

    private var cursor: NSCursor {
        switch handle {
        case .start, .end: return .crosshair
        case let .edge(edge) where edge.isCorner: return .crosshair
        case let .edge(edge): return edge.movesLeftEdge || edge.movesRightEdge ? .resizeLeftRight : .resizeUpDown
        }
    }
}
