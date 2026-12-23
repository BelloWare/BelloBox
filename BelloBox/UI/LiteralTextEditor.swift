import AppKit
import SwiftUI

/// Utility inputs must preserve literal characters. Native text editing keeps
/// selection, undo, input methods and accessibility while disabling prose-only
/// substitutions such as curly quotes, em dashes and automatic replacements.
struct LiteralTextEditor: NSViewRepresentable {
    @Binding var text: String
    var label: String
    /// Shown while nothing is typed, and gone as soon as an input method starts a word.
    var placeholder: String? = nil
    var monospaced = false
    var focusesWhenAttached = false
    var fontSize: CGFloat? = nil
    /// In a form, Tab goes to the next field instead of typing a tab.
    var tabMovesFocus = false
    /// Return sends (⇧Return and ⌥Return start a new line). nil: Return is a new line.
    var onSubmit: (() -> Void)? = nil
    /// The height the text needs, for a box that grows with it.
    var onHeightChange: ((CGFloat) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = SearchableScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = LiteralTextView(frame: .zero)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.textColor = NSColor(BoxTheme.primaryText)
        editor.font = monospaced ? .monospacedSystemFont(ofSize: fontSize ?? 12, weight: .regular) : .systemFont(ofSize: fontSize ?? 13)
        editor.textContainerInset = NSSize(width: 2, height: 4)
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.configureLiteralInput()
        editor.usesFindBar = true
        editor.isIncrementalSearchingEnabled = true
        editor.tabMovesFocus = tabMovesFocus
        editor.onSubmit = onSubmit
        editor.onHeightChange = onHeightChange
        editor.string = text
        editor.placeholder = placeholder
        editor.setAccessibilityLabel(label)
        if let placeholder { editor.setAccessibilityPlaceholderValue(placeholder) }
        editor.focusesWhenAttached = focusesWhenAttached
        editor.delegate = context.coordinator
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? LiteralTextView else { return }
        editor.isEditable = context.environment.isEnabled
        editor.onSubmit = onSubmit
        editor.onHeightChange = onHeightChange
        editor.placeholder = placeholder
        guard editor.string != text, !editor.hasMarkedText() else { return }
        context.coordinator.replaceText(in: editor, with: text)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: LiteralTextEditor
        private var isReplacing = false
        init(_ parent: LiteralTextEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard !isReplacing, let editor = notification.object as? NSTextView else { return }
            parent.text = editor.string
        }

        /// The app changed the draft itself (Clear, Paste, Reset): an edit like
        /// any other, so ⌘Z brings back what was there and earlier typing stays
        /// undoable after it.
        func replaceText(in editor: LiteralTextView, with text: String) {
            guard editor.window != nil, let undo = editor.undoManager, !undo.isUndoing, !undo.isRedoing else {
                editor.string = text
                return
            }
            isReplacing = true
            defer { isReplacing = false }
            let all = NSRange(location: 0, length: (editor.string as NSString).length)
            editor.breakUndoCoalescing()
            guard editor.shouldChangeText(in: all, replacementString: text) else {
                // Not editable right now, so nothing was recorded: ranges of
                // earlier edits must not be applied to the new text.
                editor.string = text
                undo.removeAllActions(withTarget: editor)
                return
            }
            editor.textStorage?.replaceCharacters(in: all, with: NSAttributedString(string: text, attributes: editor.typingAttributes))
            editor.didChangeText()
            editor.breakUndoCoalescing()
        }

        /// Shows the bound text without recording it; the change is already in
        /// the window's undo history (see `UtilityWorkbenchModel.edit`).
        func adoptBoundText(in editor: LiteralTextView) {
            guard !editor.string.utf8.elementsEqual(parent.text.utf8), !editor.hasMarkedText() else { return }
            editor.breakUndoCoalescing()
            editor.string = parent.text
        }
    }
}

final class LiteralTextView: NSTextView {
    var placeholder: String? { didSet { if placeholder != oldValue { needsDisplay = true } } }
    var focusesWhenAttached = false
    var tabMovesFocus = false
    var onSubmit: (() -> Void)?
    var onHeightChange: ((CGFloat) -> Void)?
    private var reportedHeight: CGFloat = 0
    private var didSetInitialFocus = false
    override var needsPanelToBecomeKey: Bool { true }

    func configureLiteralInput() {
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { didSetInitialFocus = false }
        guard window != nil, focusesWhenAttached, !didSetInitialFocus else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.isVisible, !self.didSetInitialFocus else { return }
            self.didSetInitialFocus = true
            window.makeFirstResponder(self)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        reportHeight()
    }

    override func didChangeText() {
        super.didChangeText()
        reportHeight()
        if placeholder != nil { needsDisplay = true }
    }

    // A composed word is in `string` before it counts as a change.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if placeholder != nil { needsDisplay = true }
    }

    override var string: String { didSet { if placeholder != nil { needsDisplay = true } } }

    /// The hint to draw now, or nil when there is any text, composed or typed.
    var visiblePlaceholder: String? { string.isEmpty ? placeholder : nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let hint = visiblePlaceholder else { return }
        let origin = textContainerOrigin, padding = textContainer?.lineFragmentPadding ?? 0
        let area = NSRect(x: origin.x + padding, y: origin.y, width: max(0, bounds.width - 2 * (origin.x + padding)), height: max(0, bounds.height - origin.y))
        (hint as NSString).draw(with: area, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor(BoxTheme.secondaryText)])
    }

    /// Measured from the lines, not the view, which never gets smaller than its box.
    private func reportHeight() {
        guard onHeightChange != nil, let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        let height = ceil(max(layoutManager.usedRect(for: textContainer).height, layoutManager.extraLineFragmentRect.maxY)) + textContainerInset.height * 2
        guard abs(height - reportedHeight) > 0.5 else { return }
        reportedHeight = height
        DispatchQueue.main.async { [weak self] in self?.onHeightChange?(height) }
    }

    override func insertNewline(_ sender: Any?) {
        let modifiers = NSApp.currentEvent?.modifierFlags ?? []
        guard let onSubmit, modifiers.isDisjoint(with: [.shift, .option]) else { return super.insertNewline(sender) }
        onSubmit()
    }

    override func insertTab(_ sender: Any?) {
        if tabMovesFocus { window?.selectKeyView(following: self) } else { super.insertTab(sender) }
    }
    /// ⇧Tab types nothing in a text view, so it always steps back to the control before it.
    override func insertBacktab(_ sender: Any?) { window?.selectKeyView(preceding: self) }

    static func initialEditor(in view: NSView) -> LiteralTextView? {
        if let editor = view as? LiteralTextView, editor.focusesWhenAttached { return editor }
        return view.subviews.lazy.compactMap { initialEditor(in: $0) }.first
    }
}

/// A question box: one line that grows with what is typed or pasted, up to six
/// lines. Return sends; ⇧Return starts a new line.
struct PromptField: View {
    @Binding var text: String
    var placeholder: String
    var onSubmit: () -> Void
    /// How much taller than one line the box is now.
    var onExtraHeight: (CGFloat) -> Void = { _ in }
    @State private var height: CGFloat = Self.lineHeight

    static let lineHeight: CGFloat = 24
    static let maximumHeight: CGFloat = 104

    var body: some View {
        LiteralTextEditor(text: $text, label: placeholder, placeholder: placeholder, focusesWhenAttached: true, tabMovesFocus: true, onSubmit: onSubmit) { needed in
            let fitted = min(Self.maximumHeight, max(Self.lineHeight, needed))
            guard fitted != height else { return }
            height = fitted
            onExtraHeight(fitted - Self.lineHeight)
        }
        .frame(height: height)
        .padding(.horizontal, 4).padding(.vertical, 3)
        .toolSurface(.input, cornerRadius: 6)
    }
}
