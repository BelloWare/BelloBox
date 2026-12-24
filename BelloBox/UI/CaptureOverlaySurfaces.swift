import AppKit
import SwiftUI

struct SelectionAdjustmentState {
    var startRect: CGRect
    /// nil while the whole selection is being moved.
    var handle: SelectionHandle?
}

struct CaptureScreenshotOverlaySurface: View {
    @ObservedObject var viewModel: ScreenshotPopupViewModel
    var screenFrame: CGRect
    var selectionFrame: CGRect
    /// Reports the selection frame (flipped local points) whenever it changes, so the
    /// dim cut-out behind the editor follows resizes, moves, crops and undo.
    var onSelectionFrameChanged: (CGRect) -> Void
    var onScrollCapture: (() -> Void)?
    var onCancel: () -> Void
    @State private var adjustment: SelectionAdjustmentState?

    var body: some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let selected = currentSelectionFrame(in: bounds)
            let toolbar = CaptureOverlayAccessoryLayout.frame(
                selection: selected,
                bounds: bounds,
                preferredSize: CGSize(width: AnnotationToolbarView.overlayToolbarWidth, height: 44)
            )

            ZStack(alignment: .topLeading) {
                Color.clear

                AnnotationCanvasView(viewModel: viewModel, selectionMoveHandler: moveHandler(bounds: bounds))
                    .frame(width: max(selected.width, 1), height: max(selected.height, 1))
                    .clipShape(Rectangle())
                    .overlay(Rectangle().strokeBorder(BoxTheme.accent, lineWidth: 2))
                    .position(x: selected.midX, y: selected.midY)

                AnnotationToolbarView(viewModel: viewModel, showExportActions: true, narrow: toolbar.width < AnnotationToolbarView.overlayToolbarWidth,
                                      onClose: viewModel.requestClose, onScrollCapture: onScrollCapture)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(width: toolbar.width, height: toolbar.height)
                    .popupCard()
                    .position(x: toolbar.midX, y: toolbar.midY)

                if let message = viewModel.errorMessage ?? viewModel.statusMessage {
                    errorLabel(message)
                        .frame(width: min(toolbar.width, bounds.width - 24), alignment: .leading)
                        .position(x: toolbar.midX, y: min(toolbar.maxY + 28, bounds.maxY - 28))
                }

                // Handles sit above the toolbar: when the toolbar has to be clamped inside a
                // tall selection it must not cover the bottom handles.
                if viewModel.supportsSelectionAdjustment {
                    ForEach(SelectionHandle.allCases, id: \.self) { handle in
                        SelectionHandleView(handle: handle, isActive: adjustment?.handle == handle)
                            .position(SelectionResizeGeometry.handlePosition(handle, in: selected))
                            .gesture(handleDragGesture(handle, bounds: bounds))
                    }
                }
            }
            .onExitCommand(perform: onCancel)
            .background(DialogWindowReader { viewModel.hostWindow = $0 })
            .windowConfirmation("Discard screenshot edits?", isPresented: $viewModel.showDiscardCloseConfirmation,
                message: "What you drew on this screenshot will be lost.",
                confirmTitle: "Discard", cancelTitle: "Keep Editing",
                onConfirm: viewModel.confirmDiscardAndClose, onCancel: viewModel.cancelDiscardClose)
            .onAppear { onSelectionFrameChanged(selected) }
            .onChange(of: viewModel.document.cropRect) { _ in
                onSelectionFrameChanged(currentSelectionFrame(in: bounds))
            }
        }
    }

    /// Adjustable documents keep the whole display as their base image, so the on-screen
    /// frame is simply the crop rect converted from pixels to points. Window captures
    /// keep the fixed frame they were selected with.
    private func currentSelectionFrame(in bounds: CGRect) -> CGRect {
        if viewModel.supportsSelectionAdjustment {
            let scale = pixelsPerPoint(in: bounds)
            let crop = viewModel.selectionCropRect
            let local = CGRect(
                x: crop.minX / scale.width,
                y: crop.minY / scale.height,
                width: crop.width / scale.width,
                height: crop.height / scale.height
            )
            let clipped = local.intersection(bounds).standardized
            return clipped.isNull ? local.standardized : clipped
        }
        return RegionCaptureGeometry
            .globalCocoaRectToLocalFlipped(selectionFrame, screenFrame: screenFrame)
            .intersection(bounds)
            .standardized
    }

    private func moveHandler(bounds: CGRect) -> SelectionMoveGestureHandler? {
        guard viewModel.supportsSelectionAdjustment else { return nil }
        return SelectionMoveGestureHandler(
            onBegin: {
                adjustment = SelectionAdjustmentState(startRect: currentSelectionFrame(in: bounds), handle: nil)
                viewModel.beginSelectionAdjustment()
            },
            onChange: { translation in
                guard let adjustment, adjustment.handle == nil else { return }
                applySelection(
                    localRect: SelectionResizeGeometry.movedRect(
                        from: adjustment.startRect,
                        translation: translation,
                        bounds: bounds
                    )
                )
            },
            onEnd: {
                viewModel.endSelectionAdjustment()
                adjustment = nil
            }
        )
    }

    private func handleDragGesture(_ handle: SelectionHandle, bounds: CGRect) -> some Gesture {
        // Global coordinates keep `translation` stable while the handle itself moves.
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if adjustment == nil {
                    adjustment = SelectionAdjustmentState(startRect: currentSelectionFrame(in: bounds), handle: handle)
                    viewModel.beginSelectionAdjustment()
                }
                guard let adjustment, adjustment.handle == handle else { return }
                let rect = SelectionResizeGeometry.resizedRect(
                    from: adjustment.startRect,
                    handle: handle,
                    translation: value.translation,
                    bounds: bounds,
                    minimumSize: RegionCaptureGeometry.minimumAreaSize
                )
                applySelection(localRect: rect)
            }
            .onEnded { _ in
                viewModel.endSelectionAdjustment()
                adjustment = nil
            }
    }

    private func applySelection(localRect: CGRect) {
        let bounds = CGRect(origin: .zero, size: CGSize(width: screenFrame.width, height: screenFrame.height))
        let scale = pixelsPerPoint(in: bounds)
        viewModel.setSelectionCropRect(
            CGRect(
                x: localRect.minX * scale.width,
                y: localRect.minY * scale.height,
                width: localRect.width * scale.width,
                height: localRect.height * scale.height
            )
        )
    }

    /// The base image of an adjustable document covers the whole display, so map each
    /// axis independently (the same way the crop was computed) rather than assuming one
    /// uniform scale.
    private func pixelsPerPoint(in bounds: CGRect) -> CGSize {
        let imageSize = viewModel.document.imageSize
        let fallback = max(viewModel.document.scale, 0.01)
        return CGSize(
            width: bounds.width > 0 && imageSize.width > 0 ? imageSize.width / bounds.width : fallback,
            height: bounds.height > 0 && imageSize.height > 0 ? imageSize.height / bounds.height : fallback
        )
    }

    private func errorLabel(_ message: String) -> some View {
        Label(message, systemImage: viewModel.errorMessage == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(viewModel.errorMessage == nil ? BoxTheme.secondaryText : BoxTheme.warning)
            .lineLimit(2)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .surfaceCard()
    }
}

struct SelectionHandleView: View {
    var handle: SelectionHandle
    var isActive: Bool

    var body: some View {
        let diameter: CGFloat = isActive ? 14 : 11
        Circle()
            .fill(Color.white)
            .overlay(Circle().strokeBorder(BoxTheme.accent, lineWidth: isActive ? 2.5 : 1.5))
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .frame(width: diameter, height: diameter)
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .onHover { inside in
                // set() rather than push()/pop(): the hosting view can be torn down while
                // the pointer rests on a handle, which would leave a pushed cursor behind.
                (inside ? Self.cursor(for: handle) : NSCursor.arrow).set()
            }
    }

    private static func cursor(for handle: SelectionHandle) -> NSCursor {
        if handle.isCorner { return .crosshair }
        return handle.movesLeftEdge || handle.movesRightEdge ? .resizeLeftRight : .resizeUpDown
    }
}

struct CaptureRecordingOverlaySurface: View {
    @ObservedObject var settings: AppSettings
    var initialOptions: RecordingOptions
    var targetLabel: String
    var screenFrame: CGRect
    var selectionFrame: CGRect
    var onStart: (RecordingOptions) -> Void
    var onCancel: () -> Void
    /// Follows the picker so the card grows for the GIF row and shrinks back.
    @State private var outputFormat: RecordingOutputFormat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(settings: AppSettings, initialOptions: RecordingOptions, targetLabel: String, screenFrame: CGRect, selectionFrame: CGRect,
         onStart: @escaping (RecordingOptions) -> Void, onCancel: @escaping () -> Void) {
        self.settings = settings
        self.initialOptions = initialOptions
        self.targetLabel = targetLabel
        self.screenFrame = screenFrame
        self.selectionFrame = selectionFrame
        self.onStart = onStart
        self.onCancel = onCancel
        _outputFormat = State(initialValue: initialOptions.outputFormat)
    }

    var body: some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let selected = localSelectionFrame(in: bounds)
            let bar = CaptureOverlayAccessoryLayout.frame(
                selection: selected,
                bounds: bounds,
                preferredSize: RecordingOptionsBar.preferredSize(for: outputFormat)
            )

            ZStack(alignment: .topLeading) {
                Color.clear

                RecordingOptionsBar(
                    settings: settings,
                    targetLabel: targetLabel,
                    initialOptions: initialOptions,
                    compact: RecordingOptionsBar.usesCompactLayout(width: bar.width),
                    onFormatChange: { outputFormat = $0 },
                    onStart: onStart,
                    onCancel: onCancel
                )
                .frame(width: bar.width, height: bar.height, alignment: .topLeading)
                .position(x: bar.midX, y: bar.midY)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: outputFormat)
            }
            .onExitCommand(perform: onCancel)
        }
    }

    private func localSelectionFrame(in bounds: CGRect) -> CGRect {
        RegionCaptureGeometry
            .globalCocoaRectToLocalFlipped(selectionFrame, screenFrame: screenFrame)
            .intersection(bounds)
            .standardized
    }
}
