import SwiftUI

/// A one-line field in a tool window, Settings or Setup. Native, so typing and
/// changes a button makes share the window's undo history in the order they
/// happened, and addresses, patterns and names stay literal (SwiftUI's own field
/// keeps a separate history and swaps in smart quotes and dashes).
struct ToolField: View {
    let placeholder: String
    @Binding var text: String
    var label: String?
    var monospaced = false
    var focusesWhenAttached = false
    /// Takes the cursor even from another field: the user just asked for this one.
    var takesFocus = false
    /// nil: Return is left to the window's default button.
    var onSubmit: (() -> Void)?
    /// nil: Escape is left to the window.
    var onEscape: (() -> Void)?

    init(_ placeholder: String, text: Binding<String>, label: String? = nil, monospaced: Bool = false,
         focusesWhenAttached: Bool = false, takesFocus: Bool = false, onSubmit: (() -> Void)? = nil,
         onEscape: (() -> Void)? = nil) {
        self.placeholder = placeholder
        _text = text
        self.label = label
        self.monospaced = monospaced
        self.focusesWhenAttached = focusesWhenAttached
        self.takesFocus = takesFocus
        self.onSubmit = onSubmit
        self.onEscape = onEscape
    }

    var body: some View {
        LauncherSearchField(text: $text, onMove: { _ in }, onSubmit: { onSubmit?() }, onEscape: onEscape, onReady: { _ in },
                            placeholder: placeholder, accessibilityID: "toolField_" + (label ?? placeholder),
                            accessibilityLabel: label ?? placeholder, fontSize: 13, focusesWhenAttached: focusesWhenAttached,
                            takesFocus: takesFocus, sharesUndo: true, returnPressesDefaultButton: onSubmit == nil, monospaced: monospaced, consumesVerticalArrows: false)
            .frame(height: 16)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .toolSurface(.input, cornerRadius: 6)
    }
}
