import AppKit
import SwiftUI

/// Screenshots, Copy Text from Screen and the editors that follow a capture.
extension SelectionOverlayController {
    func triggerScreenshotCapture() {
        guard WindowDialogPresenter.canStartCapture() else { return }
        guard !isCaptureSurfaceActive else { NSSound.beep(); return }
        hideToolbar(animated: false)
        // Invoked from the menu bar: give the menu's own dismissal fade time to finish
        // before the displays are frozen.
        beginUnifiedScreenshotCapture(anchorRect: nil, snapshotDelay: 0.2)
    }

    func triggerScrollingScreenshotCapture() {
        guard WindowDialogPresenter.canStartCapture() else { return }
        guard !isCaptureSurfaceActive else { NSSound.beep(); return }
        hideToolbar()
        showScreenshotChooser(anchorRect: nil, initialMode: .scrolling)
    }

    func triggerScreenshotShortcut() {
        guard WindowDialogPresenter.canStartCapture() else { return }
#if DEBUG
        if writeE2EHotkeyMarkerIfNeeded(kind: "screenshot") { return }
#endif
        guard !isCaptureSurfaceActive else { NSSound.beep(); return }
        // The wait before the displays are frozen is only for our own panels to go away.
        let snapshotDelay = hasPanelsInTheWay ? CaptureOverlayController.defaultSnapshotDelay : 0
        hideToolbar(animated: false)
        guard ScreenCapturePermission.isTrusted else {
            showScreenshotChooser(anchorRect: nil, initialMode: screenshotCaptureMode(from: settings.screenshotDefaultMode))
            return
        }
        beginUnifiedScreenshotCapture(anchorRect: nil, snapshotDelay: snapshotDelay)
    }

    // MARK: Copy Text from Screen

    /// Pick an area, read it on this Mac, and put its text on the clipboard.
    func triggerScreenText(snapshotDelay: TimeInterval = CaptureOverlayController.defaultSnapshotDelay) {
        guard WindowDialogPresenter.canStartCapture() else { return }
        guard !isCaptureSurfaceActive else { NSSound.beep(); return }
        hideToolbar(animated: false)
        closeScreenTextHUD()
        guard ScreenCapturePermission.isTrusted else {
            _ = ScreenCapturePermission.requestPrompt()
            showScreenTextHUD(beside: CGRect(origin: NSEvent.mouseLocation, size: .zero)).showPermissionNeeded()
            return
        }
        hidePopup(animated: false)
        captureOverlayController?.cancel()
        returnAfterCapture = nil
        let controller = CaptureOverlayController(screenCaptureService: screenCaptureService, settings: settings, macOCRService: macOCRService)
        captureOverlayController = controller
        controller.onPick = { [weak self] document, area in
            self?.captureOverlayController = nil
            self?.copyText(in: document, beside: area)
        }
        controller.beginScreenshot(
            policy: .any,
            snapshotDelay: snapshotDelay,
            onError: { [weak self] message in
                self?.captureOverlayController = nil
                self?.showScreenshotError(message, anchorRect: nil)
            },
            onCancel: { [weak self, weak controller] in
                self?.captureOverlayController = nil
                self?.captureEnded(controller)
            }
        )
    }

    func copyText(in document: ScreenshotDocument, beside area: CGRect, pasteboard: NSPasteboard = .general) {
        var options = OCROptions.default
        options.recognitionLevel = settings.ocrRecognitionLevel
        options.languageHints = settings.ocrLanguageHints
        options.usesLanguageCorrection = settings.ocrUseLanguageCorrection
        showScreenTextHUD(beside: area)
            .start(document, reader: ScreenTextReader(ocr: macOCRService), options: options, pasteboard: pasteboard)
    }

    @discardableResult
    func showScreenTextHUD(beside area: CGRect) -> ScreenTextHUDModel {
        closeScreenTextHUD()
        let model = ScreenTextHUDModel()
        model.onClose = { [weak self] in self?.closeScreenTextHUD() }
        model.onEdit = { [weak self] text in
            self?.closeScreenTextHUD()
            self?.showTextToolsPopup(for: TextSelection(text: text, anchorRect: nil, appName: nil, bundleID: nil, pid: nil))
        }
        model.onOpenLink = { [weak self] url in
            self?.closeScreenTextHUD()
            NSWorkspace.shared.open(url)
        }
        model.onRetry = { [weak self] in self?.triggerScreenText() }
        model.onOpenPermission = { [weak self] in
            self?.closeScreenTextHUD()
            ScreenCapturePermission.openSettings()
        }
        let panel = ScreenTextHUDPanel(model: model, settings: settings)
        let resizing = model.$state.receive(on: RunLoop.main).sink { [weak panel] _ in panel?.place(beside: area) }
        panel.place(beside: area)
        panel.orderFrontRegardless()
        screenTextHUD = (panel, model, resizing)
        return model
    }

    private func closeScreenTextHUD() {
        screenTextHUD?.model.cancel()
        screenTextHUD?.panel.orderOut(nil)
        screenTextHUD = nil
    }

    func beginUnifiedScreenshotCapture(
        anchorRect: CGRect?,
        policy: CaptureSelectionPolicy = .any,
        snapshotDelay: TimeInterval = CaptureOverlayController.defaultSnapshotDelay,
        scrollCaptureOnSelection: Bool = false
    ) {
        guard WindowDialogPresenter.canStartCapture() else { return }
#if DEBUG
        if let area = e2eRegionArea() {
            Task { await self.captureArea(area, anchorRect: anchorRect) }
            return
        }
#endif
        hidePopup(animated: false)
        captureOverlayController?.cancel()
        returnAfterCapture = nil
        let controller = CaptureOverlayController(
            screenCaptureService: screenCaptureService,
            settings: settings,
            macOCRService: macOCRService
        )
        captureOverlayController = controller
        controller.onScrollCaptureFinished = { [weak self] document in
            self?.captureOverlayController = nil
            self?.showScreenshotEditor(document: document, anchorRect: anchorRect)
        }
        keepDrawings(of: controller)
        controller.beginScreenshot(
            policy: policy,
            snapshotDelay: snapshotDelay,
            scrollCaptureOnSelection: scrollCaptureOnSelection,
            onError: { [weak self] message in
                self?.captureOverlayController = nil
                self?.showScreenshotError(message, anchorRect: anchorRect)
            },
            onCancel: { [weak self, weak controller] in
                self?.captureOverlayController = nil
                self?.captureEnded(controller)
            }
        )
    }

    func keepDrawings(of controller: CaptureOverlayController) {
        controller.onPin = { [weak self] document, image, frame in self?.pinScreenshot(document, image: image, frame: frame) }
        controller.onDrawingClosed = { [weak self] document in
            ClosedTools.shared.add("Screenshot", replacesSame: true, keepFor: ClosedTools.screenshotLifetime) {
                self?.showScreenshotEditor(document: document, anchorRect: nil)
            }
        }
    }

    /// Starts a capture from a window that has to get out of the way, and brings it
    /// back when the capture is given up before anything was picked.
    func captureFromWindow(hide: () -> Void, show: @escaping () -> Void, start: () -> Void) {
        guard WindowDialogPresenter.canStartCapture() else { return }
        guard !isCaptureSurfaceActive else { NSSound.beep(); return }
        hide()
        start()
        if captureOverlayController != nil { returnAfterCapture = show }
    }

    func captureEnded(_ controller: CaptureOverlayController?) {
        let back = returnAfterCapture
        returnAfterCapture = nil
        if controller?.didSelect == false { back?() }
    }

    private func showScreenshotChooser(anchorRect: CGRect?, initialMode: ScreenshotCaptureMode? = nil) {
        let viewModel = ScreenshotCaptureChooserViewModel()
        viewModel.onClose = { [weak self] in self?.hidePopup() }
        viewModel.onCaptureArea = { [weak self] in self?.beginAreaCapture(anchorRect: anchorRect) }
        viewModel.onCaptureWindow = { [weak self] in self?.beginWindowCapture(anchorRect: anchorRect) }
        viewModel.onCaptureScreen = { [weak self] in self?.beginScreenCapture(anchorRect: anchorRect) }
        viewModel.onCaptureScrolling = { [weak self] in self?.beginScrollingAreaCapture(anchorRect: anchorRect) }
        let view = ScreenshotCaptureChooserView(viewModel: viewModel, initialMode: initialMode)
        present(
            view,
            size: ScreenshotCaptureChooserView.preferredSize,
            anchorRect: anchorRect,
            minimizedIcon: "camera.viewfinder",
            minimizedTitle: "Screenshot"
        )
    }

    private func screenshotCaptureMode(from mode: ScreenshotDefaultMode) -> ScreenshotCaptureMode {
        switch mode {
        case .area: return .area
        case .window: return .window
        case .screen: return .screen
        case .scrolling: return .scrolling
        }
    }

    func beginAreaCapture(anchorRect: CGRect?) {
        beginUnifiedScreenshotCapture(anchorRect: anchorRect, policy: .areaOnly)
    }

    func beginWindowCapture(anchorRect: CGRect?) {
        beginUnifiedScreenshotCapture(anchorRect: anchorRect, policy: .windowOnly)
    }

    func beginScreenCapture(anchorRect: CGRect?) {
        beginUnifiedScreenshotCapture(anchorRect: anchorRect, policy: .displayOnly)
    }

    func beginScrollingAreaCapture(anchorRect: CGRect?) {
        beginUnifiedScreenshotCapture(anchorRect: anchorRect, policy: .areaOrWindow, scrollCaptureOnSelection: true)
    }

    private func captureArea(_ area: CaptureArea, anchorRect: CGRect?) async {
        do {
            let document = try await screenCaptureService.capture(
                .area(area),
                options: CaptureOptions(includeCursor: settings.screenshotIncludeCursor, hideBelloBoxWindows: true, delayAfterHidingOverlays: 0.05)
            )
            showScreenshotOverlayEditor(document: document, frame: area.cocoaRect)
        } catch {
            showScreenshotError(error.localizedDescription, anchorRect: anchorRect)
        }
    }

    private func showWindowPicker(anchorRect: CGRect?) {
        let viewModel = WindowCapturePickerViewModel(service: screenCaptureService)
        viewModel.onCancel = { [weak self] in self?.hidePopup() }
        viewModel.onSelect = { [weak self] window in
            self?.hidePopup()
            Task { await self?.captureWindow(window, anchorRect: anchorRect, preferInlineFrame: window.frame) }
        }
        let view = WindowCapturePickerView(viewModel: viewModel)
        present(
            view,
            size: WindowCapturePickerView.preferredSize,
            anchorRect: anchorRect,
            minimizedIcon: "macwindow",
            minimizedTitle: "Window Capture",
            onDismiss: { viewModel.cancelLoad() }
        )
    }

    private func captureWindow(_ window: CaptureWindow, anchorRect: CGRect?, preferInlineFrame: CGRect? = nil) async {
        do {
            let document = try await screenCaptureService.capture(
                .window(window),
                options: CaptureOptions(includeCursor: settings.screenshotIncludeCursor, hideBelloBoxWindows: true, delayAfterHidingOverlays: 0.05)
            )
            if let frame = preferInlineFrame {
                showScreenshotOverlayEditor(document: document, frame: frame)
            } else {
                showScreenshotEditor(document: document, anchorRect: anchorRect)
            }
        } catch {
            showScreenshotError(error.localizedDescription, anchorRect: anchorRect)
        }
    }

    private func showScreenshotOverlayEditor(document: ScreenshotDocument, frame: CGRect) {
        guard WindowDialogPresenter.canStartCapture() else { return }
        hidePopup()
        let viewModel = ScreenshotPopupViewModel(
            document: document,
            settings: settings,
            macOCRService: macOCRService
        )
        let controller = ScreenshotOverlayEditorController()
        viewModel.onClose = { [weak self, weak controller] in
            controller?.closeFromViewModel()
            if self?.screenshotOverlayEditorController === controller {
                self?.screenshotOverlayEditorController = nil
            }
        }
        if controller.show(viewModel: viewModel, captureFrame: frame, settings: settings) {
            screenshotOverlayEditorController = controller
        }
    }

    func hideScreenshotOverlayEditor() {
        screenshotOverlayEditorController?.close()
        screenshotOverlayEditorController = nil
    }

    func showScreenshotEditor(document: ScreenshotDocument, anchorRect: CGRect?) {
        let viewModel = ScreenshotPopupViewModel(
            document: document,
            settings: settings,
            macOCRService: macOCRService
        )
        showScreenshotEditor(viewModel, anchorRect: anchorRect)
    }

    func showScreenshotEditor(_ viewModel: ScreenshotPopupViewModel, anchorRect: CGRect?) {
        viewModel.onClose = { [weak self] in self?.hidePopup() }
        viewModel.onPin = { [weak self, weak viewModel] document, image in
            self?.pinScreenshot(document, image: image, frame: nil, near: viewModel?.hostWindow?.screen)
        }
        let view = ScreenshotPopupView(
            viewModel: viewModel,
            onMinimize: { [weak self] in self?.minimizePopup() }
        )
        present(
            view,
            size: ScreenshotPopupView.preferredSize,
            minimumSize: ScreenshotPopupView.minimumSize,
            anchorRect: anchorRect,
            minimizedIcon: "camera.viewfinder",
            minimizedTitle: "Screenshot",
            onDismiss: { viewModel.close() },
            minimizable: true,
            onClose: { [weak self] in
                // The question about unsaved edits needs the full window.
                self?.restorePopup()
                viewModel.requestClose()
            },
            onCopy: { viewModel.copyRenderedImage() },
            onEditKey: { viewModel.handleEditKey($0) },
            reopen: { [weak self] in
                guard viewModel.isWorthReopening else { return nil }
                return {
                    viewModel.prepareToReopen()
                    self?.showScreenshotEditor(viewModel, anchorRect: anchorRect)
                }
            }
        )
    }

    func pinScreenshot(_ document: ScreenshotDocument, image: CGImage, frame: CGRect?, near screen: NSScreen? = nil) {
        PinnedScreenshots.shared.pin(image, scale: max(1, document.scale), name: ImageExportService.fileName(for: document), frame: frame, near: screen) { [weak self] in
            self?.showScreenshotEditor(document: document, anchorRect: nil)
        }
    }

    func showScreenshotError(_ message: String, anchorRect: CGRect?) {
        let viewModel = ScreenshotCaptureChooserViewModel()
        viewModel.errorMessage = message
        viewModel.onClose = { [weak self] in self?.hidePopup() }
        viewModel.onCaptureArea = { [weak self] in self?.beginAreaCapture(anchorRect: anchorRect) }
        viewModel.onCaptureWindow = { [weak self] in self?.beginWindowCapture(anchorRect: anchorRect) }
        viewModel.onCaptureScreen = { [weak self] in self?.beginScreenCapture(anchorRect: anchorRect) }
        viewModel.onCaptureScrolling = { [weak self] in self?.beginScrollingAreaCapture(anchorRect: anchorRect) }
        let view = ScreenshotCaptureChooserView(viewModel: viewModel)
        present(
            view,
            size: ScreenshotCaptureChooserView.preferredSize,
            anchorRect: anchorRect,
            minimizedIcon: "camera.viewfinder",
            minimizedTitle: "Screenshot"
        )
    }
}
