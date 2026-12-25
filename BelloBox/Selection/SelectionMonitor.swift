import AppKit
import Carbon

/// Tells a press that can select text from a plain click. Only the former is worth asking
/// the other app about; a click on a button would otherwise bring the toolbar back over
/// text that was selected long ago.
struct SelectionGesture {
    private var pressed: (point: CGPoint, extends: Bool)?

    /// A double or triple click selects a word or a line, and a ⇧-click extends a selection.
    mutating func press(at point: CGPoint, clickCount: Int, shift: Bool) { pressed = (point, clickCount > 1 || shift) }

    mutating func release(at point: CGPoint) -> Bool {
        defer { pressed = nil }
        // The press was not seen, so nothing is known about it.
        guard let pressed else { return true }
        return pressed.extends || hypot(point.x - pressed.point.x, point.y - pressed.point.y) >= 3
    }
}

/// Watches for selection gestures system-wide (a left mouse-up that leaves text
/// selected) and a manual global hotkey, then reports the captured selection.
@MainActor
final class SelectionMonitor {
    private let accessibility: AccessibilityService

    private var mouseUpMonitor: Any?
    private var mouseDownMonitor: Any?
    private var hotkeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var hotkeyHandlerRef: EventHandlerRef?
    private var debounce: DispatchWorkItem?
    private var gesture = SelectionGesture()
    private var isRunning = false

    private let hotkeySignature: OSType = 0x42425848 // "BBXH"
    private let boardHotkeyID: UInt32 = 1
    private let screenshotHotkeyID: UInt32 = 2
    private let recordingHotkeyID: UInt32 = 3
    private let screenTextHotkeyID: UInt32 = 4

    var selectionMonitoringEnabled = true
    var hotkeyEnabled = true {
        didSet {
            guard hotkeyEnabled != oldValue else { return }
            refreshHotkeyRegistrationIfNeeded()
        }
    }
    var hotkey = GlobalHotkey.default {
        didSet {
            guard hotkey != oldValue else { return }
            refreshHotkeyRegistrationIfNeeded()
        }
    }
    var screenshotHotkeyEnabled = false {
        didSet {
            guard screenshotHotkeyEnabled != oldValue else { return }
            refreshHotkeyRegistrationIfNeeded()
        }
    }
    var screenshotHotkey = GlobalHotkey.defaultScreenshot {
        didSet {
            guard screenshotHotkey != oldValue else { return }
            refreshHotkeyRegistrationIfNeeded()
        }
    }
    var screenTextHotkeyEnabled = false {
        didSet {
            guard screenTextHotkeyEnabled != oldValue else { return }
            refreshHotkeyRegistrationIfNeeded()
        }
    }
    var screenTextHotkey = GlobalHotkey.defaultScreenText {
        didSet {
            guard screenTextHotkey != oldValue else { return }
            refreshHotkeyRegistrationIfNeeded()
        }
    }
    var recordingHotkeyEnabled = false {
        didSet {
            guard recordingHotkeyEnabled != oldValue else { return }
            refreshHotkeyRegistrationIfNeeded()
        }
    }
    var recordingHotkey = GlobalHotkey.defaultRecording {
        didSet {
            guard recordingHotkey != oldValue else { return }
            refreshHotkeyRegistrationIfNeeded()
        }
    }
    var appShortcuts: [AppShortcut] = [] {
        didSet {
            if oldValue != appShortcuts { refreshHotkeyRegistrationIfNeeded() }
        }
    }
    private var appBindings: [UInt32: AppShortcut] = [:]
    // Never recycle an event ID on edit. A queued press must not launch a different app.
    private var nextAppID: UInt32 = 5
    var onAppShortcut: ((AppShortcut) -> Void)?
    var onUnavailableApps: ((Set<String>) -> Void)?
    var hotkeysSuspended = false {
        didSet {
            guard hotkeysSuspended != oldValue else { return }
            refreshHotkeyRegistrationIfNeeded()
        }
    }
    var onSelection: ((TextSelection) -> Void)?
    var onMouseDown: (() -> Void)?
    var onHotkey: (() -> Void)?
    var onScreenshotHotkey: (() -> Void)?
    var onRecordingHotkey: (() -> Void)?
    var onScreenTextHotkey: (() -> Void)?

    init(accessibility: AccessibilityService) {
        self.accessibility = accessibility
    }

    deinit {
        MainActor.assumeIsolated {
            stop()
        }
    }

    func start() {
        stop()
        isRunning = true
        mouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.debounce?.cancel()
            if event.type == .leftMouseDown {
                self?.gesture.press(at: NSEvent.mouseLocation, clickCount: event.clickCount, shift: event.modifierFlags.contains(.shift))
            }
            self?.onMouseDown?()
        }
        mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            guard let self, self.gesture.release(at: NSEvent.mouseLocation) else { return }
            self.scheduleSelectionRead()
        }
        installHotkeysIfNeeded()
    }

    func stop() {
        debounce?.cancel()
        if let mouseUpMonitor {
            NSEvent.removeMonitor(mouseUpMonitor)
        }
        mouseUpMonitor = nil
        if let mouseDownMonitor { NSEvent.removeMonitor(mouseDownMonitor) }
        mouseDownMonitor = nil
        unregisterHotkey()
        isRunning = false
    }

    private func scheduleSelectionRead() {
        guard selectionMonitoringEnabled else { return }
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.selectionMonitoringEnabled else { return }
            if let selection = self.accessibility.readSelection() {
                self.onSelection?(selection)
            }
        }
        debounce = work
        // Give the host app a beat to finalize the selection after mouse-up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func handleRegisteredHotkey(id: UInt32) {
        guard !hotkeysSuspended, hotkeyRefs[id] != nil else { return }
        // A mouse-up read must not race the shortcut and mount a toolbar while
        // the shortcut is waiting for the host's Accessibility selection.
        debounce?.cancel()
        switch id {
        case boardHotkeyID:
            onHotkey?()
        case screenshotHotkeyID:
            onScreenshotHotkey?()
        case recordingHotkeyID:
            onRecordingHotkey?()
        case screenTextHotkeyID:
            onScreenTextHotkey?()
        default:
            if let app = appBindings[id] { onAppShortcut?(app) }
        }
    }

    private func refreshHotkeyRegistrationIfNeeded() {
        guard isRunning else { return }
        unregisterHotkey()
        installHotkeysIfNeeded()
    }

    private func installHotkeysIfNeeded() {
        guard !hotkeysSuspended else { return }
        let apps = appShortcuts.filter { $0.enabled && $0.hotkey.map(AppShortcut.accepts) == true }
        var unavailable = Set(apps.map(\.id))
        defer { onUnavailableApps?(unavailable) }
        guard !apps.isEmpty || (hotkeyEnabled && hotkey.isValid)
            || (screenshotHotkeyEnabled && screenshotHotkey.isValid)
            || (recordingHotkeyEnabled && recordingHotkey.isValid)
            || (screenTextHotkeyEnabled && screenTextHotkey.isValid)
        else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.hotkeyEventHandler,
            1,
            &eventType,
            userData,
            &hotkeyHandlerRef
        )
        guard handlerStatus == noErr else {
            NSLog("Bello Box failed to install hotkey handler: \(handlerStatus)")
            hotkeyHandlerRef = nil
            return
        }

        if hotkeyEnabled, hotkey.isValid {
            register(hotkey, id: boardHotkeyID, label: "board")
        }
        if screenshotHotkeyEnabled, screenshotHotkey.isValid {
            if hotkeyEnabled, screenshotHotkey == hotkey {
                NSLog("Bello Box screenshot hotkey matches the board hotkey; screenshot hotkey was not registered.")
            } else {
                register(screenshotHotkey, id: screenshotHotkeyID, label: "screenshot")
            }
        }
        if recordingHotkeyEnabled, recordingHotkey.isValid {
            if hotkeyEnabled, recordingHotkey == hotkey {
                NSLog("Bello Box recording hotkey matches the board hotkey; recording hotkey was not registered.")
            } else if screenshotHotkeyEnabled, recordingHotkey == screenshotHotkey {
                NSLog("Bello Box recording hotkey matches the screenshot hotkey; recording hotkey was not registered.")
            } else {
                register(recordingHotkey, id: recordingHotkeyID, label: "recording")
            }
        }

        var taken: [GlobalHotkey] = []
        if hotkeyEnabled { taken.append(hotkey) }
        if screenshotHotkeyEnabled { taken.append(screenshotHotkey) }
        if recordingHotkeyEnabled { taken.append(recordingHotkey) }
        if screenTextHotkeyEnabled, screenTextHotkey.isValid {
            if taken.contains(screenTextHotkey) {
                NSLog("Bello Box screen text hotkey matches another hotkey; it was not registered.")
            } else {
                taken.append(screenTextHotkey)
                register(screenTextHotkey, id: screenTextHotkeyID, label: "screen text")
            }
        }
        for app in apps {
            guard let key = app.hotkey, !taken.contains(key) else { continue }
            taken.append(key)
            let id = nextAppID
            nextAppID += 1
            register(key, id: id, label: "application", exclusive: true)
            if hotkeyRefs[id] != nil {
                appBindings[id] = app
                unavailable.remove(app.id)
            }
        }
        if hotkeyRefs.isEmpty { unregisterHotkey() }
    }

    private func register(_ hotkey: GlobalHotkey, id: UInt32, label: String, exclusive: Bool = false) {
        var ref: EventHotKeyRef?
        let carbonHotkeyID = EventHotKeyID(signature: hotkeySignature, id: id)
        let registerStatus = RegisterEventHotKey(
            UInt32(hotkey.keyCode),
            hotkey.carbonModifiers,
            carbonHotkeyID,
            GetApplicationEventTarget(),
            exclusive ? UInt32(kEventHotKeyExclusive) : 0,
            &ref
        )
        guard registerStatus == noErr, let ref else {
            NSLog("Bello Box failed to register \(label) hotkey \(hotkey.displayString): \(registerStatus)")
            return
        }
        hotkeyRefs[id] = ref
    }

    private func unregisterHotkey() {
        for ref in hotkeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotkeyRefs.removeAll()
        appBindings.removeAll()
        if let hotkeyHandlerRef {
            RemoveEventHandler(hotkeyHandlerRef)
            self.hotkeyHandlerRef = nil
        }
    }

    private static let hotkeyEventHandler: EventHandlerUPP = { _, event, userData in
        guard let event, let userData else { return noErr }

        var carbonHotkeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &carbonHotkeyID
        )
        guard status == noErr else { return noErr }

        let monitor = Unmanaged<SelectionMonitor>.fromOpaque(userData).takeUnretainedValue()
        Task { @MainActor in
            guard carbonHotkeyID.signature == monitor.hotkeySignature else { return }
            monitor.handleRegisteredHotkey(id: carbonHotkeyID.id)
        }
        return noErr
    }
}
