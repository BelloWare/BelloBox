import SwiftUI

struct LLMOCRConfirmation: Identifiable, Equatable {
    let id = UUID()
    var document: ScreenshotDocument
    var options: OCROptions
    var approvedConfig: AIConfig
    var documentRevision: Int
    var image: CGImage
    var byteCount: Int
    var provider: ProviderKind
    var model: String
    var includesLocalHint: Bool
    var dimensions: CGSize

    static func == (lhs: LLMOCRConfirmation, rhs: LLMOCRConfirmation) -> Bool {
        // CGImage is not Equatable; SwiftUI only needs confirmation identity here.
        lhs.id == rhs.id
    }
}

struct VisibleTextAnnotationFrame: Identifiable, Equatable {
    var id: UUID
    /// Where the label is painted, its plate included.
    var frame: CGRect
    /// Where its words begin.
    var origin: CGPoint
}

private struct BasePreviewKey: Equatable {
    var imageWidth: Int
    var imageHeight: Int
    var cropRect: CGRect?
    var revision: Int
}

@MainActor
final class ScreenshotPopupViewModel: ObservableObject {
    @Published var document: ScreenshotDocument {
        didSet { statusMessage = nil }
    }
    @Published var activeTool: AnnotationTool = .select {
        didSet { if activeTool != oldValue, activeTool != .select, selectedAnnotationID != nil { selectedAnnotationID = nil } }
    }
    /// The drawing picked in Select mode: dragging or the arrow keys move it, Delete removes it.
    @Published private(set) var selectedAnnotationID: UUID?
    /// Set by whoever shows the editor: it knows where on the screen the picture is.
    var onPin: ((ScreenshotDocument, CGImage) -> Void)?
    private var draggedPNG: PNGEncoding?
    private var movedAnnotation: ScreenshotAnnotation?
    private var moveUndoPushed = false
    /// Arrow presses in a row, or one slider's changes, are one undo step until anything
    /// else changes the document.
    private var lastTweak: (id: UUID, kind: String, revision: Int)?
    @Published var style: AnnotationStyle = .default {
        didSet { updateEditingTextStyle() }
    }
    /// Style for new masks: an opaque fill plus a pattern. Never translucent.
    /// A `@Published` observer re-enters on every write, so it only writes back
    /// when normalization actually changes the value.
    @Published var maskStyle: AnnotationStyle = .redaction {
        didSet {
            let normalized = AnnotationStyle.mask(fill: maskStyle.maskFill, pattern: maskStyle.maskPattern)
            if maskStyle != normalized { maskStyle = normalized }
        }
    }
    @Published var highlightStyle: AnnotationStyle = .highlight
    /// Image pixels per point. Sizes are chosen in points, so a line or label looks the
    /// same whether the screenshot came from a Retina display or not.
    let pointScale: CGFloat
    /// Eraser brush diameter in image pixels, clamped to `eraserWidthRange`.
    @Published var eraserWidth: CGFloat = 24 {
        didSet {
            let clamped = Self.clampedEraserWidth(eraserWidth)
            if eraserWidth != clamped { eraserWidth = clamped }
        }
    }
    static let eraserWidthRange: ClosedRange<CGFloat> = 6...96
    static func clampedEraserWidth(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return 24 }
        return min(max(width, eraserWidthRange.lowerBound), eraserWidthRange.upperBound)
    }
    /// How the popup editor shows the image. Tall scrolling captures open fitted
    /// to the width so they read like the page they came from.
    @Published var zoom: CanvasZoom
    /// View points per image pixel as actually laid out by the canvas host, so
    /// zoom steps start from what is on screen and the Fit label stays current.
    @Published private(set) var displayedScale: CGFloat = 1
    @Published private(set) var showsCaptureNotes: Bool
    @Published var showsAllCaptureNotes = false
    @Published var ocrPanel = OCRPanelViewModel()
    @Published var errorMessage: String?
    @Published private(set) var statusMessage: String?
    @Published var llmConfirmation: LLMOCRConfirmation?
    @Published var editingTextAnnotationID: UUID?
    @Published var showDiscardCloseConfirmation = false

    let settings: AppSettings
    let macOCRService: OCRService
    private let makeLLMOCRService: (AIConfig) -> OCRService
    private let originalAnnotations: [ScreenshotAnnotation]
    private let originalCropRect: CGRect?
    /// Undo keeps at most 64 steps and about 64 MiB of snapshots (as the Rust
    /// editor does); each snapshot holds every annotation, so long pen strokes
    /// made an unbounded history grow quadratically. The oldest steps go first.
    static let undoStepLimit = 64
    static let undoHistoryByteLimit = 64 << 20
    private var undoStack: [ScreenshotDocument] = []
    private var redoStack: [ScreenshotDocument] = []
    private var ocrTask: Task<Void, Never>?
    private var ocrRunID: UUID?
    private var documentRevision = 0
    private var basePreviewRevision = 0
    private var cachedBasePreviewKey: BasePreviewKey?
    private var cachedBasePreview: CGImage?
    private var isClosed = false
    private(set) var wasDiscarded = false
    /// What the last copied or saved image showed.
    private var exported: (annotations: [ScreenshotAnnotation], cropRect: CGRect?)?
    private var movingTextAnnotationID: UUID?
    private var movingTextUndoPushed = false
    private let allowsSelectionAdjustment: Bool
    private var isAdjustingSelection = false
    private var selectionAdjustmentUndoPushed = false
    private var isErasing = false
    private var eraserUndoPushed = false
    private var eraserLastPoint: CGPoint?
    /// Index of the erasure stroke the current gesture is extending, per annotation.
    private var eraserStrokeIndices: [UUID: Int] = [:]

    var onClose: () -> Void = {}
    weak var hostWindow: NSWindow? {
        didSet { ocrPanel.hostWindow = hostWindow }
    }

    init(
        document: ScreenshotDocument,
        settings: AppSettings,
        macOCRService: OCRService = MacVisionOCRService(),
        llmOCRService: OCRService? = nil,
        llmOCRServiceFactory: ((AIConfig) -> OCRService)? = nil,
        allowsSelectionAdjustment: Bool = false
    ) {
        self.document = document
        self.settings = settings
        self.macOCRService = macOCRService
        self.allowsSelectionAdjustment = allowsSelectionAdjustment
        self.originalAnnotations = document.annotations
        self.originalCropRect = document.cropRect
        self.zoom = Self.initialZoom(for: document)
        self.showsCaptureNotes = !document.captureNotes.isEmpty
        let scale = document.scale.isFinite ? min(max(document.scale, 1), 4) : 1
        let memory = settings.annotationMemory
        pointScale = scale
        style = memory.style(scale: scale)
        highlightStyle = .highlight(memory.highlight)
        maskStyle = .mask(fill: memory.maskFill, pattern: memory.maskPattern)
        eraserWidth = Self.clampedEraserWidth(memory.eraserWidth * scale)
        if let llmOCRServiceFactory {
            self.makeLLMOCRService = llmOCRServiceFactory
        } else if let llmOCRService {
            self.makeLLMOCRService = { _ in llmOCRService }
        } else {
            self.makeLLMOCRService = { LLMOCRService(config: $0) }
        }
        ocrPanel.showTextRegions = settings.ocrShowTextRegions
        wireOCRPanel()
        syncOCRPanel()
        if settings.screenshotAutoCopy {
            copyRenderedImage()
        }
    }

    deinit {
        ocrTask?.cancel()
    }

    func basePreviewImage() -> CGImage {
        let key = BasePreviewKey(
            imageWidth: document.baseImage.width,
            imageHeight: document.baseImage.height,
            cropRect: document.cropRect,
            revision: basePreviewRevision
        )
        if cachedBasePreviewKey == key, let cachedBasePreview {
            return cachedBasePreview
        }
        let image: CGImage
        if let crop = document.cropRect?.integral,
           crop.width > 0,
           crop.height > 0,
           let cropped = document.baseImage.cropping(to: crop.intersection(CGRect(origin: .zero, size: document.imageSize)).integral) {
            image = cropped
        } else {
            image = document.baseImage
        }
        cachedBasePreviewKey = key
        cachedBasePreview = image
        return image
    }

    var visibleImageSize: CGSize {
        if let crop = document.cropRect {
            return CGSize(width: max(1, crop.width), height: max(1, crop.height))
        }
        return document.imageSize
    }

    var canResetCrop: Bool { document.cropRect != originalCropRect }

    func resetCrop() {
        guard canResetCrop else { return }
        endTextEditing()
        pushUndo()
        replaceCropRect(with: originalCropRect)
        markOCRStale()
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var hasImageEdits: Bool {
        document.annotations != originalAnnotations || document.cropRect != originalCropRect
    }
    /// Closing would lose something: drawn work that was neither copied nor saved
    /// since. Resizing the selection in the capture overlay is not work by itself.
    var hasUnsavedEdits: Bool {
        guard hasImageEdits else { return false }
        if let exported, exported.annotations == document.annotations, exported.cropRect == document.cropRect { return false }
        return allowsSelectionAdjustment ? document.annotations != originalAnnotations : true
    }
    /// Drawings are kept for a while after Copy & Finish too: Return is one key, and the
    /// copy cannot be edited further.
    var isWorthReopening: Bool { !wasDiscarded && hasImageEdits && (!allowsSelectionAdjustment || document.annotations != originalAnnotations) }
    var isEditingText: Bool { editingTextAnnotationID != nil }

    var visibleTextAnnotationFrames: [VisibleTextAnnotationFrame] {
        document.annotations.compactMap { annotation in
            guard annotation.id != editingTextAnnotationID,
                  case let .text(_, origin, _) = annotation.kind
            else { return nil }
            let rect = AnnotationRenderer.paintedRect(for: annotation)
            return VisibleTextAnnotationFrame(
                id: annotation.id,
                frame: CGRect(origin: shiftDocumentPointToVisible(rect.origin), size: rect.size),
                origin: shiftDocumentPointToVisible(origin)
            )
        }
    }

    var visibleAnnotations: [ScreenshotAnnotation] {
        let crop = document.cropRect
        return document.annotations.compactMap { annotation in
            guard annotation.id != editingTextAnnotationID else { return nil }
            guard let crop else { return annotation }
            return annotation.offset(dx: -crop.minX, dy: -crop.minY)
        }
    }

    @discardableResult
    func refreshBaseCapture(from replacement: ScreenshotDocument, expectedDocumentID: UUID) -> Bool {
        guard document.id == expectedDocumentID,
              document.annotations.isEmpty,
              document.cropRect == nil
        else { return false }

        document.baseImage = replacement.baseImage
        document.scale = replacement.scale
        document.source = replacement.source
        documentRevision += 1
        basePreviewRevision += 1
        markOCRStale()
        return true
    }

    func addVisibleAnnotation(_ kind: AnnotationKind) {
        let shifted = shiftVisibleKindToDocument(kind)
        var annotationStyle = style
        if case .highlight = shifted { annotationStyle = highlightStyle }
        if case .blur = shifted { annotationStyle = maskStyle }
        let annotation = ScreenshotAnnotation(kind: shifted, style: annotationStyle)
        addAnnotation(annotation)
        // What was just drawn can be adjusted at once, without changing tools.
        if activeTool != .select, !AnnotationResize.handles(for: annotation).isEmpty { selectedAnnotationID = annotation.id }
    }

    /// The next press draws something new.
    func letGoOfSelection() {
        if selectedAnnotationID != nil { selectedAnnotationID = nil }
    }

    func handleCanvasTap(visiblePoint: CGPoint) {
        switch activeTool {
        case .text:
            beginTextAnnotation(atVisiblePoint: visiblePoint)
        case .step:
            addVisibleAnnotation(.step(visiblePoint))
        case .eraser:
            beginErasing()
            erase(toVisiblePoint: visiblePoint)
            endErasing()
        default:
            break
        }
    }

    // MARK: - Eraser

    /// Starts one eraser gesture. The first change records a single undo step, so
    /// the whole drag reverts at once; nothing is recorded until something is touched.
    func beginErasing() {
        endTextEditing()
        isErasing = true
        eraserUndoPushed = false
        eraserLastPoint = nil
        eraserStrokeIndices = [:]
    }

    /// Extends the gesture to `point` (visible-image pixels). Every annotation under the
    /// brush pass gets an erasure stroke; the screenshot pixels are never changed, and
    /// annotations drawn later over the same area are unaffected.
    func erase(toVisiblePoint point: CGPoint) {
        guard isErasing else { beginErasing(); erase(toVisiblePoint: point); endErasing(); return }
        let end = shiftVisiblePointToDocument(point)
        let start = eraserLastPoint ?? end
        eraserLastPoint = end
        let radius = eraserWidth / 2
        var touched = false
        for index in document.annotations.indices {
            let annotation = document.annotations[index]
            guard annotation.id != editingTextAnnotationID,
                  AnnotationGeometry.brush(from: start, to: end, radius: radius, touches: annotation)
            else { continue }
            if !eraserUndoPushed {
                pushUndo()
                eraserUndoPushed = true
            } else {
                documentRevision += 1
            }
            touched = true
            var erasures = document.annotations[index].erasures
            if let strokeIndex = eraserStrokeIndices[annotation.id], strokeIndex < erasures.count,
               erasures[strokeIndex].points.last == start, erasures[strokeIndex].width == eraserWidth {
                erasures[strokeIndex].points.append(end)
            } else {
                erasures.append(EraserStroke(points: start == end ? [end] : [start, end], width: eraserWidth))
                eraserStrokeIndices[annotation.id] = erasures.count - 1
            }
            document.annotations[index].erasures = erasures
        }
        if touched { markOCRStale() }
    }

    /// Ends the gesture. Annotations keep their erasure history; nothing is ever
    /// removed on the eraser's behalf, so paint outside the brush always survives.
    func endErasing() {
        guard isErasing else { return }
        isErasing = false
        eraserLastPoint = nil
        eraserStrokeIndices = [:]
    }

    // MARK: - Moving and deleting a drawing

    /// Picks the topmost drawing at `point` (visible-image pixels); false when there is none.
    @discardableResult
    func selectAnnotation(atVisiblePoint point: CGPoint, tolerance: CGFloat) -> Bool {
        let point = shiftVisiblePointToDocument(point)
        let hit = document.annotations.last { AnnotationGeometry.brush(from: point, to: point, radius: tolerance, touches: $0)
            && !AnnotationGeometry.isCovered(point, by: $0.erasures) }
        selectAnnotation(id: hit?.id)
        return hit != nil
    }

    func selectAnnotation(id: UUID?) {
        guard selectedAnnotationID != id, activeTool == .select || id == nil else { return }
        selectedAnnotationID = id
    }

    /// Where the picked drawing is painted, in visible-image pixels.
    var visibleSelectedAnnotationFrame: CGRect? {
        guard let id = selectedAnnotationID, id != editingTextAnnotationID,
              let annotation = document.annotations.first(where: { $0.id == id }) else { return nil }
        let rect = AnnotationRenderer.paintedRect(for: annotation)
        return CGRect(origin: shiftDocumentPointToVisible(rect.origin), size: rect.size)
    }

    func beginMovingSelectedAnnotation() {
        movedAnnotation = document.annotations.first { $0.id == selectedAnnotationID }
        moveUndoPushed = false
    }

    /// Moves it `translation` image pixels away from where the drag began. The whole drag is one undo step.
    func moveSelectedAnnotation(by translation: CGSize) {
        guard let start = movedAnnotation, let index = document.annotations.firstIndex(where: { $0.id == start.id }) else { return }
        let step = clampedMove(translation, of: start)
        let moved = start.offset(dx: step.width, dy: step.height)
        guard moved != document.annotations[index] else { return }
        if moveUndoPushed { documentRevision += 1 } else { pushUndo(); moveUndoPushed = true }
        document.annotations[index] = moved
        markOCRStale()
    }

    func endMovingSelectedAnnotation() {
        if moveUndoPushed { collapseUndoIfCurrentDocumentMatchesTop() }
        movedAnnotation = nil
        moveUndoPushed = false
    }

    func nudgeSelectedAnnotation(dx: CGFloat, dy: CGFloat) {
        guard let id = selectedAnnotationID, let index = document.annotations.firstIndex(where: { $0.id == id }) else { return }
        let step = clampedMove(CGSize(width: dx, height: dy), of: document.annotations[index])
        guard step != .zero else { return }
        tweak(id, "move") { document.annotations[index] = document.annotations[index].offset(dx: step.width, dy: step.height) }
    }

    /// With nothing picked, the arrows move the captured area by a point, and with ⌥ its
    /// right and bottom edges; ⇧ makes the step ten.
    private func adjustSelection(_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        let steps: [UInt16: CGVector] = [123: CGVector(dx: -1, dy: 0), 124: CGVector(dx: 1, dy: 0), 125: CGVector(dx: 0, dy: 1), 126: CGVector(dx: 0, dy: -1)]
        guard allowsSelectionAdjustment, let step = steps[keyCode] else { return false }
        let size = modifiers.contains(.shift) ? 10 * pointScale : pointScale
        let dx = step.dx * size, dy = step.dy * size, image = document.imageSize
        var rect = selectionCropRect
        if modifiers.contains(.option) {
            rect.size.width = min(max(rect.width + dx, minimumSelectionPixelSize.width), image.width - rect.minX)
            rect.size.height = min(max(rect.height + dy, minimumSelectionPixelSize.height), image.height - rect.minY)
        } else {
            rect.origin.x = min(max(rect.minX + dx, 0), image.width - rect.width)
            rect.origin.y = min(max(rect.minY + dy, 0), image.height - rect.height)
        }
        guard rect != selectionCropRect else { return true }
        let continues = lastTweak?.kind == "area" && lastTweak?.revision == documentRevision
        beginSelectionAdjustment()
        selectionAdjustmentUndoPushed = continues
        setSelectionCropRect(rect)
        endSelectionAdjustment()
        lastTweak = (document.id, "area", documentRevision)
        return true
    }

    private func tweak(_ id: UUID, _ kind: String, _ change: () -> Void) {
        if let lastTweak, lastTweak.id == id, lastTweak.kind == kind, lastTweak.revision == documentRevision { documentRevision += 1 } else { pushUndo() }
        change()
        markOCRStale()
        lastTweak = (id, kind, documentRevision)
    }

    /// Copies the picked drawing a little down and to the right, and picks the copy.
    func duplicateSelectedAnnotation() {
        guard let annotation = selectedAnnotation else { return }
        let gap = 12 * pointScale
        let step = clampedMove(CGSize(width: gap, height: gap), of: annotation)
        let moved = annotation.offset(dx: step.width, dy: step.height)
        let copy = ScreenshotAnnotation(kind: moved.kind, style: moved.style, erasures: moved.erasures)
        addAnnotation(copy)
        selectedAnnotationID = copy.id
    }

    // MARK: - Resizing and restyling a drawing

    var selectedAnnotation: ScreenshotAnnotation? {
        selectedAnnotationID.flatMap { id in document.annotations.first { $0.id == id } }
    }

    /// The grab points of the picked drawing, in visible-image pixels.
    var visibleAnnotationHandles: [(handle: AnnotationHandle, point: CGPoint)] {
        guard let annotation = selectedAnnotation else { return [] }
        return AnnotationResize.handles(for: annotation).map { ($0.handle, shiftDocumentPointToVisible($0.point)) }
    }

    /// Follows a grab point; `beginMovingSelectedAnnotation` and `endMovingSelectedAnnotation`
    /// frame the drag, so it is one undo step like a move.
    func resizeSelectedAnnotation(_ handle: AnnotationHandle, toVisiblePoint point: CGPoint, constrained: Bool = false) {
        guard let start = movedAnnotation, let index = document.annotations.firstIndex(where: { $0.id == start.id }) else { return }
        let resized = AnnotationResize.resized(start, handle: handle, to: shiftVisiblePointToDocument(point), constrained: constrained)
        guard resized != document.annotations[index] else { return }
        if moveUndoPushed { documentRevision += 1 } else { pushUndo(); moveUndoPushed = true }
        document.annotations[index] = resized
        markOCRStale()
    }

    /// The tool whose style controls are showing: the picked drawing's, or the active one.
    var styleTool: AnnotationTool { selectedAnnotation?.kind.tool ?? activeTool }

    /// The style those controls show.
    var currentStyle: AnnotationStyle {
        if let annotation = selectedAnnotation { return annotation.style }
        switch activeTool {
        case .highlight: return highlightStyle
        case .blur: return maskStyle
        default: return style
        }
    }

    /// Changes the picked drawing, when there is one, and what the next one looks like.
    func restyle(_ name: String, _ change: (inout AnnotationStyle) -> Void) {
        if let annotation = selectedAnnotation, let index = document.annotations.firstIndex(where: { $0.id == annotation.id }) {
            var changed = annotation.style
            change(&changed)
            guard changed != annotation.style else { return }
            tweak(annotation.id, name) { document.annotations[index].style = changed }
        }
        switch styleTool {
        case .highlight: change(&highlightStyle)
        case .blur: change(&maskStyle)
        default: change(&style)
        }
        rememberStyle()
    }

    func rememberStyle() {
        var memory = settings.annotationMemory
        memory.color = style.strokeColor
        memory.lineWidth = style.lineWidth / pointScale
        memory.fontSize = style.fontSize / pointScale
        memory.shape = style.shape
        memory.arrowEnds = style.arrowEnds
        memory.labelPlate = style.labelPlate
        memory.highlight = highlightStyle.strokeColor
        memory.maskFill = maskStyle.maskFill
        memory.maskPattern = maskStyle.maskPattern
        memory.eraserWidth = eraserWidth / pointScale
        if memory != settings.annotationMemory { settings.annotationMemory = memory }
    }

    func deleteSelectedAnnotation() {
        guard let id = selectedAnnotationID else { return }
        removeAnnotation(id: id)
        selectedAnnotationID = nil
    }

    /// The middle of a drawing stays in the picture, so it can always be seen and picked again.
    private func clampedMove(_ step: CGSize, of annotation: ScreenshotAnnotation) -> CGSize {
        let area = selectionCropRect, rect = AnnotationRenderer.paintedRect(for: annotation)
        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { min(max(value, min(0, low)), max(0, high)) }
        return CGSize(width: clamp(step.width, area.minX - rect.midX, area.maxX - rect.midX),
                      height: clamp(step.height, area.minY - rect.midY, area.maxY - rect.midY))
    }

    /// Keys no control wanted: a letter picks a tool, the arrows (⇧ for ten points) move the
    /// picked drawing and Delete removes it.
    func handleEditKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard !isEditingText, llmConfirmation == nil else { return false }
        if modifiers == .command, event.charactersIgnoringModifiers == "d", selectedAnnotationID != nil {
            duplicateSelectedAnnotation()
            return true
        }
        if modifiers.isEmpty, let letter = event.charactersIgnoringModifiers?.lowercased().first,
           let tool = AnnotationTool.allCases.first(where: { $0.letter == letter }) {
            activeTool = tool
            return true
        }
        if selectedAnnotationID == nil, activeTool == .select, modifiers.isSubset(of: [.shift, .option]), adjustSelection(event.keyCode, modifiers) { return true }
        guard modifiers.isSubset(of: .shift), selectedAnnotationID != nil else { return false }
        let step = (modifiers.contains(.shift) ? 10 : 1) * max(document.scale, 1).rounded()
        switch event.keyCode {
        case 51, 117: deleteSelectedAnnotation()
        case 123: nudgeSelectedAnnotation(dx: -step, dy: 0)
        case 124: nudgeSelectedAnnotation(dx: step, dy: 0)
        case 125: nudgeSelectedAnnotation(dx: 0, dy: step)
        case 126: nudgeSelectedAnnotation(dx: 0, dy: -step)
        default: return false
        }
        return true
    }

    /// Whole-object removal, used by the label menu and by Select-mode deletion.
    func removeAnnotation(id: UUID) {
        guard let index = document.annotations.firstIndex(where: { $0.id == id }) else { return }
        if editingTextAnnotationID == id { editingTextAnnotationID = nil }
        pushUndo()
        document.annotations.remove(at: index)
        markOCRStale()
    }

    // MARK: - Zoom and capture notes

    static func initialZoom(for document: ScreenshotDocument) -> CanvasZoom {
        let size = document.cropRect?.size ?? document.imageSize
        let tall = size.height > size.width * 1.6
        return document.source.scrollingFrameCount > 0 && tall ? .fitWidth : .fit
    }

    /// Called by the canvas host after it laid out, never during a SwiftUI update.
    func reportDisplayedScale(_ scale: CGFloat) {
        guard scale.isFinite, scale > 0, abs(scale - displayedScale) > 0.0005 else { return }
        displayedScale = scale
    }

    func zoomIn() { zoom = CanvasZoom.zoomedIn(from: displayedScale) }
    func zoomOut() { zoom = CanvasZoom.zoomedOut(from: displayedScale) }
    func zoomToFit() { zoom = .fit }
    func zoomToFitWidth() { zoom = .fitWidth }
    func zoomToActualSize() { zoom = .scale(1) }

    var zoomLabel: String {
        switch zoom {
        case .scale: return zoom.label
        case .fit, .fitWidth: return "\(Int((displayedScale * 100).rounded()))% · \(zoom.label)"
        }
    }

    func dismissCaptureNotes() { showsCaptureNotes = false }

    func applyVisibleCrop(_ rect: CGRect) {
        let docRect = shiftVisibleRectToDocument(rect).intersection(CGRect(origin: .zero, size: document.imageSize)).integral
        guard docRect.width >= 4, docRect.height >= 4 else { return }
        pushUndo()
        replaceCropRect(with: docRect)
        markOCRStale()
    }

    /// Whether the base image covers the whole display, so the selection can be resized
    /// or moved within it after capture.
    var supportsSelectionAdjustment: Bool { allowsSelectionAdjustment }

    /// The current selection in base-image pixels.
    var selectionCropRect: CGRect {
        document.cropRect ?? CGRect(origin: .zero, size: document.imageSize)
    }

    /// The smallest selection the handles may produce, in base-image pixels.
    var minimumSelectionPixelSize: CGSize {
        let edge = max(4, (RegionCaptureGeometry.minimumAreaSize * max(document.scale, 1)).rounded())
        return CGSize(width: edge, height: edge)
    }

    /// Starts an interactive resize or move. Only the first change inside a session
    /// records an undo step, so a whole drag reverts with a single undo.
    func beginSelectionAdjustment() {
        guard allowsSelectionAdjustment, !isAdjustingSelection else { return }
        isAdjustingSelection = true
        selectionAdjustmentUndoPushed = false
    }

    /// Sets the selection in base-image pixels, clamped to the image and the minimum
    /// size. Annotations keep their document coordinates, so they stay attached to the
    /// pixels they were drawn on.
    func setSelectionCropRect(_ rect: CGRect) {
        guard allowsSelectionAdjustment else { return }
        let imageBounds = CGRect(origin: .zero, size: document.imageSize)
        let clamped = SelectionResizeGeometry
            .clamped(rect, in: imageBounds, minimumSize: minimumSelectionPixelSize)
            .integral
            .intersection(imageBounds)
        guard !clamped.isNull, clamped.width >= 1, clamped.height >= 1 else { return }
        let newCrop: CGRect? = clamped == imageBounds ? nil : clamped
        guard newCrop != document.cropRect else { return }
        if isAdjustingSelection {
            if selectionAdjustmentUndoPushed {
                documentRevision += 1
            } else {
                pushUndo()
                selectionAdjustmentUndoPushed = true
            }
        } else {
            pushUndo()
        }
        replaceCropRect(with: newCrop)
        markOCRStale()
    }

    func endSelectionAdjustment() {
        guard isAdjustingSelection else { return }
        isAdjustingSelection = false
        selectionAdjustmentUndoPushed = false
    }

    func addAnnotation(_ annotation: ScreenshotAnnotation) {
        pushUndo()
        document.annotations.append(annotation)
        markOCRStale()
    }

    func beginTextAnnotation(atVisiblePoint point: CGPoint) {
        pushUndo()
        let annotation = ScreenshotAnnotation(
            kind: .text("", origin: shiftVisiblePointToDocument(point), maxWidth: labelWidth(atVisibleX: point.x)),
            style: style
        )
        document.annotations.append(annotation)
        editingTextAnnotationID = annotation.id
        markOCRStale()
    }

    /// A label grows with its words and wraps at the edge of the picture.
    private func labelWidth(atVisibleX x: CGFloat) -> CGFloat {
        max(visibleImageSize.width - x - 4 * pointScale, 8 * style.fontSize)
    }

    func textForEditingAnnotation() -> String {
        guard let id = editingTextAnnotationID,
              let annotation = document.annotations.first(where: { $0.id == id }),
              case let .text(text, _, _) = annotation.kind
        else { return "" }
        return text
    }

    func visibleTextFrameForEditingAnnotation() -> CGRect? {
        guard let id = editingTextAnnotationID,
              let annotation = document.annotations.first(where: { $0.id == id }),
              case let .text(text, origin, maxWidth) = annotation.kind
        else { return nil }
        // Room for one more letter, so the words never scroll or wrap early while typing.
        let size = AnnotationRenderer.labelSize(text.hasSuffix("\n") ? text + " " : text, maxWidth: maxWidth, style: annotation.style)
        return CGRect(origin: shiftDocumentPointToVisible(origin),
                      size: CGSize(width: min(max(size.width + annotation.style.fontSize, 4 * annotation.style.fontSize), maxWidth + 4), height: size.height))
    }

    func updateEditingText(_ text: String) {
        guard let id = editingTextAnnotationID,
              let index = document.annotations.firstIndex(where: { $0.id == id }),
              case let .text(currentText, origin, maxWidth) = document.annotations[index].kind
        else { return }
        guard currentText != text else { return }
        documentRevision += 1
        document.annotations[index].kind = .text(text, origin: origin, maxWidth: maxWidth)
        markOCRStale()
    }

    private func updateEditingTextStyle() {
        guard let id = editingTextAnnotationID,
              let index = document.annotations.firstIndex(where: { $0.id == id }),
              document.annotations[index].style != style else { return }
        document.annotations[index].style = style
        documentRevision += 1
        markOCRStale()
    }

    func moveEditingText(toVisibleOrigin origin: CGPoint) {
        guard let id = editingTextAnnotationID else { return }
        moveTextAnnotation(id: id, toVisibleOrigin: origin, recordUndoIfNeeded: false)
    }

    func endTextEditing() {
        guard let id = editingTextAnnotationID else { return }
        var removedEmptyAnnotation = false
        if let index = document.annotations.firstIndex(where: { $0.id == id }),
           case let .text(text, _, _) = document.annotations[index].kind,
           text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            documentRevision += 1
            document.annotations.remove(at: index)
            removedEmptyAnnotation = true
        }
        editingTextAnnotationID = nil
        collapseUndoIfCurrentDocumentMatchesTop()
        if removedEmptyAnnotation { redoStack.removeAll() }
        markOCRStale()
    }

    /// Opens an existing label for typing, in its own colour and size. The whole
    /// change is one undo step; leaving it unchanged records nothing.
    func editTextAnnotation(id: UUID) {
        guard editingTextAnnotationID != id else { return }
        endTextEditing()
        guard let annotation = document.annotations.first(where: { $0.id == id }), case .text = annotation.kind else { return }
        style = annotation.style
        pushUndo()
        if case let .text(text, origin, maxWidth) = annotation.kind, let index = document.annotations.firstIndex(where: { $0.id == id }) {
            // It may have been moved since: wrap at the edge from where it is now.
            let width = max(labelWidth(atVisibleX: shiftDocumentPointToVisible(origin).x), min(maxWidth, AnnotationRenderer.labelSize(text, maxWidth: maxWidth, style: style).width))
            document.annotations[index].kind = .text(text, origin: origin, maxWidth: width)
        }
        editingTextAnnotationID = id
    }

    func beginMovingTextAnnotation(id: UUID) {
        guard movingTextAnnotationID != id,
              editingTextAnnotationID != id,
              document.annotations.contains(where: { $0.id == id })
        else { return }
        movingTextAnnotationID = id
        movingTextUndoPushed = false
    }

    func moveTextAnnotation(id: UUID, toVisibleOrigin origin: CGPoint) {
        moveTextAnnotation(id: id, toVisibleOrigin: origin, recordUndoIfNeeded: true)
    }

    func endMovingTextAnnotation(id: UUID) {
        if movingTextAnnotationID == id {
            movingTextAnnotationID = nil
            movingTextUndoPushed = false
        }
    }

    func undo() {
        endTextEditing()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(document)
        document = previous
        boundHistory()
        forgetMissingSelection()
        documentRevision += 1
        basePreviewRevision += 1
        syncOCRPanel()
    }

    func redo() {
        endTextEditing()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        document = next
        boundHistory()
        forgetMissingSelection()
        documentRevision += 1
        basePreviewRevision += 1
        syncOCRPanel()
    }

    func copyRenderedImage() { copyRenderedImage(scale: pointScale) }

    /// One pixel per point, for places that show every pixel of a Retina screenshot.
    func copyAtHalfSize() { copyRenderedImage(scale: 1) }
    var canCopyAtHalfSize: Bool { pointScale == 2 }

    private func copyRenderedImage(scale: CGFloat) {
        statusMessage = nil
        do {
            var image = try AnnotationRenderer.render(document)
            if scale != pointScale { image = try ImageExportService.resized(image, by: scale / pointScale) }
            let png = try ImageExportService.copyToPasteboard(image, scale: scale)
            errorMessage = nil
            statusMessage = scale == pointScale ? "Copied image." : "Copied image at \(image.width) × \(image.height)."
            exported = (document.annotations, document.cropRect)
            png.whenDone { [weak self] result in
                guard let self, !self.isClosed, case let .failure(error) = result else { return }
                self.statusMessage = nil
                self.errorMessage = error.localizedDescription
                self.exported = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveRenderedImage() {
        statusMessage = nil
        do {
            let image = try AnnotationRenderer.render(document)
            let saved = (document.annotations, document.cropRect)
            ImageExportService.savePNG(image, scale: pointScale, suggestedName: ImageExportService.fileName(for: document), in: hostWindow) { [weak self] result in
                guard let self, !self.isClosed else { return }
                switch result {
                case .success:
                    self.errorMessage = nil
                    self.statusMessage = "Saved PNG."
                    self.exported = saved
                case .failure(ImageExportError.saveCancelled):
                    self.errorMessage = nil
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Pinning and dragging out

    /// Keeps the picture in front of other windows and ends the editor. The document
    /// comes along, so the pin can be edited again.
    func pin() {
        guard !isClosed, let onPin else { return }
        endTextEditing()
        do {
            let image = try AnnotationRenderer.render(document)
            exported = (document.annotations, document.cropRect)
            onPin(document, image)
            close()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func prepareDrag() {
        endTextEditing()
        draggedPNG = (try? AnnotationRenderer.render(document)).map { PNGEncoding($0, scale: pointScale) }
    }

    func draggedFile() throws -> URL {
        guard let draggedPNG else { throw ImageExportError.encodingFailed("PNG") }
        return try DraggedFiles.write(draggedPNG.data(), named: ImageExportService.fileName(for: document) + ".png")
    }

    func dragPreview() -> NSImage? {
        draggedPNG.map { NSImage(cgImage: $0.image, size: NSSize(width: $0.image.width, height: $0.image.height)) }
    }

    func draggedOut() {
        draggedPNG = nil
        errorMessage = nil
        statusMessage = "Dragged out."
        exported = (document.annotations, document.cropRect)
    }

    func runMacOCR() {
        let snapshot = document
        let options = makeOCROptions(engine: .appleVision)
        startOCRTask(service: macOCRService, document: snapshot, options: options)
    }

    func requestLLMOCR() {
        llmConfirmation = nil
        ocrPanel.errorMessage = nil
        do {
            let config = settings.currentConfig
            guard config.kind != .codexCLI else {
                throw OCRError.unsupportedProvider("Codex app-server does not support image OCR yet. Use Mac OCR or an image-capable HTTP provider.")
            }
            let options = makeOCROptions(engine: .hybrid)
            let snapshot = document
            let revision = documentRevision
            let prepared = try OCRImagePreprocessor.prepare(document: snapshot, options: options, forExternalUpload: true)
            guard let data = prepared.encodedData else { throw OCRError.imageEncodingFailed }
            guard data.count <= LLMOCRService.maxUploadBytes else {
                throw OCRError.requestTooLarge(maxBytes: LLMOCRService.maxUploadBytes)
            }
            llmConfirmation = LLMOCRConfirmation(
                document: snapshot,
                options: options,
                approvedConfig: config,
                documentRevision: revision,
                image: prepared.image,
                byteCount: data.count,
                provider: config.kind,
                model: config.model,
                includesLocalHint: options.includeLocalOCRHintForLLM,
                dimensions: prepared.pixelSize
            )
        } catch {
            ocrPanel.errorMessage = error.localizedDescription
        }
    }

    func confirmLLMOCR() {
        guard let confirmation = llmConfirmation else { return }
        llmConfirmation = nil
        guard documentRevision == confirmation.documentRevision else {
            ocrPanel.errorMessage = OCRError.staleResult.localizedDescription
            return
        }
        startOCRTask(
            service: makeLLMOCRService(confirmation.approvedConfig),
            document: confirmation.document,
            options: confirmation.options,
            expectedRevision: confirmation.documentRevision
        )
    }

    func cancelLLMOCR() {
        llmConfirmation = nil
    }

    func copyOCRText() {
        guard let result = document.activeOCRResult else { return }
        ocrPanel.statusMessage = nil
        do {
            try OCRResultFormatter.copyPlainText(result)
            ocrPanel.errorMessage = nil
            ocrPanel.statusMessage = "Copied text."
        }
        catch { ocrPanel.errorMessage = error.localizedDescription }
    }

    func copyOCRMarkdown() {
        guard let result = document.activeOCRResult else { return }
        ocrPanel.statusMessage = nil
        do {
            try OCRResultFormatter.copyMarkdown(result)
            ocrPanel.errorMessage = nil
            ocrPanel.statusMessage = "Copied Markdown."
        }
        catch { ocrPanel.errorMessage = error.localizedDescription }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        cancelOCRTask()
        onClose()
    }

    func requestClose() {
        guard !isClosed else { return }
        if isEditingText {
            // Escape leaves the label and keeps its words; an empty one goes away.
            endTextEditing()
            return
        }
        if hasUnsavedEdits {
            showDiscardCloseConfirmation = true
        } else {
            close()
        }
    }

    func handleEscape() {
        guard !WindowDialogPresenter.hasDialog(for: hostWindow) else { return }
        if llmConfirmation != nil { cancelLLMOCR(); return }
        // While a drawing tool is active the last drawing is only marked, not picked.
        if activeTool == .select, selectedAnnotationID != nil, !isEditingText { selectedAnnotationID = nil; return }
        requestClose()
    }

    func cancelDiscardClose() {
        showDiscardCloseConfirmation = false
    }

    func confirmDiscardAndClose() {
        showDiscardCloseConfirmation = false
        wasDiscarded = true
        close()
    }

    /// A closed editor can be shown again with its edits and undo history.
    func prepareToReopen() {
        isClosed = false
        showDiscardCloseConfirmation = false
    }

    func finish() {
        guard !isClosed else { return }
        copyRenderedImage()
        if errorMessage == nil {
            isClosed = true
            cancelOCRTask()
            onClose()
        }
    }

    private func wireOCRPanel() {
        ocrPanel.onRunMacOCR = { [weak self] in self?.runMacOCR() }
        ocrPanel.onRunLLMOCR = { [weak self] in self?.requestLLMOCR() }
        ocrPanel.onCopyPlainText = { [weak self] in self?.copyOCRText() }
        ocrPanel.onCopyMarkdown = { [weak self] in self?.copyOCRMarkdown() }
        ocrPanel.onCancel = { [weak self] in self?.cancelOCR() }
    }

    private func startOCRTask(
        service: OCRService,
        document snapshot: ScreenshotDocument,
        options: OCROptions,
        expectedRevision: Int? = nil
    ) {
        guard !ocrPanel.isRunning else { return }
        let runID = UUID()
        let expectedRevision = expectedRevision ?? documentRevision
        ocrRunID = runID
        ocrPanel.isRunning = true
        ocrPanel.errorMessage = nil
        ocrPanel.statusMessage = nil
        ocrTask?.cancel()
        ocrTask = Task { [weak self, service, snapshot, options, runID, expectedRevision] in
            do {
                let result = try await service.recognize(document: snapshot, options: options)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self?.completeOCRRun(runID, expectedRevision: expectedRevision, result: .success(result))
                }
            } catch is CancellationError {
                await MainActor.run {
                    self?.finishOCRRun(runID)
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self?.completeOCRRun(runID, expectedRevision: expectedRevision, result: .failure(error))
                }
            }
        }
    }

    private func completeOCRRun(_ runID: UUID, expectedRevision: Int, result: Result<OCRResult, Error>) {
        guard ocrRunID == runID else { return }
        guard documentRevision == expectedRevision else {
            ocrPanel.errorMessage = OCRError.staleResult.localizedDescription
            finishOCRRun(runID)
            return
        }
        switch result {
        case let .success(ocrResult):
            document.ocrResults.append(ocrResult)
            document.activeOCRResultID = ocrResult.id
            syncOCRPanel()
        case let .failure(error):
            ocrPanel.errorMessage = error.localizedDescription
        }
        finishOCRRun(runID)
    }

    private func finishOCRRun(_ runID: UUID) {
        guard ocrRunID == runID else { return }
        ocrPanel.isRunning = false
        ocrRunID = nil
        ocrTask = nil
    }

    private func cancelOCRTask() {
        ocrRunID = nil
        ocrTask?.cancel()
        ocrTask = nil
        ocrPanel.isRunning = false
    }

    func cancelOCR() {
        guard ocrPanel.isRunning else { return }
        cancelOCRTask()
        ocrPanel.errorMessage = nil
        ocrPanel.statusMessage = "Reading cancelled."
    }

    private func makeOCROptions(engine: OCRRequestedEngine) -> OCROptions {
        OCROptions(
            engine: engine,
            recognitionLevel: settings.ocrRecognitionLevel,
            languageHints: settings.ocrLanguageHints,
            usesLanguageCorrection: settings.ocrUseLanguageCorrection,
            customWords: [],
            target: .visibleAfterRedactions(crop: document.cropRect.map(CGRectCodable.init)),
            outputFormat: .plainTextAndMarkdown,
            maxUploadLongEdge: settings.llmOCRMaxUploadLongEdge,
            includeLocalOCRHintForLLM: settings.llmOCRIncludeLocalOCRHint
        )
    }

    /// Estimated bytes the undo and redo snapshots retain: their annotation
    /// data, plus any base image the current document no longer shows.
    var undoHistoryBytes: Int {
        var images: [ObjectIdentifier: Int] = [:]
        var bytes = 0
        for snapshot in undoStack + redoStack {
            bytes += snapshot.retainedAnnotationBytes
            if snapshot.baseImage !== document.baseImage {
                images[ObjectIdentifier(snapshot.baseImage)] = snapshot.baseImage.bytesPerRow * snapshot.baseImage.height
            }
        }
        return bytes + images.values.reduce(0, +)
    }

    /// Drops the oldest undo steps, then the furthest redo steps, past the
    /// limits. The latest step each way always stays, so the last change can be
    /// undone however large it is.
    private func boundHistory() {
        if undoStack.count > Self.undoStepLimit { undoStack.removeFirst(undoStack.count - Self.undoStepLimit) }
        if redoStack.count > Self.undoStepLimit { redoStack.removeFirst(redoStack.count - Self.undoStepLimit) }
        while undoStack.count > 1, undoHistoryBytes > Self.undoHistoryByteLimit { undoStack.removeFirst() }
        while redoStack.count > 1, undoHistoryBytes > Self.undoHistoryByteLimit { redoStack.removeFirst() }
    }

    private func forgetMissingSelection() {
        if let id = selectedAnnotationID, !document.annotations.contains(where: { $0.id == id }) { selectedAnnotationID = nil }
    }

    private func pushUndo() {
        undoStack.append(document)
        redoStack.removeAll()
        boundHistory()
        documentRevision += 1
    }

    private func collapseUndoIfCurrentDocumentMatchesTop() {
        guard let previous = undoStack.last,
              previous.annotations == document.annotations,
              previous.cropRect == document.cropRect
        else { return }
        undoStack.removeLast()
    }

    private func moveTextAnnotation(id: UUID, toVisibleOrigin origin: CGPoint, recordUndoIfNeeded: Bool) {
        guard let index = document.annotations.firstIndex(where: { $0.id == id }),
              case let .text(_, currentOrigin, _) = document.annotations[index].kind
        else { return }
        let painted = AnnotationRenderer.paintedRect(for: document.annotations[index])
        let size = visibleImageSize
        let visibleOrigin = CGPoint(x: min(max(origin.x, 0), max(0, size.width - painted.width)),
                                    y: min(max(origin.y, 0), max(0, size.height - painted.height)))
        let documentOrigin = shiftVisiblePointToDocument(visibleOrigin)
        guard currentOrigin != documentOrigin else { return }
        var didAdvanceRevision = false
        if recordUndoIfNeeded {
            if movingTextAnnotationID != id {
                movingTextAnnotationID = id
                movingTextUndoPushed = false
            }
            if !movingTextUndoPushed {
                pushUndo()
                movingTextUndoPushed = true
                didAdvanceRevision = true
            }
        }
        if !didAdvanceRevision {
            documentRevision += 1
        }
        document.annotations[index] = document.annotations[index].offset(
            dx: documentOrigin.x - currentOrigin.x,
            dy: documentOrigin.y - currentOrigin.y
        )
        markOCRStale()
    }

    /// Changes the crop and keeps OCR region boxes, which are stored in the visible
    /// image's coordinates, over the same pixels they were recognised on.
    private func replaceCropRect(with newCrop: CGRect?) {
        let oldOrigin = document.cropRect?.origin ?? .zero
        let newOrigin = newCrop?.origin ?? .zero
        let delta = CGPoint(x: oldOrigin.x - newOrigin.x, y: oldOrigin.y - newOrigin.y)
        document.cropRect = newCrop
        basePreviewRevision += 1
        guard delta != .zero, !document.ocrResults.isEmpty else { return }
        document.ocrResults = document.ocrResults.map { result in
            var copy = result
            copy.regions = Self.shiftRegions(result.regions, by: delta)
            return copy
        }
    }

    private static func shiftRegions(_ regions: [OCRTextRegion], by delta: CGPoint) -> [OCRTextRegion] {
        regions.map { region in
            var copy = region
            if let box = region.boundingBox?.rect {
                copy.boundingBox = CGRectCodable(box.offsetBy(dx: delta.x, dy: delta.y))
            }
            copy.children = shiftRegions(region.children, by: delta)
            return copy
        }
    }

    private func syncOCRPanel() {
        ocrPanel.result = document.activeOCRResult
        ocrPanel.showTextRegions = settings.ocrShowTextRegions || ocrPanel.showTextRegions
    }

    private func markOCRStale() {
        guard !document.ocrResults.isEmpty else { return }
        document.ocrResults = document.ocrResults.map { result in
            var copy = result
            if !copy.warnings.contains("OCR may be out of date after crop or redaction changed.") {
                copy.warnings.append("OCR may be out of date after crop or redaction changed.")
            }
            return copy
        }
        syncOCRPanel()
    }

    private func shiftVisibleKindToDocument(_ kind: AnnotationKind) -> AnnotationKind {
        switch kind {
        case let .freehand(points):
            return .freehand(points: points.map(shiftVisiblePointToDocument))
        case let .arrow(start, end):
            return .arrow(start: shiftVisiblePointToDocument(start), end: shiftVisiblePointToDocument(end))
        case let .rectangle(rect):
            return .rectangle(shiftVisibleRectToDocument(rect))
        case let .highlight(rect):
            return .highlight(shiftVisibleRectToDocument(rect))
        case let .text(text, origin, maxWidth):
            return .text(text, origin: shiftVisiblePointToDocument(origin), maxWidth: maxWidth)
        case let .blur(rect):
            return .blur(shiftVisibleRectToDocument(rect))
        case let .step(center):
            return .step(shiftVisiblePointToDocument(center))
        }
    }

    private func shiftVisiblePointToDocument(_ point: CGPoint) -> CGPoint {
        guard let crop = document.cropRect else { return point }
        return CGPoint(x: point.x + crop.minX, y: point.y + crop.minY)
    }

    private func shiftDocumentPointToVisible(_ point: CGPoint) -> CGPoint {
        guard let crop = document.cropRect else { return point }
        return CGPoint(x: point.x - crop.minX, y: point.y - crop.minY)
    }

    private func shiftVisibleRectToDocument(_ rect: CGRect) -> CGRect {
        guard let crop = document.cropRect else { return rect.standardized }
        return rect.offsetBy(dx: crop.minX, dy: crop.minY).standardized
    }

}

private extension ScreenshotDocument {
    /// What one history snapshot keeps alive besides the shared base image.
    var retainedAnnotationBytes: Int {
        annotations.reduce(0) { total, annotation in
            var bytes = MemoryLayout<ScreenshotAnnotation>.stride
            switch annotation.kind {
            case let .freehand(points): bytes += points.count * MemoryLayout<CGPoint>.stride
            case let .text(text, _, _): bytes += text.utf8.count
            default: break
            }
            for erasure in annotation.erasures { bytes += MemoryLayout<EraserStroke>.stride + erasure.points.count * MemoryLayout<CGPoint>.stride }
            return total + bytes
        }
    }
}
