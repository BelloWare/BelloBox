import AppKit
import Combine
import SwiftUI
import Sparkle

@main
struct BelloBoxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings = AppSettings.shared
    @StateObject private var closedTools = ClosedTools.shared

    var body: some Scene {
        MenuBarExtra("Bello Box", systemImage: "wand.and.stars") {
            menuContent
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { appDelegate.showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { appDelegate.checkForUpdates() }
            }
            CommandGroup(after: .newItem) {
                Button(reopenTitle) { appDelegate.overlay?.reopenLastTool() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(closedTools.latest == nil)
            }
            CommandGroup(after: .textEditing) {
                Divider()
                Button("Find…") { TextFind.fromMenu("f") }.keyboardShortcut("f", modifiers: .command)
                Button("Find Next") { TextFind.fromMenu("g") }.keyboardShortcut("g", modifiers: .command)
                Button("Find Previous") { TextFind.fromMenu("g", shift: true) }.keyboardShortcut("g", modifiers: [.command, .shift])
            }
        }
    }

    private var reopenTitle: String { closedTools.latest.map { "Reopen \($0.title)" } ?? "Reopen Closed Tool" }

    @ViewBuilder
    private var menuContent: some View {
        Button("Open Bello Box…") { appDelegate.showMainWindow() }
        Button("Search Apps and Tools…") { appDelegate.overlay?.openLauncher() }
        if closedTools.latest != nil {
            Button(reopenTitle) { appDelegate.overlay?.reopenLastTool() }
        }

        Divider()

        Button("Ask Bello Box About Selection") {
            appDelegate.overlay?.triggerOnCurrentSelection()
        }
        Button("Capture Screenshot…") {
            appDelegate.overlay?.triggerScreenshotCapture()
        }
        Button("Copy Text from Screen…") {
            appDelegate.overlay?.triggerScreenText(snapshotDelay: 0.2)
        }
        Button("Capture Scrolling Screenshot…") {
            appDelegate.overlay?.triggerScrollingScreenshotCapture()
        }
        Button("Live Transcribe…") { appDelegate.overlay?.openLauncher(command: .transcribe) }
        Button("Stop Transcribing") { appDelegate.overlay?.stopTranscription() }
            .disabled(!(appDelegate.overlay?.canStopTranscription ?? false))
        Button("Record Screen…") {
            appDelegate.overlay?.triggerRecording()
        }
        Button("Stop Recording") {
            appDelegate.overlay?.stopRecording()
        }
        .disabled(!(appDelegate.overlay?.isRecording ?? false))
        Button("Convert Video to GIF…") {
            appDelegate.overlay?.openVideoToGIF()
        }
        Button("Generate QR Code from Selection") {
            appDelegate.overlay?.triggerQROnCurrentSelection()
        }
        Button("Text Tools on Selection") {
            appDelegate.overlay?.triggerTextToolsOnCurrentSelection()
        }
        Text(settings.isConfigured ? "Provider: \(settings.providerKind.displayName)" : "Not configured — open Settings")
            .font(.caption)

        Divider()

        Button("World Clock…") { appDelegate.showWorldClock() }

        Button("Set Up Bello Box…") { appDelegate.showOnboarding() }

        Button("Settings…") { appDelegate.showSettings() }
            .keyboardShortcut(",", modifiers: .command)

        if appDelegate.updaterConfigured {
            Button("Check for Updates…") { appDelegate.checkForUpdates() }
        }

        Divider()

        Button("Quit Bello Box") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var overlay: SelectionOverlayController?
    private(set) var updaterConfigured = false

    private let settings = AppSettings.shared
    private let onboarding = OnboardingWindowController()
    private let mainWindow = MainWindowController()
    private let settingsWindow = SettingsWindowController()
    private let worldClockWindow = WorldClockWindowController()
    private var updaterController: SPUStandardUpdaterController?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        applyApplicationIcon()
        configureUpdater()

        applyAppearance(settings.appearance)
        settings.$appearance
            .receive(on: RunLoop.main)
            .sink { [weak self] preference in self?.applyAppearance(preference) }
            .store(in: &cancellables)

        syncLaunchAtLoginFromSettings()
        settings.$launchAtLoginEnabled
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in self?.applyLaunchAtLogin(enabled) }
            .store(in: &cancellables)

        let overlay = SelectionOverlayController(settings: settings)
        overlay.openSettings = { [weak self] in self?.showSettings() }
        overlay.openHome = { [weak self] in self?.showMainWindow() }
        overlay.openSettingsCategory = { [weak self] category in self?.showSettings(category: category) }
        overlay.openHomeDestination = { [weak self] destination in
            switch destination {
            case .category(let category): self?.showMainWindow(category: category)
            case .setupGuide: self?.showOnboarding()
            case .checkForUpdates: self?.showMainWindow(); self?.checkForUpdates()
            }
        }
        overlay.openWorldClock = { [weak self] handoff in self?.showWorldClock(handoff) }
        overlay.start()
        self.overlay = overlay
        overlay.offerInterruptedRecording()

        settings.$floatingButtonEnabled
            .receive(on: RunLoop.main)
            .sink { [weak overlay] enabled in overlay?.setFloatingButtonEnabled(enabled) }
            .store(in: &cancellables)

        settings.$globalHotkeyEnabled
            .receive(on: RunLoop.main)
            .sink { [weak overlay] enabled in overlay?.setGlobalHotkeyEnabled(enabled) }
            .store(in: &cancellables)

        Publishers.CombineLatest(settings.$globalHotkeyKeyCode, settings.$globalHotkeyModifiersRawValue)
            .receive(on: RunLoop.main)
            .sink { [weak overlay, weak settings] _, _ in
                guard let settings else { return }
                overlay?.setGlobalHotkey(settings.globalHotkey)
            }
            .store(in: &cancellables)

        settings.$screenshotHotkeyEnabled
            .receive(on: RunLoop.main)
            .sink { [weak overlay] enabled in overlay?.setScreenshotHotkeyEnabled(enabled) }
            .store(in: &cancellables)

        Publishers.CombineLatest(settings.$screenshotHotkeyKeyCode, settings.$screenshotHotkeyModifiersRawValue)
            .receive(on: RunLoop.main)
            .sink { [weak overlay, weak settings] _, _ in
                guard let settings else { return }
                overlay?.setScreenshotHotkey(settings.screenshotHotkey)
            }
            .store(in: &cancellables)

        settings.$screenTextHotkeyEnabled
            .receive(on: RunLoop.main)
            .sink { [weak overlay] enabled in overlay?.setScreenTextHotkeyEnabled(enabled) }
            .store(in: &cancellables)

        Publishers.CombineLatest(settings.$screenTextHotkeyKeyCode, settings.$screenTextHotkeyModifiersRawValue)
            .receive(on: RunLoop.main)
            .sink { [weak overlay, weak settings] _, _ in
                guard let settings else { return }
                overlay?.setScreenTextHotkey(settings.screenTextHotkey)
            }
            .store(in: &cancellables)

        settings.$recordingHotkeyEnabled
            .receive(on: RunLoop.main)
            .sink { [weak overlay] enabled in overlay?.setRecordingHotkeyEnabled(enabled) }
            .store(in: &cancellables)

        Publishers.CombineLatest(settings.$recordingHotkeyKeyCode, settings.$recordingHotkeyModifiersRawValue)
            .receive(on: RunLoop.main)
            .sink { [weak overlay, weak settings] _, _ in
                guard let settings else { return }
                overlay?.setRecordingHotkey(settings.recordingHotkey)
            }
            .store(in: &cancellables)

        settings.$dictationKey
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak overlay] _ in overlay?.updateDictationShortcut() }
            .store(in: &cancellables)

        settings.$appShortcuts
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak overlay] apps in overlay?.setAppShortcuts(apps) }
            .store(in: &cancellables)

        settings.$activeShortcutRecorderID
            .map { $0 != nil }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak overlay] active in overlay?.setShortcutRecordingActive(active) }
            .store(in: &cancellables)

#if DEBUG
        runE2EPermissionBootstrapIfNeeded()
#endif

        // A normal launch shows its window at once; it used to wait 0.3 s, which
        // only E2E fixtures still do (the scripts that drive them expect it).
        if let delay = Self.launchWindowDelay(environment: ProcessInfo.processInfo.environment) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.showLaunchWindow() }
        } else {
            showLaunchWindow()
        }
    }

    nonisolated static func launchWindowDelay(environment: [String: String]) -> TimeInterval? {
#if DEBUG
        if environment.keys.contains(where: { $0.hasPrefix("BELLOBOX_E2E_") }) { return 0.3 }
#endif
        return nil
    }

    /// Home, or the setup guide on first run. DEBUG E2E fixtures open their own
    /// surface instead.
    private func showLaunchWindow() {
#if DEBUG
        let previewKeys = ["BELLOBOX_E2E_SCREENSHOT_IMAGE", "BELLOBOX_E2E_QR_TEXT", "BELLOBOX_E2E_TEXT_TOOLS_TEXT", "BELLOBOX_E2E_AI_PREVIEW_TEXT",
                           "BELLOBOX_E2E_RECORDING_OPTIONS", "BELLOBOX_E2E_RECORDING_REVIEW_FILE",
                           "BELLOBOX_E2E_RECORDING_HUD", "BELLOBOX_E2E_CONVERTING_GIF", "BELLOBOX_E2E_VIDEO_TO_GIF",
                           "BELLOBOX_E2E_WRITE_SYNTHETIC_ASSETS", "BELLOBOX_E2E_SCROLL_HUD_DEMO", "BELLOBOX_E2E_SCROLL_FRAMES_DIR",
                           "BELLOBOX_E2E_OCR_IMAGE", "BELLOBOX_E2E_TRANSCRIBE", "BELLOBOX_E2E_DICTATION", "BELLOBOX_E2E_CAPTURE_OVERLAY_IMAGE", "BELLOBOX_E2E_CAPTURE_OVERLAY_SIMULATED_DISPLAYS"]
        if previewKeys.contains(where: { ProcessInfo.processInfo.environment[$0] != nil }) { return }
        let launcherFixture = ProcessInfo.processInfo.environment["BELLOBOX_E2E_LAUNCHER_TEXT_FILE"]
            .flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
            ?? ProcessInfo.processInfo.environment["BELLOBOX_E2E_LAUNCHER_TEXT"]
        if let text = launcherFixture {
            let command = ProcessInfo.processInfo.environment["BELLOBOX_E2E_LAUNCHER_COMMAND"].flatMap(LauncherCommand.init(rawValue:))
            // BELLOBOX_E2E_LAUNCHER_FOCUS=<command id> highlights that row (its
            // interactive preview) without opening it.
            let focus = ProcessInfo.processInfo.environment["BELLOBOX_E2E_LAUNCHER_FOCUS"].flatMap(LauncherCommand.init(rawValue:))
            overlay?.openLauncher(selection: TextSelection(text: text, anchorRect: nil, appName: "Example", bundleID: nil, pid: nil),
                                  command: command, focus: focus)
            return
        }
        if ProcessInfo.processInfo.environment["BELLOBOX_E2E_OPEN_WORLD_CLOCK"] == "1" {
            let seed = ProcessInfo.processInfo.environment["BELLOBOX_E2E_WORLD_CLOCK_SEED"]
                .flatMap(Double.init)
                .map { Date(timeIntervalSince1970: $0) }
            showWorldClock(seed.map { WorldClockHandoff(instant: $0) })
            return
        }
#endif
        if settings.hasCompletedSetup {
            showMainWindow()
        } else {
            showOnboarding()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        overlay?.mayQuit() == false ? .terminateCancel : .terminateNow
    }

    /// Re-opening the app (e.g. double-clicking it in Finder) brings a window up.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if settings.hasCompletedSetup {
            showMainWindow()
        } else {
            showOnboarding()
        }
        return true
    }

    // MARK: - Windows

    func showMainWindow(category: HomeCategory? = nil) {
        mainWindow.show(
            settings: settings,
            canCheckForUpdates: updaterConfigured,
            category: category,
            onOpenSettings: { [weak self] in self?.showSettings() },
            onOpenGuide: { [weak self] in self?.showOnboarding() },
            onOpenLauncher: { [weak self] in self?.overlay?.openLauncher() },
            onCapture: { [weak self] in self?.captureFromHome { $0.triggerScreenshotCapture() } },
            onScrollCapture: { [weak self] in self?.captureFromHome { $0.triggerScrollingScreenshotCapture() } },
            onRecord: { [weak self] in self?.captureFromHome { $0.triggerRecording() } },
            onOpenQR: { [weak self] in self?.overlay?.openBlankQR() },
            onOpenTextTools: { [weak self] in self?.overlay?.openBlankTextTools() },
            onOpenWorldClock: { [weak self] in self?.showWorldClock() },
            onCheckForUpdates: { [weak self] in self?.checkForUpdates() },
            onOpenTool: { [weak self] command in
                guard command == .screenText else { self?.overlay?.openLauncher(command: command); return }
                self?.captureFromHome { $0.triggerScreenText(snapshotDelay: 0.2) }
            }
        )
    }

    private func captureFromHome(_ start: (SelectionOverlayController) -> Void) {
        guard let overlay else { return }
        overlay.captureFromWindow(hide: mainWindow.hide, show: { [weak self] in self?.mainWindow.unhide() }) { start(overlay) }
    }

    func showOnboarding() {
        onboarding.show(
            settings: settings,
            onPermissionGranted: { [weak self] in self?.overlay?.restartMonitors() },
            onClosed: { [weak self] in self?.showMainWindow() }
        )
    }

    func showSettings(category: SettingsCategory? = nil) {
        settingsWindow.show(settings: settings, category: category)
    }

    func showWorldClock(_ handoff: WorldClockHandoff? = nil) {
        worldClockWindow.show(
            settings: settings,
            handoff: handoff,
            onOpenSettings: { [weak self] in self?.showSettings(category: .ai) }
        )
    }

    // MARK: - Updates

    private func configureUpdater() {
        updaterConfigured = Self.mayCheckForUpdates
        updaterController = SPUStandardUpdaterController(
            startingUpdater: updaterConfigured,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
    }

    func checkForUpdates() {
        guard updaterConfigured else { return }
        AppActivation.bringAppForward()
        updaterController?.checkForUpdates(nil)
    }

    // MARK: - Appearance

    private func applyAppearance(_ preference: AppearancePreference) {
        switch preference {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func syncLaunchAtLoginFromSettings() {
        let actual = LaunchAtLoginController.isEnabled
        if actual {
            settings.launchAtLoginEnabled = true
        } else if settings.launchAtLoginEnabled {
            applyLaunchAtLogin(true)
        }
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLoginController.setEnabled(enabled)
        } catch {
            NSLog("Bello Box could not update launch-at-login: \(error.localizedDescription)")
            let actual = LaunchAtLoginController.isEnabled
            if settings.launchAtLoginEnabled != actual {
                settings.launchAtLoginEnabled = actual
            }
        }
    }

#if DEBUG
    private func runE2EPermissionBootstrapIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        guard env["BELLOBOX_E2E_REQUEST_PERMISSIONS"] == "1" ||
              env["BELLOBOX_E2E_PERMISSION_MARKER"] != nil
        else { return }

        Task { @MainActor in
            let before = e2ePermissionStatusLines(prefix: "before")
            writeE2EPermissionMarker(phase: "before-requests", lines: before)

            if env["BELLOBOX_E2E_REQUEST_PERMISSIONS"] == "1" {
                if !AccessibilityService.isTrusted {
                    AccessibilityService.requestPermissionPrompt()
                }
                if !ScreenCapturePermission.isTrusted {
                    _ = ScreenCapturePermission.requestPrompt()
                }
                if InputMonitoringPermission.status() != .granted {
                    _ = InputMonitoringPermission.request()
                }
                if MicrophonePermission.status() == .notDetermined {
                    _ = await MicrophonePermission.request()
                }
            }

            let after = e2ePermissionStatusLines(prefix: "after")
            writeE2EPermissionMarker(phase: "after-requests", lines: before + after)
        }
    }

    private func e2ePermissionStatusLines(prefix: String) -> [String] {
        [
            "\(prefix).accessibility=\(AccessibilityService.isTrusted ? "granted" : "missing")",
            "\(prefix).screenRecording=\(ScreenCapturePermission.isTrusted ? "granted" : "missing")",
            "\(prefix).inputMonitoring=\(String(describing: InputMonitoringPermission.status()))",
            "\(prefix).microphone=\(String(describing: MicrophonePermission.status()))",
        ]
    }

    private func writeE2EPermissionMarker(phase: String, lines: [String]) {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["BELLOBOX_E2E_PERMISSION_MARKER"],
              !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }

        let url = URL(fileURLWithPath: path)
        let payload = ([
            "kind=permission-bootstrap",
            "phase=\(phase)",
            "bundleID=\(Bundle.main.bundleIdentifier ?? "unknown")",
            "timestamp=\(Date().timeIntervalSince1970)",
        ] + lines).joined(separator: "\n")

        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try payload.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSLog("BelloBox E2E permission marker failed: \(error.localizedDescription)")
        }
    }
#endif

    private func applyApplicationIcon() {
        let rawName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String) ?? "AppIcon"
        let iconName = rawName.replacingOccurrences(of: ".icns", with: "")
        guard
            let url = Bundle.main.url(forResource: iconName, withExtension: "icns"),
            let image = NSImage(contentsOf: url)
        else { return }
        NSApp.applicationIconImage = image
    }

    /// Tests run inside the app under its own bundle ID: an update check there would
    /// ask the public feed and write its date into the person's settings.
    static var mayCheckForUpdates: Bool {
#if DEBUG
        if UserDefaults.standard.belongsToThePersonDuringReview { return false }
#endif
        return hasValidSparkleConfiguration()
    }

    // MARK: - Sparkle configuration validation

    static func hasValidSparkleConfiguration(bundle: Bundle = .main) -> Bool {
        guard
            let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
            let publicKey = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        else { return false }

        let feedValue = feed.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyValue = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !feedValue.isEmpty, !keyValue.isEmpty else { return false }
        guard !feedValue.contains("$("), !keyValue.contains("$(") else { return false }
        guard let keyData = Data(base64Encoded: keyValue), keyData.count == 32 else { return false }
        guard let url = URL(string: feedValue), let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "https" || scheme == "http"
    }
}
