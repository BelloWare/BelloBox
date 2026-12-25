import AppKit
import Carbon
import SwiftUI

enum DictationKey: String, CaseIterable {
    case off, fn, rightOption, rightControl
    var label: String {
        switch self {
        case .off: return "Off"
        case .fn: return "Fn / Globe"
        case .rightOption: return "Right Option ⌥"
        case .rightControl: return "Right Control ⌃"
        }
    }
    var code: UInt16 {
        switch self {
        case .off: return .max
        case .fn: return UInt16(kVK_Function)
        case .rightOption: return UInt16(kVK_RightOption)
        case .rightControl: return UInt16(kVK_RightControl)
        }
    }
    var flag: NSEvent.ModifierFlags {
        switch self {
        case .off: return []
        case .fn: return .function
        case .rightOption: return .option
        case .rightControl: return .control
        }
    }
}

struct DictationGesture {
    enum Action { case arm, release, cancel }
    let key: DictationKey
    private(set) var held = false
    init(_ key: DictationKey) { self.key = key }

    mutating func flagsChanged(code: UInt16, flags: NSEvent.ModifierFlags) -> Action? {
        guard key != .off else { return nil }
        let relevant = flags.intersection([.function, .shift, .control, .option, .command])
        if held {
            if !relevant.contains(key.flag) {
                held = false
                return .release
            }
            if relevant != key.flag || code != key.code {
                held = false
                return .cancel
            }
        } else if code == key.code && relevant == key.flag {
            held = true
            return .arm
        }
        return nil
    }
}

enum DictationDelivery {
    enum Result: String {
        case empty = "No speech detected"
        case copied = "Copied to clipboard"
        case moved = "Focus changed or unavailable · copied only"
        case requested = "Copied · paste requested"
        case failed = "Couldn’t write to the clipboard"
        /// The connection or microphone failed after some words had arrived.
        case salvaged = "Interrupted · copied what was heard"
    }

    static func deliver(_ text: String, paste: Bool, copy: (String) -> Bool,
                        focused: () -> Bool, send: () -> Void) -> Result {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard copy(trimmed) else { return .failed }
        guard paste else { return .copied }
        guard focused() else { return .moved }
        send()
        return .requested
    }
}

/// A non-activating HUD. Only modifier transitions are monitored at rest.
/// While armed, a chord cancels dictation without consuming the other app's keys.
@MainActor
final class HoldDictation {
    private let settings: AppSettings
    private let accessibility: AccessibilityService
    private let makeSession: @MainActor (CaptionDelay) -> TranscriptionSession
    private let trusted: () -> Bool
    private let modifiers: () -> NSEvent.ModifierFlags
    private let board: NSPasteboard
    private var monitors = [Any]()
    private var interrupts = [Any]()
    private var lifecycle = [NSObjectProtocol]()
    private var gesture = DictationGesture(.off)
    private var panel: FloatingButtonPanel?
    private var session: TranscriptionSession?
    private var target: AccessibilityService.DictationTarget?
    private var task: Task<Void, Never>?
    private var paste = false
    var allowed: () -> Bool = { true }
    var busy: Bool { session != nil }

    init(settings: AppSettings, accessibility: AccessibilityService,
         trusted: @escaping () -> Bool = { AccessibilityService.isTrusted },
         modifiers: @escaping () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags },
         board: NSPasteboard = .general,
         makeSession: @escaping @MainActor (CaptionDelay) -> TranscriptionSession = { TranscriptionSession(replay: false, delay: $0) }) {
        self.makeSession = makeSession
        self.trusted = trusted
        self.modifiers = modifiers
        self.board = board
        self.gesture = DictationGesture(settings.dictationKey)
        self.settings = settings
        self.accessibility = accessibility
    }

    deinit {
        MainActor.assumeIsolated {
            reset()
            monitors.forEach(NSEvent.removeMonitor)
        }
    }

    func configure() {
        reset()
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        gesture = DictationGesture(settings.dictationKey)
        guard settings.dictationKey != .off, AccessibilityService.isTrusted else { return }
        monitors = observe(.flagsChanged) { [weak self] event in
            self?.handle(code: event.keyCode, flags: event.modifierFlags)
        }
    }

    private func observe(_ mask: NSEvent.EventTypeMask, _ action: @escaping (NSEvent) -> Void) -> [Any] {
        [NSEvent.addGlobalMonitorForEvents(matching: mask, handler: action),
         NSEvent.addLocalMonitorForEvents(matching: mask) { event in action(event); return event }]
            .compactMap { $0 }
    }

    func handle(code: UInt16, flags: NSEvent.ModifierFlags) {
        switch gesture.flagsChanged(code: code, flags: flags) {
        case .arm:
            guard !busy, settings.activeShortcutRecorderID == nil, allowed(), trusted(),
                  !IsSecureEventInputEnabled() else { return }
            reset()
            let workspace = NSWorkspace.shared.notificationCenter
            lifecycle = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification].map { name in
                workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reset() }
                }
            }
            lifecycle.append(workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.target = nil }
            })
            interrupts = observe([.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self else { return }
                let escaped = event.type == .keyDown && event.keyCode == kVK_Escape
                if escaped || (self.gesture.held && (event.type == .keyDown || self.session == nil) && self.session?.phase != .finishing) {
                    self.reset()
                } else {
                    // Editing while waiting for the last words invalidates paste.
                    self.target = nil
                }
            }
            task = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 160_000_000)
                guard !Task.isCancelled, let self else { return }
                guard self.gesture.held, self.allowed(), self.trusted(),
                      self.settings.activeShortcutRecorderID == nil, !IsSecureEventInputEnabled(),
                      self.modifiers().contains(self.gesture.key.flag) else { self.reset(); return }
                self.begin()
            }
        case .cancel:
            if session?.phase != .finishing { reset() }
        case .release:
            guard let session else { reset(); return }
            if session.phase == .live || session.phase == .preparing { session.stop() }
        case nil: break
        }
    }

    private func begin() {
        paste = settings.pasteDictation
        target = paste ? accessibility.dictationTarget() : nil
        let session = makeSession(settings.captionDelay)
        self.session = session
        let screen = ScreenPlacement.screen(containing: NSEvent.mouseLocation).visibleFrame
        let width = min(480, screen.width - 24)
        let frame = NSRect(x: screen.midX - width / 2, y: screen.minY + 36, width: width, height: 124)
        let panel = FloatingButtonPanel(contentRect: frame)
        panel.ignoresMouseEvents = true
        panel.sharingType = .none
        self.panel = panel
        show(session)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        session.start(settings: settings, bufferWhileConnecting: true)
        task = Task { [weak self, weak session] in
            while let session, session.active {
                try? await Task.sleep(nanoseconds: 80_000_000)
                guard !Task.isCancelled, let self else { return }
                if !self.trusted() || IsSecureEventInputEnabled() {
                    self.reset()
                    return
                }
                // Recover a key-up swallowed by a different Space or menu.
                if self.gesture.held && !self.modifiers().contains(self.gesture.key.flag) {
                    self.handle(code: self.gesture.key.code, flags: [])
                }
            }
            guard !Task.isCancelled, let self, let session else { return }
            self.finish(session)
        }
    }

    private func finish(_ session: TranscriptionSession) {
        let message: String
        if let error = session.failure {
            let heard = session.segments.map(\.text).joined(separator: " ")
            let kept = DictationDelivery.deliver(heard, paste: false, copy: { text in
                board.clearContents()
                return board.setString(text, forType: .string)
            }, focused: { false }, send: {})
            message = kept == .copied ? DictationDelivery.Result.salvaged.rawValue : error.message
        } else if session.phase == .complete {
            var revision = board.changeCount
            let result = DictationDelivery.deliver(session.segments.map(\.text).joined(separator: " "),
                paste: paste && session.elapsed < 1800, copy: { text in
                    board.clearContents()
                    guard board.setString(text, forType: .string) else { return false }
                    revision = board.changeCount
                    return true
                }, focused: {
                    guard let target, !IsSecureEventInputEnabled(), allowed(),
                          NSEvent.modifierFlags.intersection([.command, .option, .control, .shift, .function]).isEmpty
                    else { return false }
                    return accessibility.stillFocused(target) && board.changeCount == revision
                }, send: {
                    if let target { AccessibilityService.postCommandKey(AccessibilityService.keyV, to: target.source.app.processIdentifier) }
                })
            message = result.rawValue
        } else { reset(); return }
        show(session, message: message)
        target = nil
        self.session = nil
        removeInterrupts()
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: session.failure == nil ? 1_600_000_000 : 4_000_000_000)
            if !Task.isCancelled { self?.reset() }
        }
    }

    private func show(_ session: TranscriptionSession, message: String? = nil) {
        panel?.contentView = NSHostingView(rootView: DictationHUD(session: session, message: message, paste: paste)
            .workspaceBackground(role: .popup).clipShape(RoundedRectangle(cornerRadius: 18))
            .windowSurfacePreferences(settings))
    }

    private func removeInterrupts() {
        lifecycle.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        lifecycle.removeAll()
        interrupts.forEach(NSEvent.removeMonitor)
        interrupts.removeAll()
    }

    func reset() {
        task?.cancel()
        task = nil
        session?.clear()
        session = nil
        target = nil
        panel?.orderOut(nil)
        panel = nil
        removeInterrupts()
    }
}

struct DictationHUD: View {
    @ObservedObject var session: TranscriptionSession
    let message: String?
    let paste: Bool

    private var status: String {
        if let message { return message }
        if session.phase == .finishing { return "Finishing…" }
        if session.reconnecting { return "Reconnecting…" }
        if session.phase == .preparing { return "Starting microphone…" }
        return session.ready ? "Listening" : "Listening · connecting…"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: session.failure != nil ? "exclamationmark.triangle.fill" : "waveform")
                Text(status).font(.headline).lineLimit(3)
                Spacer(minLength: 0)
                if session.phase == .live {
                    ProgressView(value: session.level).frame(width: 64)
                    Text(paste ? "Release to paste" : "Release to copy").font(.caption)
                }
            }.foregroundStyle(session.failure == nil ? BoxTheme.accent : BoxTheme.danger)
            if session.segments.isEmpty {
                if message == nil { Text("Speak naturally · Esc to cancel").foregroundStyle(BoxTheme.secondaryText) }
            } else {
                Text(session.segments.suffix(3).map(\.text).joined(separator: " ").suffix(360))
                    .font(.system(size: 16, weight: .medium)).lineLimit(3).truncationMode(.head)
                    .foregroundStyle(BoxTheme.primaryText)
            }
        }.padding(.horizontal, 18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .accentColor(BoxTheme.accentFill)
    }
}
