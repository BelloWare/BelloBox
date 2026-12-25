import AppKit
import SwiftUI

/// Recording: permissions, picking what to record, the countdown and HUD, and the review.
extension SelectionOverlayController {
    /// `options` come from the palette's recording preview; the capture
    /// overlay starts from them instead of the saved defaults.
    func triggerRecording(options: RecordingOptions? = nil) {
        guard WindowDialogPresenter.canStartCapture() else { return }
#if DEBUG
        if writeE2EHotkeyMarkerIfNeeded(kind: "recording") { return }
#endif
        guard !isCaptureSurfaceActive else { NSSound.beep(); return }
        hideToolbar()
        beginUnifiedRecordingCapture(anchorRect: nil, options: options)
    }

    func stopRecording() {
        recordingCoordinator.stop()
    }

    private func prepareRecording(options: RecordingOptions, anchorRect: CGRect?, start: @escaping (RecordingOptions) -> Void) {
        let permissions = recordingCoordinator.permissionState(options: options)
        if shouldShowRecordingPermissions(permissions, options: options) {
            showRecordingPermissions(permissions: permissions, options: options, anchorRect: anchorRect, start: start)
            return
        }
        start(options)
    }

    private func shouldShowRecordingPermissions(_ permissions: RecordingPermissionState, options: RecordingOptions) -> Bool {
        if !permissions.canRecordVideo { return true }
        if options.audioSource.includesMicrophone, permissions.microphone != .granted { return true }
        if (options.clickOverlayMode.isEnabled || options.keystrokeMode != .off), permissions.inputMonitoring != .granted { return true }
        if options.keystrokeMode == .allKeys, permissions.accessibility != .granted { return true }
        return false
    }

    private func showRecordingPermissions(
        permissions: RecordingPermissionState,
        options: RecordingOptions,
        anchorRect: CGRect?,
        start: @escaping (RecordingOptions) -> Void
    ) {
        let view = RecordingPermissionView(
            permissions: permissions,
            options: options,
            onRequestScreenRecording: {
                _ = ScreenCapturePermission.requestPrompt()
                ScreenCapturePermission.openSettings()
            },
            onRequestMicrophone: {
                Task { _ = await MicrophonePermission.request() }
            },
            onRequestInputMonitoring: {
                _ = InputMonitoringPermission.request()
            },
            onOpenAccessibility: {
                AccessibilityService.requestPermissionPrompt()
                AccessibilityService.openAccessibilitySettings()
            },
            onContinueWithoutOptional: { [weak self] in
                guard let self else { return }
                let sanitized = self.recordingOptionsByRemovingUnavailableOptionalFeatures(options, permissions: RecordingPermissionState.current(options: options))
                self.hidePopup()
                self.prepareRecording(options: sanitized, anchorRect: anchorRect, start: start)
            },
            onCancel: { [weak self] in
                self?.recordingCoordinator.cancel()
                self?.hidePopup()
            }
        )
        present(
            view,
            size: RecordingPermissionView.preferredSize,
            anchorRect: anchorRect,
            minimizedIcon: "record.circle",
            minimizedTitle: "Recording Permissions"
        )
    }

    private func recordingOptionsByRemovingUnavailableOptionalFeatures(
        _ options: RecordingOptions,
        permissions: RecordingPermissionState
    ) -> RecordingOptions {
        var sanitized = options
        if permissions.microphone != .granted {
            switch sanitized.audioSource {
            case .microphone:
                sanitized.audioSource = .none
            case .microphoneAndSystemAudio:
                sanitized.audioSource = .systemAudio
            case .none, .systemAudio:
                break
            }
        }
        if permissions.inputMonitoring != .granted {
            sanitized.clickOverlayMode = .off
            sanitized.keystrokeMode = .off
        }
        if permissions.accessibility != .granted, sanitized.keystrokeMode == .allKeys {
            sanitized.keystrokeMode = .shortcutsOnly
        }
        return sanitized
    }

    private func recordingTarget(for area: CaptureArea) -> RecordingTarget? {
        guard let screen = area.displayID.flatMap(screen(for:)) ?? ScreenCoordinateSpace.displayForCocoaRect(area.cocoaRect),
              let displayID = ScreenCoordinateSpace.displayID(for: screen)
        else { return nil }
        return .area(displayID: displayID, rectInScreenPoints: area.cocoaRect)
    }

    private func recordingTarget(for window: CaptureWindow) -> RecordingTarget {
        .window(
            windowID: CGWindowID(window.windowID),
            displayID: window.frame.flatMap { ScreenCoordinateSpace.displayForCocoaRect($0).flatMap(ScreenCoordinateSpace.displayID(for:)) },
            frameInScreenPoints: window.frame
        )
    }

    private func recordingTarget(for selection: CaptureSelection) -> RecordingTarget? {
        switch selection {
        case let .area(area):
            return recordingTarget(for: area)
        case let .window(window):
            return recordingTarget(for: window)
        case let .display(display):
            return .display(displayID: display.displayID)
        }
    }

    func beginUnifiedRecordingCapture(anchorRect: CGRect?, options: RecordingOptions? = nil) {
        guard WindowDialogPresenter.canStartCapture() else { return }
        let options = options ?? settings.recordingOptions
        let permissions = recordingCoordinator.permissionState(options: options)
        guard permissions.canRecordVideo else {
            showRecordingPermissions(permissions: permissions, options: options, anchorRect: anchorRect) { [weak self] sanitized in
                self?.beginUnifiedRecordingCapture(anchorRect: anchorRect, options: sanitized)
            }
            return
        }

        recordingCoordinator.showRecordingChooser(anchor: anchorRect)
        hidePopup(animated: false)
        captureOverlayController?.cancel()
        returnAfterCapture = nil
        let controller = CaptureOverlayController(
            screenCaptureService: screenCaptureService,
            settings: settings,
            macOCRService: macOCRService
        )
        captureOverlayController = controller
        controller.beginRecording(
            initialOptions: options,
            onRecord: { [weak self] selection, chosenOptions in
                guard let self else { return }
                self.captureOverlayController = nil
                guard let target = self.recordingTarget(for: selection) else {
                    self.showRecordingError("No display could be found for this recording target.", anchorRect: anchorRect)
                    return
                }
                if case let .area(_, rect) = target { self.recordingOutline.area = rect } else { self.recordingOutline.area = nil }
                self.prepareRecording(options: chosenOptions, anchorRect: anchorRect) { preparedOptions in
                    Task { await self.recordingCoordinator.start(target: target, options: preparedOptions) }
                }
            },
            onError: { [weak self] message in
                self?.captureOverlayController = nil
                self?.showRecordingError(message, anchorRect: anchorRect)
            },
            onCancel: { [weak self, weak controller] in
                self?.captureOverlayController = nil
                self?.recordingCoordinator.cancel()
                self?.captureEnded(controller)
            }
        )
    }

    func handleRecordingState(_ state: RecordingState) {
        recordingOutline.update(for: state)
        switch state {
        case let .countingDown(seconds):
            let view = RecordingCountdownView(secondsRemaining: seconds) { [weak self] in
                self?.recordingCoordinator.cancel()
                self?.hidePopup()
            }
            present(
                view,
                size: recordingCountdownSize(),
                anchorRect: nil,
                minimizedIcon: "record.circle",
                minimizedTitle: "Recording",
                onDismiss: { [weak self] in self?.recordingCoordinator.cancel() },
                runExistingDismissAction: false,
                onClose: { [weak self] in
                    self?.recordingCoordinator.cancel()
                    self?.hidePopup()
                }
            )
        case let .recording(runtime):
            let view = RecordingHUDView(
                runtime: runtime,
                isPaused: false,
                onPauseResume: { [weak self] in self?.recordingCoordinator.pause() },
                onStop: { [weak self] in self?.recordingCoordinator.stop() },
                onInputOverlaysChange: { [weak self] clicks, keys in
                    self?.recordingCoordinator.updateInputOverlays(clicks: clicks, keys: keys)
                }
            )
            present(
                view,
                size: recordingHUDSize(),
                anchorRect: CGRect(origin: NSEvent.mouseLocation, size: .zero),
                minimizedIcon: "record.circle",
                minimizedTitle: "Recording",
                runExistingDismissAction: false,
                onClose: { NSSound.beep() } // stopping is explicit
            )
        case let .paused(runtime):
            let view = RecordingHUDView(
                runtime: runtime,
                isPaused: true,
                onPauseResume: { [weak self] in self?.recordingCoordinator.resume() },
                onStop: { [weak self] in self?.recordingCoordinator.stop() },
                onInputOverlaysChange: { [weak self] clicks, keys in
                    self?.recordingCoordinator.updateInputOverlays(clicks: clicks, keys: keys)
                }
            )
            present(
                view,
                size: recordingHUDSize(),
                anchorRect: CGRect(origin: NSEvent.mouseLocation, size: .zero),
                minimizedIcon: "record.circle",
                minimizedTitle: "Recording",
                runExistingDismissAction: false,
                onClose: { NSSound.beep() } // stopping is explicit
            )
        case let .convertingToGIF(progress):
            // Progress ticks update the presented card; only the first tick presents it.
            if let model = conversionProgress, popupPanel != nil {
                model.progress = progress
                return
            }
            let model = RecordingConversionProgress(progress: progress)
            present(
                RecordingConversionView(model: model) { [weak self] in self?.recordingCoordinator.cancelGIFConversion() },
                size: RecordingConversionView.preferredSize,
                anchorRect: nil,
                minimizedIcon: "photo.stack",
                minimizedTitle: "Writing GIF",
                onDismiss: { [weak self] in self?.recordingCoordinator.cancelGIFConversion() },
                runExistingDismissAction: false,
                onClose: { [weak self] in self?.recordingCoordinator.cancelGIFConversion() }
            )
            conversionProgress = model
        case let .reviewing(url, warning, gif):
            showRecordingReview(url: url, warning: warning, gif: gif)
        case .finishing:
            present(
                RecordingFinishingView(),
                size: CGSize(width: 320, height: 190),
                anchorRect: nil,
                minimizedIcon: "record.circle",
                minimizedTitle: "Recording",
                runExistingDismissAction: false,
                onClose: { NSSound.beep() }
            )
        case let .failed(message):
            showRecordingError(message, anchorRect: nil)
        case .idle, .requestingPermissions, .choosingTarget:
            break
        }
    }

    /// Offers a recording that a crash or a power cut ended, once.
    func offerInterruptedRecording() {
        // Not in tests or review fixtures, and not while another copy may be recording.
        guard NSClassFromString("XCTestCase") == nil, popupPanel == nil,
              !ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("BELLOBOX_E2E_") }),
              let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).count == 1 else { return }
        let start = Date()
        Task { [weak self] in
            guard let url = await RecordingRecovery.recover(before: start) else { return }
            let show = { [weak self] in
                self?.showRecordingReview(url: url, warning: "Bello Box closed before this recording was finished. The last few seconds may be missing.", gif: nil) ?? ()
            }
            if let self, !self.recordingCoordinator.isRecording, self.popupPanel == nil { show() } else { ClosedTools.shared.add("Recording", reopen: show) }
        }
    }

    private func showRecordingReview(url: URL, recording: URL? = nil, warning: String?, gif: URL?) {
        let viewModel = RecordingReviewViewModel(fileURL: url, recordingURL: recording, recoveryWarning: warning, gifURL: gif, gifOptions: settings.gifExportOptions)
        recordingReview = viewModel
        viewModel.onClose = { [weak self] in self?.hidePopup() }
        let view = RecordingReviewView(viewModel: viewModel)
        present(
            view,
            size: RecordingReviewView.preferredSize,
            anchorRect: nil,
            minimizedIcon: "play.rectangle",
            minimizedTitle: "Recording",
            onDismiss: { viewModel.cancelGIFExport() },
            runExistingDismissAction: false,
            onClose: { viewModel.close() },
            onSpace: { viewModel.player.togglePlayback() },
            onCopy: { if viewModel.hasGIF { viewModel.copyGIFFile() } else { viewModel.copyFile() } },
            // The movie is still in the temporary folder: closing by accident must not lose it.
            reopen: { [weak self] in
                viewModel.hasUnsavedMovie ? {
                    self?.showRecordingReview(url: viewModel.fileURL, recording: viewModel.recordingURL, warning: warning, gif: viewModel.gifURL)
                } : nil
            }
        )
    }

    private func recordingCountdownSize() -> CGSize {
        RecordingPrivacyNotice.secureFieldRedactionWarning(accessibilityTrusted: AccessibilityService.isTrusted) == nil
            ? CGSize(width: 320, height: 240)
            : CGSize(width: 340, height: 280)
    }

    private func recordingHUDSize() -> CGSize {
        RecordingHUDView.preferredSize
    }

    private func showRecordingError(_ message: String, anchorRect: CGRect?) {
        let view = RecordingErrorView(message: message) { [weak self] in
            self?.recordingCoordinator.cancel()
            self?.hidePopup()
        }
        present(
            view,
            size: CGSize(width: 420, height: 220),
            anchorRect: anchorRect,
            minimizedIcon: "record.circle",
            minimizedTitle: "Recording",
            onDismiss: { [weak self] in self?.recordingCoordinator.cancel() }
        )
    }

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { ScreenCoordinateSpace.displayID(for: $0) == displayID }
    }
}
