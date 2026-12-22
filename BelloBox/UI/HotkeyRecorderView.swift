import AppKit
import SwiftUI

struct HotkeyRecorderView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        HotkeyRecorderControl(
            hotkey: settings.globalHotkey,
            defaultHotkey: .default,
            setHotkey: {
                settings.setGlobalHotkey($0)
                settings.globalHotkeyEnabled = true
            },
            resetHotkey: {
                settings.resetGlobalHotkey()
            },
            isEnabled: settings.globalHotkeyEnabled,
            activeRecorderID: settings.activeShortcutRecorderID,
            setActiveRecorderID: {
                settings.activeShortcutRecorderID = $0
            }
        )
    }
}

struct ScreenshotHotkeyRecorderView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        HotkeyRecorderControl(
            hotkey: settings.screenshotHotkey,
            defaultHotkey: .defaultScreenshot,
            setHotkey: {
                settings.setScreenshotHotkey($0)
                settings.screenshotHotkeyEnabled = true
            },
            resetHotkey: {
                settings.resetScreenshotHotkey()
            },
            isEnabled: settings.screenshotHotkeyEnabled,
            activeRecorderID: settings.activeShortcutRecorderID,
            setActiveRecorderID: {
                settings.activeShortcutRecorderID = $0
            }
        )
    }
}

struct ScreenTextHotkeyRecorderView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        HotkeyRecorderControl(
            hotkey: settings.screenTextHotkey,
            defaultHotkey: .defaultScreenText,
            setHotkey: {
                settings.setScreenTextHotkey($0)
                settings.screenTextHotkeyEnabled = true
            },
            resetHotkey: {
                settings.resetScreenTextHotkey()
            },
            isEnabled: settings.screenTextHotkeyEnabled,
            activeRecorderID: settings.activeShortcutRecorderID,
            setActiveRecorderID: {
                settings.activeShortcutRecorderID = $0
            }
        )
    }
}

struct RecordingHotkeyRecorderView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        HotkeyRecorderControl(
            hotkey: settings.recordingHotkey,
            defaultHotkey: .defaultRecording,
            setHotkey: {
                settings.setRecordingHotkey($0)
                settings.recordingHotkeyEnabled = true
            },
            resetHotkey: {
                settings.resetRecordingHotkey()
            },
            isEnabled: settings.recordingHotkeyEnabled,
            activeRecorderID: settings.activeShortcutRecorderID,
            setActiveRecorderID: {
                settings.activeShortcutRecorderID = $0
            }
        )
    }
}

struct HotkeyRecorderControl: View {
    var hotkey: GlobalHotkey?
    var defaultHotkey: GlobalHotkey? = nil
    var setHotkey: (GlobalHotkey) -> Void
    var resetHotkey: (() -> Void)? = nil
    var isEnabled: Bool
    var activeRecorderID: UUID?
    var setActiveRecorderID: (UUID?) -> Void = { _ in }

    var inlineAppName: String? = nil
    var validate: (GlobalHotkey) -> String? = { _ in nil }
    @State private var recorderID = UUID()
    @State private var hitArea = RecorderHitArea.Reference()
    @State private var isRecording = false
    @State private var recordingWindow = DialogWindowReference()
    @State private var localMonitor: Any?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let inlineAppName {
                Button {
                    isRecording ? stopRecording() : startRecording()
                } label: {
                    Text(isRecording ? "Press keys…" : hotkey?.displayString ?? "Record Hotkey")
                        .font(.system(size: 12, weight: hotkey == nil ? .regular : .semibold,
                                      design: hotkey == nil ? .default : .monospaced))
                        .foregroundStyle(isRecording ? BoxTheme.accent :
                                            hotkey == nil ? BoxTheme.secondaryText : BoxTheme.primaryText)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .background(isRecording ? BoxTheme.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(
                            isRecording ? BoxTheme.accent : hotkey == nil ? Color.clear : BoxTheme.separator))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background {
                    if isRecording { RecorderHitArea(reference: hitArea) }
                }
                .accessibilityLabel(isRecording ? "Cancel recording" : "Record hotkey for \(inlineAppName)")
                .accessibilityValue(hotkey?.displayString ?? "Unassigned")
                .help(isRecording ? "Press Esc to cancel" : "Record a hotkey for \(inlineAppName)")
            } else {
                HStack(spacing: 10) {
                    Text(isRecording ? "Press shortcut…" : hotkey?.displayString ?? "Unassigned")
                        .font(.system(.body, design: .monospaced).weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(minWidth: 108)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.07)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.08), lineWidth: 1))

                    Button(isRecording ? "Cancel" : hotkey == nil ? "Record" : "Change") {
                        isRecording ? stopRecording() : startRecording()
                    }

                    if let resetHotkey {
                        Button("Reset") {
                            stopRecording()
                            resetHotkey()
                        }
                        .disabled(hotkey == defaultHotkey)
                    }
                }
            }
            if let message {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(BoxTheme.secondaryText)
            }
        }
        .onChange(of: activeRecorderID) { activeID in
            guard isRecording, activeID != recorderID else { return }
            stopRecording(releaseActiveRecorder: false)
        }
        .onChange(of: isEnabled) { enabled in
            if !enabled {
                stopRecording()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if isRecording, let window = note.object as? NSWindow, window === recordingWindow.window {
                stopRecording()
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        stopRecording()
        setActiveRecorderID(recorderID)
        recordingWindow.window = NSApp.keyWindow
        isRecording = true
        message = inlineAppName == nil ? "Use a modifier with a key. Esc cancels." : nil
        let events: NSEvent.EventTypeMask = inlineAppName == nil ? [.keyDown] : [.keyDown, .leftMouseDown, .rightMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { event in
            // Let the active button handle its own second click. Cancelling on
            // mouse-down here would make the button start again on mouse-up.
            if event.type == .leftMouseDown, let area = hitArea.view, event.window === area.window,
               area.visibleRect.contains(area.convert(event.locationInWindow, from: nil)) { return event }
            guard event.type == .keyDown, event.window === recordingWindow.window, recordingWindow.window?.isKeyWindow == true else {
                stopRecording()
                return event
            }
            capture(event)
            return nil
        }
    }

    private func capture(_ event: NSEvent) {
        if event.keyCode == 53 {
            stopRecording()
            return
        }

        guard let hotkey = GlobalHotkey.from(event: event) else {
            message = "That shortcut is not valid. Add a modifier and a regular key."
            return
        }

        if let issue = validate(hotkey) {
            message = issue
            return
        }
        setHotkey(hotkey)
        stopRecording()
    }

    private func stopRecording(releaseActiveRecorder: Bool = true) {
        let wasRecording = isRecording
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        localMonitor = nil
        isRecording = false
        message = nil
        if wasRecording, releaseActiveRecorder {
            setActiveRecorderID(nil)
        }
        recordingWindow.window = nil
    }
}

private struct RecorderHitArea: NSViewRepresentable {
    final class Reference { weak var view: NSView? }
    let reference: Reference
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        reference.view = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
