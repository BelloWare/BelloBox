#if DEBUG
import AppKit
import SwiftUI

/// Review fixtures and end-to-end hooks (`BELLOBOX_E2E_…`). Never compiled into a release.
extension SelectionOverlayController {
    func runE2EHooksIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        if runTranscriptionFixture(env) { return }
        if let format = env["BELLOBOX_E2E_RECORDING_OPTIONS"], !format.isEmpty {
            let defaults = UserDefaults(suiteName: "BelloBox.DesignPreview")!
            defaults.removePersistentDomain(forName: "BelloBox.DesignPreview")
            let previewSettings = AppSettings(defaults: defaults)
            var options = RecordingOptions.default
            if format.hasPrefix("gif") { options.outputFormat = .gif }
            let compact = format.hasSuffix("compact")
            let view = RecordingOptionsBar(settings: previewSettings, targetLabel: "Selected area · 1280 × 720",
                initialOptions: options, compact: compact,
                onFormatChange: { [weak self] format in
                    // Follow the picker like the capture overlay does, so the card is never left with an empty band.
                    guard !compact else { return }
                    self?.resizePopup(to: RecordingOptionsBar.preferredSize(for: format))
                },
                onStart: { [weak self] _ in self?.hidePopup() },
                onCancel: { [weak self] in self?.hidePopup() })
            let size = compact ? CGSize(width: RecordingOptionsBar.minimumWidth, height: 460) : RecordingOptionsBar.preferredSize(for: options.outputFormat)
            present(view, size: size, anchorRect: nil,
                minimizedIcon: "record.circle", minimizedTitle: "Recording setup")
            return
        }
        if let mode = env["BELLOBOX_E2E_RECORDING_HUD"], !mode.isEmpty {
            recordingOutline.area = e2eRegionArea()?.cocoaRect
            openE2ERecordingHUDDemo(mode: mode)
            return
        }
        if let directory = env["BELLOBOX_E2E_WRITE_SYNTHETIC_ASSETS"], !directory.isEmpty {
            Task { @MainActor in
                await Self.writeE2ESyntheticAssets(to: directory)
                self.e2eQuitIfRequested()
            }
            return
        }
        if let path = env["BELLOBOX_E2E_RECORDING_REVIEW_FILE"] {
            let gif = env["BELLOBOX_E2E_RECORDING_REVIEW_GIF"].map { URL(fileURLWithPath: $0) }
            handleRecordingState(.reviewing(URL(fileURLWithPath: path), warning: env["BELLOBOX_E2E_RECORDING_REVIEW_WARNING"], gif: gif))
            return
        }
        if let value = env["BELLOBOX_E2E_VIDEO_TO_GIF"], !value.isEmpty {
            openVideoToGIF(preloading: value == "1" ? nil : URL(fileURLWithPath: value))
            return
        }
        if let path = env["BELLOBOX_E2E_CONVERTING_GIF"], !path.isEmpty {
            handleRecordingState(.convertingToGIF(progress: Double(path) ?? 0.42))
            return
        }
        if let text = env["BELLOBOX_E2E_QR_TEXT"] {
            showQRPopup(for: TextSelection(text: text, anchorRect: nil, appName: nil, bundleID: nil, pid: nil))
            return
        }
        // Reads an image file as if it had been selected, onto a private clipboard.
        if let path = env["BELLOBOX_E2E_SCREEN_TEXT"], let screen = NSScreen.main {
            let area = CGRect(x: screen.frame.midX - 200, y: screen.frame.midY, width: 400, height: 160)
            if let image = Self.cgImage(at: path) {
                copyText(in: ScreenshotDocument(baseImage: image, scale: 2, source: .importedClipboard), beside: area,
                         pasteboard: NSPasteboard(name: .init("BelloBox.ScreenTextPreview")))
            } else {
                showScreenTextHUD(beside: area).showPermissionNeeded()
            }
            return
        }
        if let text = env["BELLOBOX_E2E_TEXT_TOOLS_TEXT"] {
            showTextToolsPopup(for: TextSelection(text: text, anchorRect: nil, appName: nil, bundleID: nil, pid: nil))
            return
        }
        if let text = env["BELLOBOX_E2E_AI_PREVIEW_TEXT"] {
            showAIPopup(for: TextSelection(text: text, anchorRect: nil, appName: nil, bundleID: nil, pid: nil))
            return
        }
        if runRealScreenshotE2EHookIfNeeded() { return }
        if runRealRecordingE2EHookIfNeeded() { return }
        runScreenshotE2EHooksIfNeeded()
    }

    /// The recording HUD with a synthetic runtime: `mode` is "recording", "paused",
    /// "gif" (GIF badge), or "hidden" (secure field currently hidden). Pause and the
    /// input menu update the local state; Stop just closes.
    private func openE2ERecordingHUDDemo(mode: String) {
        var runtime = RecordingRuntimeState(
            sessionID: RecordingSessionID(), startedAt: Date().addingTimeInterval(-83), targetDescription: "Area", elapsed: 83,
            isMicEnabled: mode != "gif", isSystemAudioEnabled: false, isInputOverlayEnabled: true, isSecureFieldHidden: mode == "hidden",
            clickOverlayMode: .ringsAndLabels, keystrokeMode: .shortcutsOnly, inputOverlayWarning: nil,
            outputFormat: mode == "gif" ? .gif : .movie
        )
        var paused = mode == "paused"
        func show() {
            recordingOutline.update(for: paused ? .paused(runtime) : .recording(runtime))
            let view = RecordingHUDView(
                runtime: runtime, isPaused: paused,
                onPauseResume: { paused.toggle(); show() },
                onStop: { [weak self] in self?.recordingOutline.update(for: .finishing); self?.hidePopup() },
                onInputOverlaysChange: { clicks, keys in
                    runtime.clickOverlayMode = clicks; runtime.keystrokeMode = keys
                    runtime.isInputOverlayEnabled = clicks.isEnabled || keys != .off
                    show()
                }
            )
            present(view, size: RecordingHUDView.preferredSize, anchorRect: CGRect(origin: NSEvent.mouseLocation, size: .zero), minimizedIcon: "record.circle",
                    minimizedTitle: "Recording", runExistingDismissAction: false)
        }
        show()
    }

    /// Writes deterministic review assets: `tall-page.png` (a stitched-looking page)
    /// and `sample.mov` (a short synthetic movie), for fixtures that need a file.
    private static func writeE2ESyntheticAssets(to directory: String) async {
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let image = SyntheticMediaFixture.tallPage(width: 900, height: 5200) {
            try? ImageExportService.pngData(from: image).write(to: root.appendingPathComponent("tall-page.png"), options: .atomic)
        }
        if let image = SyntheticMediaFixture.tallPage(width: 1200, height: 800) {
            try? ImageExportService.pngData(from: image).write(to: root.appendingPathComponent("screenshot.png"), options: .atomic)
        }
        _ = try? await SyntheticMediaFixture.writeMovie(to: root.appendingPathComponent("sample.mov"), size: CGSize(width: 640, height: 400), duration: 4, framesPerSecond: 20)
        _ = try? await SyntheticMediaFixture.writeMovie(to: root.appendingPathComponent("sample-portrait.mov"), size: CGSize(width: 360, height: 640), duration: 2, framesPerSecond: 15)
    }

    @discardableResult
    func writeE2EHotkeyMarkerIfNeeded(kind: String) -> Bool {
        if let debugCaptureRequest {
            debugCaptureRequest(kind)
            return true
        }
        let env = ProcessInfo.processInfo.environment
        let key = "BELLOBOX_E2E_\(kind.uppercased())_HOTKEY_MARKER"
        guard let path = env[key], !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let url = URL(fileURLWithPath: path)
        let payload = [
            "kind=\(kind)",
            "shownAt=\(Date().timeIntervalSince1970)",
            "frontmostBundle=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")",
            "accessibilityTrusted=\(AccessibilityService.isTrusted)",
            "selectedCharacterCount=\(accessibility.readSelection()?.text.count ?? 0)"
        ].joined(separator: "\n")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? payload.write(to: url, atomically: true, encoding: .utf8)
        return env["BELLOBOX_E2E_HOTKEY_MARKERS_ONLY"] == "1"
    }

    @discardableResult
    private func runRealScreenshotE2EHookIfNeeded() -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard let outputPath = env["BELLOBOX_E2E_REAL_SCREENSHOT_OUTPUT"], !outputPath.isEmpty else { return false }
        let markerPath = env["BELLOBOX_E2E_REAL_SCREENSHOT_MARKER"]

        Task { @MainActor in
            var markerLines: [String] = ["kind=real-screenshot"]
            do {
                guard ScreenCapturePermission.isTrusted else {
                    throw ScreenCaptureService.CaptureError.permissionDenied
                }
                let screens = NSScreen.screens
                guard !screens.isEmpty else {
                    throw ScreenCaptureService.CaptureError.noDisplayFound
                }

                markerLines += [
                    "status=success",
                    "displayCount=\(screens.count)",
                ]
                if let virtualDisplayStatus = Self.e2eVirtualDisplayStatusIfRequested() {
                    markerLines.append("virtualDisplay=\(virtualDisplayStatus)")
                }
                var primaryOutputPath = outputPath

                for (index, screen) in screens.enumerated() {
                    guard let displayID = ScreenCoordinateSpace.displayID(for: screen),
                          let rect = e2eCaptureRect(on: screen, defaultSize: CGSize(width: 320, height: 200))
                    else {
                        throw ScreenCaptureService.CaptureError.noDisplayFound
                    }

                    let expectedColor = Self.e2eScreenshotColor(for: index)
                    showE2EScreenshotPulseWindow(in: rect, color: expectedColor)
                    defer { hideE2EScreenshotPulseWindow() }
                    try await Task.sleep(nanoseconds: 200_000_000)

                    let document = try await screenCaptureService.capture(
                        .area(CaptureArea(cocoaRect: rect, displayID: displayID)),
                        options: CaptureOptions(includeCursor: false, hideBelloBoxWindows: false, delayAfterHidingOverlays: 0)
                    )
                    let rendered = try AnnotationRenderer.render(document)
                    let displayOutputPath = Self.e2eDisplayOutputPath(basePath: outputPath, displayIndex: index, displayID: displayID)
                    if index == 0 {
                        primaryOutputPath = displayOutputPath
                    }
                    try Self.writePNG(rendered, to: displayOutputPath)

                    let expected = Self.e2eExpectedImageRect(for: rect, on: screen, displayID: displayID)
                    let dimensionsMatch = rendered.width == Int(expected.width) && rendered.height == Int(expected.height)
                    let expectedSample = RGBColorSample(expectedColor)
                    let averageSample = ImageColorAnalyzer.averageColor(rendered)
                    let colorDistance = averageSample?.distance(to: expectedSample) ?? .infinity
                    let contentMatches = colorDistance <= 0.25

                    markerLines += [
                        "display[\(index)].status=success",
                        "display[\(index)].displayID=\(displayID)",
                        "display[\(index)].screenFrame=\(Self.serialize(screen.frame))",
                        "display[\(index)].rect=\(Self.serialize(rect))",
                        "display[\(index)].scale=\(document.scale)",
                        "display[\(index)].expectedWidth=\(Int(expected.width))",
                        "display[\(index)].expectedHeight=\(Int(expected.height))",
                        "display[\(index)].imageWidth=\(rendered.width)",
                        "display[\(index)].imageHeight=\(rendered.height)",
                        "display[\(index)].dimensionMatches=\(dimensionsMatch)",
                        "display[\(index)].expectedColor=\(expectedSample.diagnosticString)",
                        "display[\(index)].averageColor=\(averageSample?.diagnosticString ?? "nil")",
                        "display[\(index)].colorDistance=\(Self.serialize(colorDistance))",
                        "display[\(index)].contentMatches=\(contentMatches)",
                        "display[\(index)].path=\(displayOutputPath)",
                        "display[\(index)].fileSize=\(Self.fileSize(at: displayOutputPath))",
                    ]

                    guard dimensionsMatch else {
                        throw ScreenCaptureService.CaptureError.captureFailed(
                            "Display \(displayID) produced \(rendered.width)x\(rendered.height), expected \(Int(expected.width))x\(Int(expected.height))."
                        )
                    }
                    guard contentMatches else {
                        throw ScreenCaptureService.CaptureError.captureFailed(
                            "Display \(displayID) content color did not match the E2E marker window."
                        )
                    }
                }

                Self.writeE2EMarker(
                    markerPath,
                    lines: markerLines + [
                        "path=\(primaryOutputPath)",
                        "fileSize=\(Self.fileSize(at: primaryOutputPath))",
                    ]
                )
            } catch {
                hideE2EScreenshotPulseWindow()
                let linesWithoutStatus = markerLines.filter { !$0.hasPrefix("status=") }
                Self.writeE2EMarker(
                    markerPath,
                    lines: linesWithoutStatus + [
                        "status=failure",
                        "error=\(error.localizedDescription)",
                    ]
                )
            }
            e2eQuitIfRequested()
        }
        return true
    }

    @discardableResult
    private func runRealRecordingE2EHookIfNeeded() -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard let outputPath = env["BELLOBOX_E2E_REAL_RECORDING_OUTPUT"], !outputPath.isEmpty else { return false }
        let markerPath = env["BELLOBOX_E2E_REAL_RECORDING_MARKER"]
        let duration = max(0.6, min(20, Double(env["BELLOBOX_E2E_RECORDING_DURATION"] ?? "") ?? 1.2))
        let showOwnPulse = env["BELLOBOX_E2E_RECORDING_OWN_PULSE"] == "1"

        Task { @MainActor in
            var engineForDiagnostics: RecordingEngine?
            do {
                guard ScreenCapturePermission.isTrusted else {
                    throw RecordingEngineError.permissionDenied
                }
                guard let screen = NSScreen.main,
                      let displayID = ScreenCoordinateSpace.displayID(for: screen),
                      let rect = e2eCaptureRect(on: screen, defaultSize: CGSize(width: 360, height: 220))
                else {
                    throw RecordingEngineError.noDisplayFound
                }

                let options = RecordingOptions(
                    audioSource: .none,
                    microphoneDeviceID: nil,
                    includeCursor: false,
                    clickOverlayMode: env["BELLOBOX_E2E_RECORDING_CLICKS"].flatMap(ClickOverlayMode.init(rawValue:)) ?? .off,
                    keystrokeMode: env["BELLOBOX_E2E_RECORDING_KEYS"].flatMap(KeystrokeCaptureMode.init(rawValue:)) ?? .off,
                    secureFieldRedactionMode: .strict,
                    quality: .compact,
                    countdownSeconds: 0,
                    excludeBelloBoxWindows: false,
                    excludesCurrentProcessAudio: true
                )
                let engine = RecordingEngine(
                    target: .area(displayID: displayID, rectInScreenPoints: rect),
                    options: options,
                    outputURL: URL(fileURLWithPath: outputPath)
                )
                engineForDiagnostics = engine

                if showOwnPulse {
                    showE2ERecordingPulseWindow(in: rect)
                }
                let runtime = try await engine.start()
                if env["BELLOBOX_E2E_RECORDING_DISABLE_INPUT_HALFWAY"] == "1" {
                    try await Task.sleep(nanoseconds: UInt64(duration * 500_000_000))
                    _ = engine.updateInputOverlays(clicks: .off, keys: .off)
                    try await Task.sleep(nanoseconds: UInt64(duration * 500_000_000))
                } else {
                    try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                }
                let movieURL = try await engine.stop()
                if showOwnPulse {
                    hideE2ERecordingPulseWindow()
                }
                Self.writeE2EMarker(
                    markerPath,
                    lines: [
                        "kind=real-recording",
                        "status=success",
                        "path=\(movieURL.path)",
                        "rect=\(Self.serialize(rect))",
                        "duration=\(duration)",
                        "target=\(runtime.targetDescription)",
                        "inputOverlaysStarted=\(runtime.isInputOverlayEnabled)",
                        "diagnostics=\(engine.diagnosticsSummary)",
                        "fileSize=\(Self.fileSize(at: movieURL.path))",
                    ]
                )
            } catch {
                if showOwnPulse {
                    hideE2ERecordingPulseWindow()
                }
                let diagnostics = engineForDiagnostics?.diagnosticsSummary ?? "none"
                let lines = [
                    "kind=real-recording",
                    "status=failure",
                    "error=\(error.localizedDescription)",
                    "diagnostics=\(diagnostics)",
                ]
                Self.writeE2EMarker(
                    markerPath,
                    lines: lines
                )
            }
            e2eQuitIfRequested()
        }
        return true
    }

    private func showE2ERecordingPulseWindow(in rect: CGRect) {
        hideE2ERecordingPulseWindow()
        let width = min(max(120, rect.width * 0.45), rect.width)
        let height = min(max(90, rect.height * 0.45), rect.height)
        let windowRect = CGRect(
            x: rect.midX - width / 2,
            y: rect.midY - height / 2,
            width: width,
            height: height
        )
        let window = NSWindow(
            contentRect: windowRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .floating
        window.isOpaque = true
        window.backgroundColor = .systemOrange
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.contentView = E2ERecordingPulseView(frame: CGRect(origin: .zero, size: windowRect.size))
        window.orderFrontRegardless()
        e2eRecordingPulseWindow = window
    }

    private func hideE2ERecordingPulseWindow() {
        e2eRecordingPulseWindow?.orderOut(nil)
        e2eRecordingPulseWindow = nil
    }

    private func showE2EScreenshotPulseWindow(in rect: CGRect, color: NSColor) {
        hideE2EScreenshotPulseWindow()
        let window = NSWindow(
            contentRect: rect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.ignoresMouseEvents = true
        window.isOpaque = true
        window.backgroundColor = color
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.contentView = E2ESolidColorView(color: color, frame: CGRect(origin: .zero, size: rect.size))
        window.orderFrontRegardless()
        window.displayIfNeeded()
        e2eScreenshotPulseWindow = window
    }

    private func hideE2EScreenshotPulseWindow() {
        e2eScreenshotPulseWindow?.orderOut(nil)
        e2eScreenshotPulseWindow = nil
    }

    private static func e2eScreenshotColor(for index: Int) -> NSColor {
        let colors = [
            NSColor(calibratedRed: 0.92, green: 0.12, blue: 0.18, alpha: 1),
            NSColor(calibratedRed: 0.10, green: 0.70, blue: 0.28, alpha: 1),
            NSColor(calibratedRed: 0.08, green: 0.32, blue: 0.92, alpha: 1),
            NSColor(calibratedRed: 0.90, green: 0.62, blue: 0.08, alpha: 1),
        ]
        return colors[index % colors.count]
    }

    private static func e2eVirtualDisplayStatusIfRequested() -> String? {
        guard ProcessInfo.processInfo.environment["BELLOBOX_E2E_VIRTUAL_DISPLAY"] == "1" else { return nil }
        let classNames = ["CGVirtualDisplay", "CGVirtualDisplayDescriptor", "CGVirtualDisplaySettings", "CGVirtualDisplayMode"]
        let missing = classNames.filter { NSClassFromString($0) == nil }
        if missing.isEmpty {
            let reason = "skipped(classesPresentPrivateAPIUnstable)"
            NSLog("Bello Box E2E virtual display \(reason)")
            return reason
        }
        let reason = "skipped(missing:\(missing.joined(separator: ",")))"
        NSLog("Bello Box E2E virtual display \(reason)")
        return reason
    }

    private func runScreenshotE2EHooksIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        if let path = env["BELLOBOX_E2E_FROZEN_OVERLAY_MARKER"], !path.isEmpty {
            openE2EFrozenScreenOverlay(markerPath: path)
            return
        }
        if let path = env["BELLOBOX_E2E_SCROLL_CAPTURE_MARKER"], !path.isEmpty {
            openE2EScrollCapture(markerPath: path)
            return
        }
        if let layout = env["BELLOBOX_E2E_SCROLL_HUD_DEMO"], !layout.isEmpty {
            openE2EScrollHUDDemo(compact: layout == "compact")
            return
        }
        if env["BELLOBOX_E2E_CAPTURE_OVERLAY_SIMULATED_DISPLAYS"] == "1" {
            openE2ESimulatedMultiDisplayCaptureOverlay()
            return
        }
        if let path = env["BELLOBOX_E2E_CAPTURE_OVERLAY_IMAGE"], !path.isEmpty {
            openE2ECaptureOverlay(path: path)
            return
        }
        if let path = env["BELLOBOX_E2E_SCROLL_FRAMES_DIR"], !path.isEmpty {
            Task { await openE2EScrollingFrames(path: path) }
            return
        }
        if let path = env["BELLOBOX_E2E_OCR_IMAGE"], !path.isEmpty {
            Task { await openE2EScreenshot(path: path, runOCR: true) }
            return
        }
        if let path = env["BELLOBOX_E2E_SCREENSHOT_IMAGE"], !path.isEmpty {
            Task { await openE2EScreenshot(path: path, runOCR: false) }
        }
    }

    func e2eRegionArea() -> CaptureArea? {
        guard let raw = ProcessInfo.processInfo.environment["BELLOBOX_E2E_REGION_RECT"] else { return nil }
        let parts = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard parts.count == 4 else { return nil }
        let rect = CGRect(x: CGFloat(parts[0]), y: CGFloat(parts[1]), width: CGFloat(parts[2]), height: CGFloat(parts[3]))
        return CaptureArea(cocoaRect: rect, displayID: ScreenCoordinateSpace.displayForCocoaRect(rect).flatMap(ScreenCoordinateSpace.displayID(for:)))
    }

    private func openE2EScreenshot(path: String, runOCR: Bool) async {
        guard let image = Self.cgImage(at: path) else { return }
        let scale = ProcessInfo.processInfo.environment["BELLOBOX_E2E_SCREENSHOT_SCALE"].flatMap(Double.init) ?? 1
        let document = ScreenshotDocument(baseImage: image, scale: CGFloat(scale), source: .importedClipboard)
        let viewModel = ScreenshotPopupViewModel(
            document: document,
            settings: settings,
            macOCRService: macOCRService
        )
        showScreenshotEditor(viewModel, anchorRect: nil)
        if runOCR { viewModel.runMacOCR() }
    }

    /// Drives the real snapshot-first screenshot overlay: a solid-color window per display
    /// must end up inside the frozen snapshot, and no overlay window may exist before the
    /// snapshots are taken (that ordering is what preserves hover states).
    private func openE2EFrozenScreenOverlay(markerPath: String) {
        Task { @MainActor in
            var markerLines: [String] = ["kind=frozen-overlay"]
            var pulseWindows: [NSWindow] = []
            do {
                guard ScreenCapturePermission.isTrusted else {
                    throw ScreenCaptureService.CaptureError.permissionDenied
                }
                let screens = NSScreen.screens
                guard !screens.isEmpty else {
                    throw ScreenCaptureService.CaptureError.noDisplayFound
                }

                var expectations: [(screen: NSScreen, displayID: CGDirectDisplayID, rect: CGRect, color: NSColor)] = []
                for (index, screen) in screens.enumerated() {
                    guard let displayID = ScreenCoordinateSpace.displayID(for: screen),
                          let rect = e2eCaptureRect(on: screen, defaultSize: CGSize(width: 320, height: 200))
                    else {
                        throw ScreenCaptureService.CaptureError.noDisplayFound
                    }
                    let color = Self.e2eScreenshotColor(for: index)
                    pulseWindows.append(Self.makeE2EPulseWindow(in: rect, color: color))
                    expectations.append((screen, displayID, rect, color))
                }
                try await Task.sleep(nanoseconds: 200_000_000)

                hidePopup()
                captureOverlayController?.cancel()
                let controller = CaptureOverlayController(
                    screenCaptureService: screenCaptureService,
                    settings: settings,
                    macOCRService: macOCRService
                )
                captureOverlayController = controller
                let overlayError = E2EErrorBox()
                let phaseBox = E2ESnapshotPhaseBox()
                controller.debugSnapshotPhaseObserver = { windowCount, snapshotCount in
                    phaseBox.windowCountWhenSnapshotsCompleted = windowCount
                    phaseBox.snapshotCountWhenCompleted = snapshotCount
                }
                let startedAt = Date()
                controller.beginScreenshot(
                    policy: .areaOnly,
                    onError: { overlayError.message = $0 },
                    onCancel: {}
                )
                let windowCountBeforeSnapshots = controller.debugOverlayWindowCount

                let deadline = Date().addingTimeInterval(15)
                while controller.debugOverlayWindowCount == 0, overlayError.message == nil, Date() < deadline {
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
                if let message = overlayError.message {
                    throw ScreenCaptureService.CaptureError.captureFailed(message)
                }
                guard controller.debugOverlayWindowCount > 0 else {
                    throw ScreenCaptureService.CaptureError.captureFailed("The frozen-screen overlay never appeared.")
                }
                let readyAfterMs = Int(Date().timeIntervalSince(startedAt) * 1000)
                let snapshots = controller.debugSnapshots

                markerLines += [
                    "status=success",
                    "displayCount=\(screens.count)",
                    "windowCountBeforeSnapshots=\(windowCountBeforeSnapshots)",
                    "windowCountWhenSnapshotsCompleted=\(phaseBox.windowCountWhenSnapshotsCompleted.map(String.init) ?? "unobserved")",
                    "snapshotCountWhenCompleted=\(phaseBox.snapshotCountWhenCompleted.map(String.init) ?? "unobserved")",
                    "windowCount=\(controller.debugOverlayWindowCount)",
                    "snapshotCount=\(snapshots.count)",
                    "overlayViewsWithSnapshot=\(controller.debugOverlayViewsWithSnapshotCount)",
                    "readyAfterMs=\(readyAfterMs)",
                ]

                for (index, expectation) in expectations.enumerated() {
                    guard let snapshot = snapshots.first(where: { $0.displayID == expectation.displayID }) else {
                        markerLines += [
                            "snapshot[\(index)].status=missing",
                            "snapshot[\(index)].displayID=\(expectation.displayID)",
                        ]
                        continue
                    }
                    let document = try screenCaptureService.displayDocument(
                        fromSnapshot: snapshot,
                        selectionCocoaRect: expectation.rect,
                        source: .area(rect: expectation.rect, displayID: expectation.displayID)
                    )
                    let rendered = try AnnotationRenderer.render(document)
                    let expected = Self.e2eExpectedImageRect(for: expectation.rect, on: expectation.screen, displayID: expectation.displayID)
                    let dimensionMatches = rendered.width == Int(expected.width) && rendered.height == Int(expected.height)
                    let expectedSample = RGBColorSample(expectation.color)
                    let averageSample = ImageColorAnalyzer.averageColor(rendered)
                    let colorDistance = averageSample?.distance(to: expectedSample) ?? .infinity
                    let contentMatches = colorDistance <= 0.25
                    markerLines += [
                        "snapshot[\(index)].status=success",
                        "snapshot[\(index)].displayID=\(expectation.displayID)",
                        "snapshot[\(index)].imageWidth=\(snapshot.image.width)",
                        "snapshot[\(index)].imageHeight=\(snapshot.image.height)",
                        "snapshot[\(index)].scale=\(snapshot.scale)",
                        "snapshot[\(index)].cropWidth=\(rendered.width)",
                        "snapshot[\(index)].cropHeight=\(rendered.height)",
                        "snapshot[\(index)].expectedWidth=\(Int(expected.width))",
                        "snapshot[\(index)].expectedHeight=\(Int(expected.height))",
                        "snapshot[\(index)].dimensionMatches=\(dimensionMatches)",
                        "snapshot[\(index)].expectedColor=\(expectedSample.diagnosticString)",
                        "snapshot[\(index)].averageColor=\(averageSample?.diagnosticString ?? "nil")",
                        "snapshot[\(index)].colorDistance=\(Self.serialize(colorDistance))",
                        "snapshot[\(index)].contentMatches=\(contentMatches)",
                    ]
                }
                controller.cancel()
                captureOverlayController = nil
            } catch {
                captureOverlayController?.cancel()
                captureOverlayController = nil
                let linesWithoutStatus = markerLines.filter { !$0.hasPrefix("status=") }
                markerLines = linesWithoutStatus + [
                    "status=failure",
                    "error=\(error.localizedDescription)",
                ]
            }
            for window in pulseWindows {
                window.orderOut(nil)
            }
            Self.writeE2EMarker(markerPath, lines: markerLines)
            e2eQuitIfRequested()
        }
    }

    /// Drives scroll-to-capture three ways against a tall, uniquely textured document in
    /// Bello Box's own scroll view: programmatic scrolling through the engine, the engine's
    /// auto-scroll (synthetic wheel events), and the full overlay path (frozen snapshot →
    /// editor → scroll mode). Each result must match the scrolled range and keep the
    /// coloured bands in order.
    private func openE2EScrollCapture(markerPath: String) {
        Task { @MainActor in
            var markerLines: [String] = ["kind=scroll-capture"]
            var fixture: E2EScrollFixtureWindow?
            do {
                guard ScreenCapturePermission.isTrusted else {
                    throw ScreenCaptureService.CaptureError.permissionDenied
                }
                guard let screen = NSScreen.main,
                      let displayID = ScreenCoordinateSpace.displayID(for: screen)
                else {
                    throw ScreenCaptureService.CaptureError.noDisplayFound
                }
                let bandHeight: CGFloat = 100
                let documentHeight: CGFloat = 1500
                let viewport = CGSize(width: 360, height: 300)
                let rect = CGRect(
                    x: (screen.frame.minX + 160).rounded(),
                    y: (screen.frame.minY + 160).rounded(),
                    width: viewport.width,
                    height: viewport.height
                )
                let window = E2EScrollFixtureWindow(frame: rect, documentHeight: documentHeight, bandHeight: bandHeight)
                fixture = window
                try await Task.sleep(nanoseconds: 400_000_000)

                let scale = ScreenCoordinateSpace.backingScale(for: screen)
                let pixelSize = CGSize(width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded())
                let area = CaptureArea(cocoaRect: rect, displayID: displayID)
                let summary = ScrollCaptureTargetSummary(title: "E2E", ownerName: nil, frame: CGRectCodable(rect))
                let bandPixels = bandHeight * scale
                hidePopup()

                // 1. Programmatic scrolling, as if the user scrolled in four steps.
                let manualInitial = try await screenCaptureService.captureRegionImage(area, pixelSize: pixelSize)
                let manual = ScrollCaptureEngine(
                    area: area, summary: summary, initialFrame: manualInitial, pixelSize: pixelSize,
                    service: screenCaptureService, settings: settings
                )
                manual.start()
                // 150 pt steps keep the visible content overlap above the stitcher's
                // minimum even on a 1x display with the footer bar excluded.
                for step in 1...4 {
                    window.scroll(toTopOffset: CGFloat(step) * 150)
                    await Self.e2eWaitForFrames(manual, count: step + 1)
                }
                let manualDocument = try await manual.finish()
                let manualExpected = Int(((viewport.height + 600) * scale).rounded())
                markerLines += Self.e2eScrollResultLines(
                    prefix: "manual", document: manualDocument, frames: manual.frames.count,
                    expectedHeight: manualExpected, bandPixels: bandPixels, bandColors: window.bandColors
                )

                // 2. Auto-scroll from the top until the end of the document.
                window.scroll(toTopOffset: 0)
                try await Task.sleep(nanoseconds: 500_000_000)
                let autoInitial = try await screenCaptureService.captureRegionImage(area, pixelSize: pixelSize)
                let auto = ScrollCaptureEngine(
                    area: area, summary: summary, initialFrame: autoInitial, pixelSize: pixelSize,
                    service: screenCaptureService, settings: settings
                )
                auto.start()
                auto.toggleAutoScroll()
                let autoStarted = Date()
                let autoDeadline = autoStarted.addingTimeInterval(90)
                while auto.isAutoScrolling, Date() < autoDeadline {
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                markerLines.append("auto.durationMs=\(Int(Date().timeIntervalSince(autoStarted) * 1000))")
                let autoDocument = try await auto.finish()
                markerLines += Self.e2eScrollResultLines(
                    prefix: "auto", document: autoDocument, frames: auto.frames.count,
                    expectedHeight: Int((documentHeight * scale).rounded()), bandPixels: bandPixels, bandColors: window.bandColors
                )
                markerLines.append("auto.reachedEnd=\(auto.reachedEnd)")
                markerLines.append("auto.finalOffset=\(Int(window.topOffset))")
                markerLines.append("auto.events=\(auto.debugEvents.joined(separator: "|"))")
                markerLines.append("auto.placements=\(auto.debugLastPlacements.map { "y\($0.y)/o\($0.overlapWithPrevious)/t\($0.croppedTop)/b\($0.croppedBottom)" }.joined(separator: "|"))")
                markerLines.append("manual.placements=\(manual.debugLastPlacements.map { "y\($0.y)/o\($0.overlapWithPrevious)/t\($0.croppedTop)/b\($0.croppedBottom)" }.joined(separator: "|"))")

                // 3. The real overlay: frozen snapshot → editor → scroll mode → programmatic scroll → Done.
                window.scroll(toTopOffset: 0)
                try await Task.sleep(nanoseconds: 500_000_000)
                let snapshots = try await screenCaptureService.captureDisplaySnapshots(
                    options: CaptureOptions(includeCursor: false, hideBelloBoxWindows: false, delayAfterHidingOverlays: 0)
                )
                let controller = CaptureOverlayController(
                    screenCaptureService: screenCaptureService, settings: settings, macOCRService: macOCRService
                )
                captureOverlayController?.cancel()
                captureOverlayController = controller
                let finishedBox = E2EScrollFinishedBox()
                controller.onScrollCaptureFinished = { document in finishedBox.document = document }
                controller.beginScreenshotForTesting(
                    snapshots: snapshots,
                    initialSelection: .area(area),
                    policy: .areaOnly,
                    scrollCaptureOnSelection: false,
                    onError: { finishedBox.error = $0 }
                )
                let previewDirectory = ProcessInfo.processInfo.environment["BELLOBOX_E2E_UI_PREVIEW_DIR"]
                if let previewDirectory, !previewDirectory.isEmpty {
                    try await Task.sleep(nanoseconds: 800_000_000)
                    OverlayTooltipPresenter.shared.showImmediately(
                        AnnotationToolbarView.scrollCaptureTooltip,
                        at: CGPoint(x: rect.midX + 120, y: rect.maxY + 40)
                    )
                    try await Task.sleep(nanoseconds: 200_000_000)
                    try await writeE2EUIPreview(named: "editor-toolbar", around: rect, screen: screen, directory: previewDirectory)
                    OverlayTooltipPresenter.shared.hide()
                    markerLines.append("ui.editorToolbarPreview=\(previewDirectory)/editor-toolbar.png")
                }
                controller.beginScrollCapture()
                guard let overlayEngine = controller.debugScrollCaptureEngine else {
                    throw ScreenCaptureService.CaptureError.captureFailed("The overlay did not enter scroll-to-capture mode.")
                }
                markerLines.append("overlay.hudVisible=\(controller.debugScrollCaptureHUDVisible)")
                markerLines.append("overlay.windowsIgnoreMouse=\(controller.debugOverlayWindows.allSatisfy(\.ignoresMouseEvents))")
                for step in 1...3 {
                    window.scroll(toTopOffset: CGFloat(step) * 150)
                    await Self.e2eWaitForFrames(overlayEngine, count: step + 1)
                    if step == 2, let previewDirectory, !previewDirectory.isEmpty {
                        try await Task.sleep(nanoseconds: 300_000_000)
                        // The compact card is shown above the selection (where the hidden
                        // toolbar was) so one screenshot shows both HUD layouts.
                        let compactDemo = Self.e2eCompactHUDDemoPanel(engine: overlayEngine, above: rect)
                        OverlayTooltipPresenter.shared.showImmediately(
                            "Scroll the content automatically until it ends, capturing as it goes",
                            at: CGPoint(x: rect.maxX + 330, y: rect.minY - 120)
                        )
                        try await Task.sleep(nanoseconds: 300_000_000)
                        try await writeE2EUIPreview(named: "scroll-hud", around: rect, screen: screen, directory: previewDirectory)
                        OverlayTooltipPresenter.shared.hide()
                        compactDemo.orderOut(nil)
                        markerLines.append("ui.scrollHUDPreview=\(previewDirectory)/scroll-hud.png")
                    }
                }
                markerLines.append("overlay.liveContentSampled=\(overlayEngine.frames.count > 1)")
                controller.finishScrollCapture()
                let overlayDeadline = Date().addingTimeInterval(20)
                while finishedBox.document == nil, finishedBox.error == nil, Date() < overlayDeadline {
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                if let error = finishedBox.error {
                    throw ScreenCaptureService.CaptureError.captureFailed(error)
                }
                guard let overlayDocument = finishedBox.document else {
                    throw ScreenCaptureService.CaptureError.captureFailed("The overlay scroll capture never finished.")
                }
                hidePopup()
                captureOverlayController = nil
                markerLines += Self.e2eScrollResultLines(
                    prefix: "overlay", document: overlayDocument, frames: overlayDocument.source.scrollingFrameCount,
                    expectedHeight: Int(((viewport.height + 450) * scale).rounded()), bandPixels: bandPixels, bandColors: window.bandColors
                )
                markerLines.append("status=success")
            } catch {
                captureOverlayController?.cancel()
                captureOverlayController = nil
                markerLines += ["status=failure", "error=\(error.localizedDescription)"]
            }
            fixture?.orderOut(nil)
            Self.writeE2EMarker(markerPath, lines: markerLines)
            e2eQuitIfRequested()
        }
    }

    /// Review fixture for the scrolling-capture HUD that needs no Screen Recording
    /// permission: a real scrollable window of coloured bands is sampled by rendering
    /// its view hierarchy, so manual wheel scrolling, Auto-scroll, Finish (which opens
    /// the stitched result in the editor at fit-width) and Cancel all behave as live.
    private func openE2EScrollHUDDemo(compact: Bool) {
        guard let screen = NSScreen.main else { return }
        hidePopup()
        let viewport = CGSize(width: 420, height: 320)
        let rect = CGRect(x: (screen.visibleFrame.midX - viewport.width / 2).rounded(),
                          y: (screen.visibleFrame.midY - viewport.height / 2 + 80).rounded(),
                          width: viewport.width, height: viewport.height)
        let fixture = E2EScrollFixtureWindow(frame: rect, documentHeight: 2200, bandHeight: 110)
        let scale = ScreenCoordinateSpace.backingScale(for: screen)
        let area = CaptureArea(cocoaRect: rect, displayID: ScreenCoordinateSpace.displayID(for: screen))
        var configuration = ScrollCaptureEngine.Configuration()
        configuration.maxFrames = max(2, settings.scrollingScreenshotMaxFrames)
        configuration.stitch.removeRepeatedHeaderFooter = settings.scrollingScreenshotAutoCompact
        let engine = ScrollCaptureEngine(
            area: area,
            summary: ScrollCaptureTargetSummary(title: "Scroll fixture", ownerName: "Bello Box", frame: CGRectCodable(rect)),
            initialFrame: fixture.snapshotImage(scale: scale),
            configuration: configuration,
            captureSample: { [weak fixture] in
                try await MainActor.run {
                    guard let fixture, let image = fixture.snapshotImage(scale: scale) else { throw CancellationError() }
                    return image
                }
            },
            postScroll: { [weak fixture] points in
                guard let fixture else { return }
                fixture.scroll(toTopOffset: fixture.topOffset + points)
            },
            isAccessibilityTrusted: { true }
        )
        let panel = ScrollCaptureHUDPanel()
        let layout: ScrollCaptureHUDView.Layout = compact ? .compact : .full
        let padding = ScrollCaptureHUDView.outerPadding
        let size = ScrollCaptureHUDView.preferredSize(for: layout).applying(padding: padding)
        panel.contentView = NSHostingView(rootView: ScrollCaptureHUDView(
            engine: engine, layout: layout,
            onDone: { [weak self] in self?.finishE2EScrollHUDDemo() },
            onCancel: { [weak self] in self?.closeE2EScrollHUDDemo() }
        ).windowSurfacePreferences(settings))
        panel.onEscape = { [weak self] in self?.closeE2EScrollHUDDemo() }
        panel.setFrame(CGRect(x: rect.minX - padding, y: rect.minY - 16 - size.height + padding, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        e2eScrollDemo = (fixture, panel, engine)
        engine.start()
    }

    private func finishE2EScrollHUDDemo() {
        guard let demo = e2eScrollDemo, demo.engine.canFinish else { return }
        Task { @MainActor [weak self] in
            do {
                let document = try await demo.engine.finish()
                guard let self, self.e2eScrollDemo?.engine === demo.engine else { return }
                self.closeE2EScrollHUDDemo()
                self.showScreenshotEditor(document: document, anchorRect: nil)
            } catch {
                demo.engine.resumeWatching()
            }
        }
    }

    private func closeE2EScrollHUDDemo() {
        guard let demo = e2eScrollDemo else { return }
        demo.engine.stop()
        demo.panel.orderOut(nil)
        demo.fixture.orderOut(nil)
        e2eScrollDemo = nil
    }

    /// Captures the display around `rect` (selection plus toolbar/HUD space) and writes it
    /// as a PNG so the overlay UI can be inspected.
    /// Shows the compact HUD card (as used when the full card has no room) above `rect`,
    /// bound to the live engine, for the UI preview screenshot.
    private static func e2eCompactHUDDemoPanel(engine: ScrollCaptureEngine, above rect: CGRect) -> NSPanel {
        let panel = ScrollCaptureHUDPanel()
        let padding = ScrollCaptureHUDView.outerPadding
        let size = ScrollCaptureHUDView.compactSize.applying(padding: padding)
        panel.contentView = NSHostingView(
            rootView: ScrollCaptureHUDView(engine: engine, layout: .compact, onDone: {}, onCancel: {})
        )
        panel.setFrame(CGRect(x: rect.minX - padding, y: rect.maxY + 16 - padding, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        return panel
    }

    private func writeE2EUIPreview(named name: String, around rect: CGRect, screen: NSScreen, directory: String) async throws {
        let region = rect.insetBy(dx: -700, dy: -220).intersection(screen.frame)
        guard let displayID = ScreenCoordinateSpace.displayID(for: screen) else { return }
        let scale = ScreenCoordinateSpace.backingScale(for: screen)
        let image = try await screenCaptureService.captureRegionImage(
            CaptureArea(cocoaRect: region, displayID: displayID),
            pixelSize: CGSize(width: (region.width * scale).rounded(), height: (region.height * scale).rounded())
        )
        try Self.writePNG(image, to: "\(directory)/\(name).png")
    }

    /// Waits until the engine has appended `count` frames (or gives up after a while).
    private static func e2eWaitForFrames(_ engine: ScrollCaptureEngine, count: Int, timeout: TimeInterval = 12) async {
        let deadline = Date().addingTimeInterval(timeout)
        while engine.frames.count < count, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private static func e2eScrollResultLines(
        prefix: String,
        document: ScreenshotDocument,
        frames: Int,
        expectedHeight: Int,
        bandPixels: CGFloat,
        bandColors: [NSColor]
    ) -> [String] {
        let image = document.baseImage
        let heightMatches = abs(image.height - expectedHeight) <= max(8, Int(Double(expectedHeight) * 0.06))
        let bandsInOrder = e2eBandsInOrder(image, bandPixels: bandPixels, colors: bandColors)
        return [
            "\(prefix).frames=\(frames)",
            "\(prefix).width=\(image.width)",
            "\(prefix).height=\(image.height)",
            "\(prefix).expectedHeight=\(expectedHeight)",
            "\(prefix).heightMatches=\(heightMatches)",
            "\(prefix).bandsInOrder=\(bandsInOrder)",
        ]
    }

    /// Every band centre inside the stitched image must show that band's colour.
    private static func e2eBandsInOrder(_ image: CGImage, bandPixels: CGFloat, colors: [NSColor]) -> Bool {
        guard bandPixels > 0, image.height > 0 else { return false }
        let bandCount = Int((CGFloat(image.height) / bandPixels).rounded(.down))
        guard bandCount >= 2 else { return false }
        let x = max(1, image.width / 5)
        for band in 0..<min(bandCount, colors.count) {
            let y = Int(CGFloat(band) * bandPixels + bandPixels / 2)
            guard y < image.height else { break }
            let sample = e2ePixel(image, x: x, y: y)
            let expected = RGBColorSample(colors[band])
            if sample.distance(to: expected) > 0.25 { return false }
        }
        return true
    }

    private static func e2ePixel(_ image: CGImage, x: Int, y: Int) -> RGBColorSample {
        var data = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return RGBColorSample(red: 0, green: 0, blue: 0) }
        context.translateBy(x: CGFloat(-x), y: CGFloat(y - image.height + 1))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return RGBColorSample(red: Double(data[0]) / 255, green: Double(data[1]) / 255, blue: Double(data[2]) / 255)
    }

    private static func makeE2EPulseWindow(in rect: CGRect, color: NSColor) -> NSWindow {
        let window = NSWindow(
            contentRect: rect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.ignoresMouseEvents = true
        window.isOpaque = true
        window.backgroundColor = color
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.contentView = E2ESolidColorView(color: color, frame: CGRect(origin: .zero, size: rect.size))
        window.orderFrontRegardless()
        window.displayIfNeeded()
        return window
    }

    private func openE2ECaptureOverlay(path: String) {
        guard let image = Self.cgImage(at: path),
              let screen = NSScreen.main,
              let displayID = ScreenCoordinateSpace.displayID(for: screen)
        else { return }
        hidePopup()
        let scale = screen.frame.width > 0 ? CGFloat(image.width) / screen.frame.width : ScreenCoordinateSpace.backingScale(for: screen)
        let snapshot = DisplaySnapshot(
            displayID: displayID,
            screenFrame: screen.frame,
            scale: max(scale, 1),
            image: image
        )
        let initialSelection = Self.e2eOverlaySelection(
            raw: ProcessInfo.processInfo.environment["BELLOBOX_E2E_CAPTURE_OVERLAY_RECT"],
            displayID: displayID,
            screenFrame: screen.frame
        )
        let controller = CaptureOverlayController(
            screenCaptureService: screenCaptureService,
            settings: settings,
            macOCRService: macOCRService
        )
        captureOverlayController?.cancel()
        captureOverlayController = controller
        keepDrawings(of: controller)
        controller.beginScreenshotForTesting(
            snapshots: [snapshot],
            initialSelection: initialSelection,
            onError: { [weak self] message in
                self?.captureOverlayController = nil
                self?.showScreenshotError(message, anchorRect: nil)
            },
            onCancel: { [weak self] in
                self?.captureOverlayController = nil
            }
        )
    }

    private func openE2ESimulatedMultiDisplayCaptureOverlay() {
        hidePopup()
        let primary = DisplaySnapshot(
            displayID: 9_001,
            screenFrame: CGRect(x: 0, y: 0, width: 360, height: 240),
            scale: 1,
            image: Self.e2eSolidImage(width: 360, height: 240, color: NSColor(calibratedRed: 0.78, green: 0.12, blue: 0.10, alpha: 1))
        )
        let secondaryLeft = DisplaySnapshot(
            displayID: 9_002,
            screenFrame: CGRect(x: -320, y: 0, width: 320, height: 220),
            scale: 2,
            image: Self.e2eSolidImage(width: 640, height: 440, color: NSColor(calibratedRed: 0.10, green: 0.70, blue: 0.28, alpha: 1))
        )
        let upper = DisplaySnapshot(
            displayID: 9_003,
            screenFrame: CGRect(x: 0, y: 240, width: 260, height: 180),
            scale: 1.5,
            image: Self.e2eSolidImage(width: 390, height: 270, color: NSColor(calibratedRed: 0.10, green: 0.24, blue: 0.78, alpha: 1))
        )
        let selectionRect = CGRect(x: -260, y: 70, width: 120, height: 70)
        let initialSelection = CaptureSelection.area(CaptureArea(cocoaRect: selectionRect, displayID: secondaryLeft.displayID))
        let controller = CaptureOverlayController(
            screenCaptureService: screenCaptureService,
            settings: settings,
            macOCRService: macOCRService
        )
        captureOverlayController?.cancel()
        captureOverlayController = controller
        controller.beginScreenshotForTesting(
            snapshots: [primary, secondaryLeft, upper],
            initialSelection: initialSelection,
            onError: { [weak self] message in
                self?.captureOverlayController = nil
                self?.showScreenshotError(message, anchorRect: nil)
            },
            onCancel: { [weak self] in
                self?.captureOverlayController = nil
            }
        )
    }

    private static func e2eOverlaySelection(raw: String?, displayID: CGDirectDisplayID, screenFrame: CGRect) -> CaptureSelection? {
        guard let raw, !raw.isEmpty else {
            guard ProcessInfo.processInfo.environment["BELLOBOX_E2E_CAPTURE_OVERLAY_AUTO_SELECT"] == "1" else { return nil }
            let width = min(max(180, screenFrame.width * 0.28), 420)
            let height = min(max(120, screenFrame.height * 0.22), 280)
            let rect = CGRect(
                x: screenFrame.midX - width / 2,
                y: screenFrame.midY - height / 2,
                width: width,
                height: height
            )
            return .area(CaptureArea(cocoaRect: rect, displayID: displayID))
        }
        let parts = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard parts.count == 4 else { return nil }
        let rect = CGRect(x: CGFloat(parts[0]), y: CGFloat(parts[1]), width: CGFloat(parts[2]), height: CGFloat(parts[3]))
        return .area(CaptureArea(cocoaRect: rect, displayID: displayID))
    }

    private static func e2eSolidImage(width: Int, height: Int, color: NSColor) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private func openE2EScrollingFrames(path: String) async {
        let url = URL(fileURLWithPath: path)
        let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        let images = files
            .filter { ["png", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { Self.cgImage(at: $0.path) }
        guard !images.isEmpty, let result = try? ImageStitcher.stitch(images) else { return }
        let document = ScrollCaptureEngine.makeDocument(
            from: result,
            target: ScrollCaptureTargetSummary(title: "E2E", ownerName: nil, frame: nil),
            frameCount: images.count
        )
        showScreenshotEditor(document: document, anchorRect: nil)
    }

    private static func cgImage(at path: String) -> CGImage? {
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        var rect = CGRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    private static func e2eDisplayOutputPath(
        basePath: String,
        displayIndex: Int,
        displayID: CGDirectDisplayID
    ) -> String {
        guard displayIndex > 0 else { return basePath }
        let url = URL(fileURLWithPath: basePath)
        let baseName = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
        return url
            .deletingLastPathComponent()
            .appendingPathComponent("\(baseName)-display-\(displayIndex)-\(displayID)")
            .appendingPathExtension(ext)
            .path
    }

    private static func e2eExpectedImageRect(
        for rect: CGRect,
        on screen: NSScreen,
        displayID: CGDirectDisplayID
    ) -> CGRect {
        let pixelSize = ScreenCoordinateSpace.displayPixelSize(for: displayID, fallbackScreen: screen)
        return ScreenCoordinateSpace.cocoaRectToImagePixelRect(
            rect,
            screenFrame: screen.frame,
            imageSize: pixelSize
        ).integral
    }

    private func e2eCaptureRect(on screen: NSScreen, defaultSize: CGSize) -> CGRect? {
        if let raw = ProcessInfo.processInfo.environment["BELLOBOX_E2E_CAPTURE_RECT"], !raw.isEmpty {
            let parts = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            guard parts.count == 4 else { return nil }
            let rect = CGRect(x: CGFloat(parts[0]), y: CGFloat(parts[1]), width: CGFloat(parts[2]), height: CGFloat(parts[3]))
                .intersection(screen.frame)
                .standardized
            guard rect.width >= 1, rect.height >= 1 else { return nil }
            return rect
        }

        let width = min(defaultSize.width, max(80, screen.frame.width * 0.4))
        let height = min(defaultSize.height, max(80, screen.frame.height * 0.3))
        return CGRect(
            x: screen.frame.midX - width / 2,
            y: screen.frame.midY - height / 2,
            width: width,
            height: height
        )
    }

    private func e2eQuitIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard env["BELLOBOX_E2E_QUIT_AFTER_HOOKS"] == "1" || env["BELLOBOX_E2E_QUIT_AFTER_E2E"] == "1" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApp.terminate(nil)
        }
    }

    private static func writePNG(_ image: CGImage, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ImageExportService.pngData(from: image).write(to: url, options: .atomic)
    }

    private static func writeE2EMarker(_ path: String?, lines: [String]) {
        guard let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        let payload = (lines + ["timestamp=\(Date().timeIntervalSince1970)"]).joined(separator: "\n")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? payload.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func fileSize(at path: String?) -> Int {
        guard let path, !path.isEmpty,
              let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber
        else { return 0 }
        return size.intValue
    }

    static func serialize(_ rect: CGRect) -> String {
        "\(rect.origin.x),\(rect.origin.y),\(rect.size.width),\(rect.size.height)"
    }

    static func serialize(_ value: Double) -> String {
        String(format: "%.4f", value)
    }
}
#endif
