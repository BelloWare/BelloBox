import AppKit
import SwiftUI

/// Shared color, surface, and control tokens for every Bello Box window.
///
/// Surfaces are neutral, so color always means something: orange for actions and
/// selection, one hue per tool family (`ToolFamily`), and the semantic colors.
/// `brand` is the icon's own orange and is decorative only (washes, marker
/// fills). `accent` is the readable ink version of that orange, darkened in
/// light mode and lifted to peach in dark mode so small text still clears
/// 4.5:1 on the solid accessibility surfaces. Glass also responds to the
/// desktop behind it. `accentFill`/`accentDeep` sit behind white labels.
enum BoxTheme {
    static let accent = adaptive(light: (0.66, 0.245, 0.01), dark: (1, 0.66, 0.40))
    // Opaque ink keeps descriptions legible over a changing glass backdrop;
    // system secondaryLabelColor blends the text itself with that backdrop.
    static let primaryText = adaptive(light: (0.10, 0.10, 0.10), dark: (0.96, 0.96, 0.96))
    static let secondaryText = adaptive(light: (0.33, 0.33, 0.33), dark: (0.72, 0.72, 0.72))
    static let accentFill = Color(red: 0.78, green: 0.31, blue: 0.03)
    static let accentDeep = Color(red: 0.70, green: 0.27, blue: 0.03)
    static let accentSoft = accent.opacity(0.09)
    /// The icon's orange. Never use it for text; it fails small-text contrast.
    static let brand = adaptive(light: (0.89, 0.46, 0.15), dark: (0.95, 0.53, 0.22))
    static let brandSoft = brand.opacity(0.14)
    static let background = adaptive(light: (0.962, 0.962, 0.962), dark: (0.098, 0.098, 0.098))
    static let surface = adaptive(light: (1, 1, 1), dark: (0.155, 0.155, 0.155))
    static let well = adaptive(light: (0.945, 0.945, 0.945), dark: (0.125, 0.125, 0.125))
    static let border = adaptive(light: (0.85, 0.85, 0.85), dark: (0.28, 0.28, 0.28))
    static let separator = adaptive(light: (0, 0, 0), dark: (1, 1, 1)).opacity(0.10)
    /// Neutral backing for hover, key caps and quiet selections.
    static let fill = adaptive(light: (0, 0, 0), dark: (1, 1, 1)).opacity(0.06)
    static let sidebarWidth: CGFloat = 200
    static let success = adaptive(light: (0.08, 0.42, 0.22), dark: (0.42, 0.83, 0.55))
    // Warning stays golden so it never reads as the orange accent.
    static let warning = adaptive(light: (0.50, 0.36, 0), dark: (1, 0.80, 0.42))
    static let danger = adaptive(light: (0.70, 0.14, 0.20), dark: (1, 0.53, 0.56))
    static let teal = adaptive(light: (0.02, 0.41, 0.42), dark: (0.35, 0.80, 0.79))
    static let cyan = adaptive(light: (0.04, 0.37, 0.62), dark: (0.45, 0.74, 1))
    static let purple = adaptive(light: (0.42, 0.26, 0.74), dark: (0.75, 0.65, 1))
    static let pink = adaptive(light: (0.69, 0.17, 0.44), dark: (1, 0.57, 0.76))
    private static func adaptive(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
    /// A tool's color says what kind of tool it is, wherever its symbol shows.
    static func tint(for symbol: String) -> Color { ToolFamily.bySymbol[symbol]?.color ?? accent }
}

/// What a tool works on. Shared by badges in Home, the palette and tool windows.
enum ToolFamily {
    case capture, text, data, numbers, design, network, app

    var color: Color {
        switch self {
        case .capture: return BoxTheme.accent
        case .text: return BoxTheme.purple
        case .data: return BoxTheme.cyan
        case .numbers: return BoxTheme.teal
        case .design: return BoxTheme.pink
        case .network: return BoxTheme.success
        case .app: return BoxTheme.secondaryText
        }
    }

    static let bySymbol: [String: ToolFamily] = Dictionary(
        LauncherCommand.allCases.map { ($0.symbol, $0.family) }, uniquingKeysWith: { first, _ in first })
}

extension LauncherCommand {
    var family: ToolFamily {
        if let group = additionalTool?.group {
            switch group {
            case .math: return .numbers
            case .design: return .design
            case .data: return .data
            case .text: return .text
            case .security: return .network
            }
        }
        switch self {
        case .screenshot, .screenText, .scrollCapture, .recording, .videoToGIF: return .capture
        case .json, .convert: return .data
        case .time, .cron, .generate, .worldClock: return .numbers
        case .url, .http, .jwt: return .network
        case .settings, .home: return .app
        default: return .text
        }
    }
}

struct ToolBadge: View {
    let symbol: String
    var size: CGFloat = 34
    /// Only for badges that don't stand for a tool, such as Settings sections.
    var tint: Color?
    var body: some View {
        let color = tint ?? BoxTheme.tint(for: symbol)
        Image(systemName: symbol)
            .font(.system(size: size * 0.43, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct ShortcutBadge: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(BoxTheme.secondaryText).padding(.horizontal, 7).padding(.vertical, 4)
            .background(BoxTheme.fill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white).padding(.horizontal, 13).frame(minHeight: 28)
            .background(configuration.isPressed ? BoxTheme.accentDeep : BoxTheme.accentFill,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .modifier(ControlHoverFeedback(radius: 8))
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium))
            .foregroundStyle(configuration.role == .destructive ? BoxTheme.danger : .primary).padding(.horizontal, 11).frame(minHeight: 28)
            .toolSurface(.control, cornerRadius: 8)
            .background(configuration.isPressed ? BoxTheme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(BoxTheme.separator))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .modifier(ControlHoverFeedback(radius: 8))
    }
}

struct ToolCardButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .toolSurface(.card, cornerRadius: 12)
            .background(configuration.isPressed ? BoxTheme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(BoxTheme.separator))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .modifier(ControlHoverFeedback(radius: 12))
    }
}

struct PopupHeader: View {
    let icon: String
    let title: String
    var subtitle: String? = nil
    var onMinimize: (() -> Void)? = nil
    var onClose: () -> Void
    var body: some View {
        HStack(spacing: 9) {
            ToolBadge(symbol: icon, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if let onMinimize { PopupChromeButton(symbol: "minus", label: "Minimize popup", action: onMinimize) }
            PopupChromeButton(symbol: "xmark", label: "Close (Esc)", action: onClose)
        }
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(BoxTheme.separator).frame(height: 1) }
    }
}

/// Matching hit targets and hover feedback in full and minimized tool headers.
struct PopupChromeButton: View {
    let symbol: String
    let label: String
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(hovered ? BoxTheme.accent : BoxTheme.secondaryText).frame(width: 28, height: 28)
                .toolSurface(.control, cornerRadius: 7)
                .background(hovered ? BoxTheme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
            .onHover { hovered = $0 }
    }
}

struct MinimizedPopupBar: View {
    let icon: String
    let title: String
    var subtitle: String? = nil
    var onRestore: () -> Void
    var onClose: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            ToolBadge(symbol: icon, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                if let subtitle, !subtitle.isEmpty { Text(subtitle).font(.caption2).foregroundStyle(BoxTheme.secondaryText).lineLimit(1) }
            }
            Spacer(minLength: 8)
            PopupChromeButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Restore", action: onRestore)
            PopupChromeButton(symbol: "xmark", label: "Close", action: onClose)
        }.padding(10).popupCard().onExitCommand(perform: onClose)
    }
}

extension View {
    func popupCard() -> some View {
        buttonStyle(SecondaryButtonStyle()).workspaceBackground(role: .popup)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(BoxTheme.separator))
            .tint(BoxTheme.accent).accentColor(BoxTheme.accentFill)
    }
    /// A panel laid over other content of the same window. The window's glass is
    /// behind that content, so the panel needs a backing of its own to be readable.
    func overlayCard() -> some View {
        background(BoxTheme.background).popupCard()
            .shadow(color: .black.opacity(0.16), radius: 18, y: 8)
    }
    func surfaceCard() -> some View {
        toolSurface(.card, cornerRadius: 12)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(BoxTheme.separator))
    }
    /// Menus read as controls, not links: quiet ink, so orange keeps its meaning.
    func toolMenuStyle() -> some View {
        menuStyle(.borderlessButton).tint(BoxTheme.primaryText).accentColor(BoxTheme.primaryText)
    }
    /// A menu that stands beside fields and `ToolMenuPicker`s.
    func toolMenuButton() -> some View {
        toolMenuStyle().fixedSize().padding(.horizontal, 8).frame(height: 32).toolSurface(.input, cornerRadius: 7)
    }
    func toolPanel() -> some View { padding(10).surfaceCard() }
    func appearPop() -> some View { modifier(AppearAnimation()) }
}

struct AppearAnimation: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    func body(content: Content) -> some View {
        content.opacity(shown ? 1 : 0)
            .onAppear {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { shown = true }
            }
    }
}

/// Small, literal swatches make the appearance choice visible before applying it.
struct AppearanceChoice: View {
    let preference: AppearancePreference
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 0) {
                    if preference != .dark { preview(dark: false) }
                    if preference != .light { preview(dark: true) }
                }
                .frame(height: 62).clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
                HStack {
                    Label(preference.label, systemImage: preference.symbol)
                        .font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 2)
                    if isSelected { Image(systemName: "checkmark.circle.fill").foregroundStyle(BoxTheme.accent) }
                }
                Text(preference == .system ? "Follow macOS" : "Always \(preference.label.lowercased())")
                    .font(.system(size: 10)).foregroundStyle(BoxTheme.secondaryText)
            }
            .padding(10).frame(maxWidth: .infinity)
            .toolSurface(.control, cornerRadius: 10)
            .background(isSelected ? BoxTheme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? BoxTheme.accent : BoxTheme.border))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
            .accessibilityLabel("\(preference.label) theme")
            .accessibilityValue(isSelected ? "Selected" : "Not selected")
            .accessibilityIdentifier("appearance_\(preference.rawValue)")
    }

    private func preview(dark: Bool) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3).fill(BoxTheme.brand.opacity(dark ? 0.7 : 0.35)).frame(width: 14)
            VStack(alignment: .leading, spacing: 5) {
                Capsule().fill(dark ? Color.white.opacity(0.65) : Color.black.opacity(0.45)).frame(width: 25, height: 3)
                RoundedRectangle(cornerRadius: 3).fill(dark ? Color.white.opacity(0.10) : Color.white)
                RoundedRectangle(cornerRadius: 3).fill(dark ? Color.white.opacity(0.10) : Color.white)
            }
        }
        .padding(8).frame(maxWidth: .infinity)
        .background(dark ? Color(white: 0.11) : Color(white: 0.955))
    }
}

/// A setting that is on or off: its label on the left, a native switch on the
/// right. Clicking the label works too, as it did with a checkbox.
struct ToolSwitchRowStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                .onTapGesture { configuration.isOn.toggle() }
                .accessibilityHidden(true)
            Toggle(configuration).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(BoxTheme.accentFill)
        }
    }
}

/// Settings read as rows: the name on the left, its control on the right.
private struct SettingsRowsKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var settingsRows: Bool {
        get { self[SettingsRowsKey.self] }
        set { self[SettingsRowsKey.self] = newValue }
    }
}
struct SettingsRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 12)
            configuration.content
        }
    }
}
extension View {
    func settingsRows() -> some View {
        environment(\.settingsRows, true).labeledContentStyle(SettingsRowStyle()).toggleStyle(ToolSwitchRowStyle())
    }
}

/// Native link buttons ignore SwiftUI tint on some macOS versions.
/// Use the same accessible brand ink as the surrounding controls.
struct ToolLinkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(BoxTheme.accent)
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.65 : 1)
            .contentShape(Rectangle())
    }
}

/// A shared literal-looking field surface for settings and full tool controls.
/// The native editor still handles focus, selection, keyboard input and undo.
struct ToolTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration.textFieldStyle(.plain).font(.system(size: 13))
            .padding(.horizontal, 10).padding(.vertical, 7)
            .toolSurface(.input, cornerRadius: 6)
    }
}

/// A native, keyboard-operable selection menu with the same glass backing as
/// other controls. One Text label includes the current value for AppKit.
struct ToolMenuPicker<Value: Hashable, Options: View>: View {
    let title: String
    let value: String
    let showsLabel: Bool
    let compact: Bool
    @Binding var selection: Value
    let options: Options
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.settingsRows) private var settingsRows

    init(_ title: String, value: String, showsLabel: Bool = true, compact: Bool = false,
         selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        self.title = title
        self.value = value
        self.showsLabel = showsLabel
        self.compact = compact
        _selection = selection
        self.options = options()
    }

    var body: some View {
        if settingsRows, showsLabel {
            HStack(spacing: 12) {
                Text(title).accessibilityHidden(true)
                Spacer(minLength: 12)
                menu(value).fixedSize()
            }
        } else {
            menu(showsLabel ? "\(title): \(value)" : value)
        }
    }

    private func menu(_ text: String) -> some View {
        Menu {
            Picker(title, selection: $selection) { options }.labelsHidden().pickerStyle(.inline)
        } label: {
            Text(text).lineLimit(1)
        }
        .toolMenuStyle().font(.system(size: compact ? 11 : 12))
        .controlSize(compact ? .small : .regular)
        .foregroundStyle(BoxTheme.primaryText)
        .padding(.horizontal, 8).frame(minHeight: compact ? 22 : 26)
        .toolSurface(.control, cornerRadius: 7)
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(BoxTheme.separator))
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(title).accessibilityValue(value)
    }
}

/// The same segmented control in compact previews and full-size tools.
struct ToolChoiceBar<Value: Hashable>: View {
    @Binding var selection: Value
    let choices: [(Value, String)]
    var label: String
    var compact = false
    var identifierPrefix = "toolChoice"
    var numberedShortcuts = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(choices.enumerated()), id: \.element.0) { index, choice in
                let (value, title) = choice
                let selected = selection == value
                Button { selection = value } label: {
                    Text(title).font(.system(size: compact ? 10 : 12, weight: selected ? .semibold : .medium)).lineLimit(1).minimumScaleFactor(0.85)
                        .foregroundStyle(selected ? BoxTheme.accent : BoxTheme.secondaryText)
                        .padding(.horizontal, compact ? 8 : 10).frame(height: compact ? 20 : 26)
                        .frame(maxWidth: compact ? nil : .infinity)
                        .background { if selected { ToolSurface(role: .control).clipShape(RoundedRectangle(cornerRadius: 5)) } }
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(selected ? BoxTheme.separator : .clear))
                        .shadow(color: .black.opacity(selected ? 0.05 : 0), radius: 2, y: 1)
                        .contentShape(RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain)
                    .modifier(ToolNumberShortcut(index: index, enabled: numberedShortcuts))
                    .accessibilityLabel("\(label): \(title)")
                    .accessibilityValue(selected ? "Selected" : "Not selected")
                    .accessibilityIdentifier("\(identifierPrefix)_\(label)_\(title)")
            }
        }.padding(2)
            .toolSurface(.control, cornerRadius: 7)
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(BoxTheme.separator))
            .opacity(isEnabled ? 1 : 0.45)
            .accessibilityElement(children: .contain)
    }
}

/// Square actions use consistent hit targets instead of text-button padding.
struct ToolIconButtonStyle: ButtonStyle {
    var selected = false
    var size: CGFloat = 28
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: size * 0.43, weight: .medium))
            .foregroundStyle(selected ? BoxTheme.accent : Color.primary)
            .frame(width: size, height: size)
            .background(selected || configuration.isPressed ? BoxTheme.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? BoxTheme.accent.opacity(0.5) : Color.clear))
            .opacity(isEnabled ? 1 : 0.35)
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .modifier(ControlHoverFeedback(radius: 6))
    }
}

/// ⌘1…⌘9 for a row of choices, named in the tooltip.
struct ToolNumberShortcut: ViewModifier {
    let index: Int
    var enabled = true
    @ViewBuilder func body(content: Content) -> some View {
        if enabled, index < 9 {
            content.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command).help("⌘\(index + 1)")
        } else { content }
    }
}

private struct ControlHoverFeedback: ViewModifier {
    let radius: CGFloat
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.overlay(RoundedRectangle(cornerRadius: radius)
            .fill(BoxTheme.fill.opacity(hovered && isEnabled ? 0.8 : 0))
            .allowsHitTesting(false))
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: hovered)
    }
}

/// Shared section hierarchy without a second card around every label.
struct ToolSectionHeading: View {
    let title: String
    var detail: String? = nil
    var isWarning = false
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 8)
            if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(isWarning ? BoxTheme.danger : BoxTheme.secondaryText).lineLimit(1) }
        }
    }
}

/// A common sidebar target in Home and Settings, with a clear current page.
struct SidebarItemStyle: ButtonStyle {
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? BoxTheme.accent : Color.primary)
            .padding(.horizontal, 10).frame(height: 34)
            .background(selected ? BoxTheme.accent.opacity(0.12) : configuration.isPressed ? BoxTheme.fill : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .modifier(ControlHoverFeedback(radius: 8))
    }
}
