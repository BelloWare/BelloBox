import AppKit
import SwiftUI

/// Hosts the home window. Sizing is set before centering so the window lands in
/// the middle of the screen.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private var navigation: WindowNavigation<HomeCategory>?

    func show(
        settings: AppSettings,
        canCheckForUpdates: Bool,
        category: HomeCategory? = nil,
        onOpenSettings: @escaping () -> Void,
        onOpenGuide: @escaping () -> Void,
        onOpenLauncher: @escaping () -> Void,
        onCapture: @escaping () -> Void,
        onScrollCapture: @escaping () -> Void,
        onRecord: @escaping () -> Void,
        onOpenQR: @escaping () -> Void,
        onOpenTextTools: @escaping () -> Void,
        onOpenWorldClock: @escaping () -> Void,
        onCheckForUpdates: @escaping () -> Void,
        onOpenTool: @escaping (LauncherCommand) -> Void = { _ in }
    ) {
        if let window {
            if let category { navigation?.requested = category }
            AppActivation.bringAppForward()
            AppWindowChrome.place(window, on: window.screen, centered: false)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let navigation = WindowNavigation<HomeCategory>(category)
        let keyboard = HomeKeyboard()
        self.navigation = navigation
        let view = MainView(
            settings: settings,
            canCheckForUpdates: canCheckForUpdates,
            onOpenSettings: onOpenSettings,
            onOpenGuide: onOpenGuide,
            onOpenLauncher: onOpenLauncher,
            onCapture: onCapture,
            onScrollCapture: onScrollCapture,
            onRecord: onRecord,
            onOpenQR: onOpenQR,
            onOpenTextTools: onOpenTextTools,
            onOpenWorldClock: onOpenWorldClock,
            onCheckForUpdates: onCheckForUpdates,
            onOpenTool: onOpenTool,
            navigation: navigation,
            keyboard: keyboard
        )
        let hosting = NSHostingController(rootView: ToolViewport(minimumSize: NSSize(width: 700, height: 520)) { view }
            .workspaceBackground().windowSurfacePreferences(settings))
        let window = HomeWindow(contentViewController: hosting)
        window.keyboard = keyboard
        AppWindowChrome.apply(to: window, title: "Bello Box")
        window.delegate = self
        AppWindowChrome.size(window, content: NSSize(width: 1000, height: 760), minimum: NSSize(width: 700, height: 520))
        AppWindowChrome.place(window, centered: true)
        self.window = window

        AppActivation.bringAppForward()
        window.makeKeyAndOrderFront(nil)
    }

    func hide() { window?.orderOut(nil) }
    func unhide() {
        guard let window else { return }
        // Switching to another app also ends a capture; that must not pull this one back.
        if NSApp.isActive { window.makeKeyAndOrderFront(nil) } else { window.orderBack(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        navigation = nil
    }
}

/// What the home view does with keys the window hands it.
@MainActor
final class HomeKeyboard {
    enum Move { case up, down, left, right }
    /// Moves through the search results; false leaves the key to the text field.
    var onMove: (Move) -> Bool = { _ in false }
}

/// Typing anywhere in Home searches, and the arrows walk the results while the
/// cursor stays in the search field.
final class HomeWindow: NSWindow {
    var keyboard: HomeKeyboard?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, attachedSheet == nil, handleKey(event) { return }
        super.sendEvent(event)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if let editor = firstResponder as? NSTextView {
            guard modifiers.isEmpty, !editor.hasMarkedText() else { return false }
            switch event.keyCode {
            case 125: return keyboard?.onMove(.down) ?? false
            case 126: return keyboard?.onMove(.up) ?? false
            case 123: return keyboard?.onMove(.left) ?? false
            case 124: return keyboard?.onMove(.right) ?? false
            default: return false
            }
        }
        // Space and Return belong to a focused button.
        guard modifiers.isSubset(of: [.shift, .option]), let scalar = event.characters?.unicodeScalars.first,
              scalar.value > 0x20, scalar.value != 0x7F, !(0xF700...0xF8FF).contains(scalar.value),
              let field = Self.searchField(in: contentView), makeFirstResponder(field) else { return false }
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        return false // the field editor now gets the key, through its input method
    }

    private static func searchField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable, !field.isHiddenOrHasHiddenAncestor { return field }
        return view.subviews.lazy.compactMap { searchField(in: $0) }.first
    }
}
