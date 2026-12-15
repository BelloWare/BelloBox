import AppKit

/// One user-selected application per bundle ID. Never interpret a saved path
/// as a document, a URL to open, or an executable command.
struct AppShortcut: Identifiable, Codable, Equatable {
    let id: String
    let path: String
    let name: String
    var enabled = true
    private var keyCode: UInt16?
    private var modifiers: UInt?

    var hotkey: GlobalHotkey? {
        get {
            guard let keyCode, let modifiers else { return nil }
            return GlobalHotkey(keyCode: keyCode, modifiers: .init(rawValue: modifiers))
        }
        set {
            keyCode = newValue?.keyCode
            modifiers = newValue?.modifiers.rawValue
        }
    }

    init?(url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: url),
              let identifier = bundle.bundleIdentifier, !identifier.isEmpty,
              bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
              bundle.executableURL != nil else { return nil }
        id = identifier
        path = url.standardizedFileURL.path
        let display = FileManager.default.displayName(atPath: path)
        name = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
    }

    static func accepts(_ key: GlobalHotkey) -> Bool {
        key.isValid && key.keyCode < 128 && key.keyCode != 63 &&
            !key.modifiers.intersection([.command, .option, .control]).isEmpty
    }

    static func load(_ data: Data?) -> [Self] {
        guard let data, let saved = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        var seen = Set<String>()
        return saved.filter {
            !$0.id.isEmpty && !$0.name.isEmpty && $0.path.hasPrefix("/") &&
            $0.path.lowercased().hasSuffix(".app") && ($0.hotkey.map(Self.accepts) ?? true) &&
            seen.insert($0.id).inserted
        }
    }

    func resolve(lookup: (String) -> URL?) -> URL? {
        let original = URL(fileURLWithPath: path)
        if Self(url: original)?.id == id { return original }
        guard let moved = lookup(id), Self(url: moved)?.id == id else { return nil }
        return moved
    }

    @MainActor func open() {
        let workspace = NSWorkspace.shared
        guard let url = resolve(lookup: workspace.urlForApplication(withBundleIdentifier:)) else {
            OverlayTooltipPresenter.shared.showNotice("Can’t find \(name). Choose it again in App Shortcuts.")
            return
        }
        // Launch Services sends a reopen event to an existing instance, including
        // apps with no open windows. It also handles hidden apps and other Spaces.
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        options.createsNewApplicationInstance = false
        workspace.openApplication(at: url, configuration: options) { app, error in
            if error != nil || app == nil {
                DispatchQueue.main.async {
                    OverlayTooltipPresenter.shared.showNotice("Couldn’t open \(name). Check App Shortcuts in Settings.")
                }
            }
        }
    }
}

extension AppSettings {
    func shortcutConflict(_ key: GlobalHotkey, excluding id: String) -> String? {
        if globalHotkeyEnabled && key == globalHotkey { return "Search" }
        if screenshotHotkeyEnabled && key == screenshotHotkey { return "Screenshot" }
        if recordingHotkeyEnabled && key == recordingHotkey { return "Recording" }
        return appShortcuts.first { $0.id != id && $0.enabled && $0.hotkey == key }?.name
    }

    func addApplication(_ app: AppShortcut) {
        var updated = app
        if let previous = appShortcuts.first(where: { $0.id == app.id }) {
            updated.hotkey = previous.hotkey
            updated.enabled = previous.enabled
        }
        appShortcuts = [updated] + appShortcuts.filter { $0.id != app.id }
    }
}
