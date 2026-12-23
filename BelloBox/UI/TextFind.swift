import AppKit

/// ⌘F, ⌘G and ⇧⌘G for the native text in a tool: the standard find bar, on the
/// text someone would want searched.
@MainActor
enum TextFind {
    static func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let action: NSTextFinder.Action
        switch (event.charactersIgnoringModifiers?.lowercased(), modifiers) {
        case ("f", .command): action = .showFindInterface
        case ("g", .command): action = .nextMatch
        case ("g", [.command, .shift]): action = .previousMatch
        default: return false
        }
        guard let view = target(in: window) else { return false }
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        view.performTextFinderAction(sender)
        return true
    }

    /// Edit ▸ Find: every window already answers these keys in its own way, so
    /// the menu sends them the same keystroke.
    static func fromMenu(_ key: String, shift: Bool = false) {
        guard let window = NSApp.keyWindow, !isSending, let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: shift ? [.command, .shift] : .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
            keyCode: key == "f" ? 3 : 5) else { NSSound.beep(); return }
        isSending = true
        defer { isSending = false }
        if !window.performKeyEquivalent(with: event) { NSSound.beep() }
    }
    private static var isSending = false

    /// The text being read or edited when it is longer than its box; otherwise
    /// the result, which is what grows long.
    static func target(in window: NSWindow) -> NSTextView? {
        guard let root = window.contentView else { return nil }
        let focused = (window.firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? nil : $0 }
        if let focused, focused is LauncherOutputTextView || overflows(focused) { return focused }
        if let open = first(in: root, where: { $0.enclosingScrollView?.isFindBarVisible == true }) { return open }
        return first(in: root) { $0 is LauncherOutputTextView && !$0.string.isEmpty } ?? focused
    }

    private static func overflows(_ view: NSTextView) -> Bool {
        guard let scroll = view.enclosingScrollView else { return false }
        return view.frame.height > scroll.contentSize.height + 1
    }

    private static func first(in view: NSView, where matches: (NSTextView) -> Bool) -> NSTextView? {
        if let text = view as? NSTextView { return !text.isHiddenOrHasHiddenAncestor && matches(text) ? text : nil }
        for child in view.subviews { if let found = first(in: child, where: matches) { return found } }
        return nil
    }
}

extension NSEvent {
    /// A word is being composed (Pinyin, Kana…): Escape and Return belong to it.
    var belongsToInputMethod: Bool {
        ((window ?? NSApp.keyWindow)?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }
}

/// Closing the find bar leaves the keyboard with the text that was searched,
/// so Escape, the arrows and ⌘C go on from the match.
final class SearchableScrollView: NSScrollView {
    override var isFindBarVisible: Bool {
        didSet {
            guard oldValue, !isFindBarVisible, let documentView else { return }
            DispatchQueue.main.async { documentView.window?.makeFirstResponder(documentView) }
        }
    }
}
