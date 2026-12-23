import AppKit
import SwiftUI

/// A field's own typing first, then the window's history. AppKit gives every field
/// a private history because all fields share one editor, so ⌘Z in a field could
/// never reach what a button had changed.
final class FieldUndoManager: UndoManager {
    weak var window: UndoManager?

    override var canUndo: Bool { super.canUndo || window?.canUndo == true }
    override var canRedo: Bool { super.canRedo || window?.canRedo == true }
    override var undoActionName: String { super.canUndo ? super.undoActionName : window?.undoActionName ?? "" }
    override var redoActionName: String { super.canRedo ? super.redoActionName : window?.redoActionName ?? "" }
    override var undoMenuItemTitle: String { super.canUndo ? super.undoMenuItemTitle : window?.undoMenuItemTitle ?? super.undoMenuItemTitle }
    override var redoMenuItemTitle: String { super.canRedo ? super.redoMenuItemTitle : window?.redoMenuItemTitle ?? super.redoMenuItemTitle }
    var hasOwnSteps: Bool { super.canUndo || super.canRedo }

    override func undo() {
        guard !super.canUndo else { return super.undo() }
        // The field's text may change: steps that refer to it no longer apply.
        removeAllActions()
        window?.undo()
    }
    override func redo() {
        guard !super.canRedo else { return super.redo() }
        removeAllActions()
        window?.redo()
    }
}

final class LauncherSearchTextField: NSTextField {
    /// Set when the field's typing belongs to the window's undo history.
    var sharedUndo: FieldUndoManager?

    @objc(undoManagerForTextView:) func undoManager(for textView: NSTextView) -> UndoManager? {
        guard let sharedUndo else { return ownUndo }
        sharedUndo.window = window?.undoManager
        return sharedUndo
    }
    private let ownUndo = UndoManager()
    /// Steps belong to the text they were typed over.
    func forgetTyping() { (sharedUndo ?? ownUndo).removeAllActions() }

    /// The palette's search field claims focus as soon as it is attached.
    /// Secondary fields (the copilot question, preview inputs) wait for a click instead.
    var focusesWhenAttached = true
    /// Once, on attaching: the user asked for this very field (Add Parameter).
    var takesFocus = false

    override var needsPanelToBecomeKey: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, focusesWhenAttached || takesFocus else { return }
        let interrupts = takesFocus
        takesFocus = false
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.isVisible else { return }
            // Never interrupt typing that already started in another field.
            if !interrupts, let editor = window.firstResponder as? NSTextView, editor.delegate !== self { return }
            if window.firstResponder !== self.currentEditor() { window.makeFirstResponder(self) }
        }
    }
}

/// Native first-responder ownership is reliable when opened from another app's hotkey.
struct LauncherSearchField: NSViewRepresentable {
    @Binding var text: String
    var onMove: (Int) -> Void
    var onSubmit: () -> Void
    /// nil: Escape is left to the window (a popup closes, a sheet cancels).
    var onEscape: (() -> Void)?
    var onReady: (LauncherSearchTextField) -> Void
    var placeholder = "Search, or type a sum, a date or a time in a city…"
    var accessibilityID = "launcherSearch"
    var accessibilityLabel = "Search apps and tools"
    var fontSize: CGFloat = 19
    var focusesWhenAttached = true
    var takesFocus = false
    /// Typing becomes a step in the window's undo history once the field is left
    /// or a button changes something.
    var sharesUndo = false
    /// Return presses the window's default button (Continue in Setup), as in any Mac form.
    var returnPressesDefaultButton = false
    var monospaced = false
    /// Whether Up/Down are reported through `onMove` (the search field) or
    /// left to the field's own editing (preview inputs).
    var consumesVerticalArrows = true
    /// The palette search field while a tool is open: still attached (so it
    /// can take focus at once when the tool closes) but disabled, so Tab
    /// skips it, and hidden from assistive technology.
    var parked = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> LauncherSearchTextField {
        let field = LauncherSearchTextField()
        field.focusesWhenAttached = focusesWhenAttached
        field.takesFocus = takesFocus
        if sharesUndo { field.sharedUndo = FieldUndoManager() }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = monospaced ? .monospacedSystemFont(ofSize: fontSize, weight: .regular) : .systemFont(ofSize: fontSize, weight: .regular)
        field.textColor = NSColor(BoxTheme.primaryText)
        field.placeholderString = placeholder
        field.maximumNumberOfLines = 1
        field.cell?.isScrollable = true
        field.identifier = NSUserInterfaceItemIdentifier(accessibilityID)
        field.setAccessibilityIdentifier(accessibilityID)
        field.setAccessibilityLabel(accessibilityLabel)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        onReady(field)
        return field
    }
    func updateNSView(_ field: LauncherSearchTextField, context: Context) {
        context.coordinator.parent = self
        context.coordinator.adoptBoundText(in: field)
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        field.isEnabled = context.environment.isEnabled && !parked
        field.setAccessibilityHidden(parked)
        onReady(field)
    }
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: LauncherSearchField
        init(_ parent: LauncherSearchField) { self.parent = parent }
        /// The app changed the bound text and recorded it for undo.
        func adoptBoundText(in field: LauncherSearchTextField) {
            guard !field.stringValue.utf8.elementsEqual(parent.text.utf8) else { return }
            if let editor = field.currentEditor() as? NSTextView {
                guard !editor.hasMarkedText() else { return }
                editor.breakUndoCoalescing()
                editor.string = parent.text
            }
            typedOver = nil
            field.forgetTyping()
            field.stringValue = parent.text
        }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if typedOver == nil { typedOver = parent.text }
            parent.text = field.stringValue
        }
        /// What the field held before the typing that is not in the window's history yet.
        private var typedOver: String?
        func controlTextDidEndEditing(_ notification: Notification) {
            if let field = notification.object as? LauncherSearchTextField { commitTyping(in: field) }
        }
        func commitTyping(in field: LauncherSearchTextField) {
            defer { typedOver = nil; field.forgetTyping() }
            guard parent.sharesUndo, let before = typedOver, before != parent.text, let undo = field.window?.undoManager else { return }
            undo.registerSeparateStep { Self.remember(before, now: parent.text, in: parent.$text, undo: undo) }
        }
        /// Through the binding, not this field: its row may have been removed and brought back since.
        private static func remember(_ before: String, now: String, in text: Binding<String>, undo: UndoManager) {
            undo.registerUndo(withTarget: undo) { undo in
                text.wrappedValue = before
                remember(now, now: before, in: text, undo: undo)
            }
            undo.setActionName("Typing")
        }
        func controlTextDidBeginEditing(_ notification: Notification) {
            // Patterns, URLs and expressions must stay literal: no smart quotes,
            // dashes, or replacements from the shared field editor.
            guard let field = notification.object as? NSTextField, let editor = field.currentEditor() as? NSTextView else { return }
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isContinuousSpellCheckingEnabled = false
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveDown(_:)):
                guard parent.consumesVerticalArrows else { return false }
                parent.onMove(1)
            case #selector(NSResponder.moveUp(_:)):
                guard parent.consumesVerticalArrows else { return false }
                parent.onMove(-1)
            case #selector(NSResponder.insertNewline(_:)):
                guard !parent.returnPressesDefaultButton else { return false }
                parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)):
                guard let onEscape = parent.onEscape else { return false }
                onEscape()
            default: return false
            }
            return true
        }
    }
}

extension UndoManager {
    /// Two changes in one click are two steps: typing, then what the button did.
    func registerSeparateStep(_ register: () -> Void) {
        guard groupsByEvent, groupingLevel == 0 else { return register() }
        groupsByEvent = false
        beginUndoGrouping()
        register()
        endUndoGrouping()
        groupsByEvent = true
    }
}
