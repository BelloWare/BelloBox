import SwiftUI

struct AnnotationToolbarView: View {
    @ObservedObject var viewModel: ScreenshotPopupViewModel
    var showExportActions = false
    var compact = false
    /// Too little room for every colour and the full Scrolling Capture button.
    var narrow = false
    var onClose: (() -> Void)?
    /// Shown only in the capture overlay for area and window captures.
    var onScrollCapture: (() -> Void)?

    static let scrollCaptureTitle = "Scrolling Capture"
    /// Width the capture overlay reserves for the toolbar with every action shown
    /// (mask controls are the widest style row); `AnnotationToolbarLayoutTests` keeps it honest.
    static let overlayToolbarWidth: CGFloat = 1120
    static let scrollCaptureTooltip = "Capture a scrolling page: the selection goes live, you scroll it (or let Bello Box auto-scroll) and every screen is stitched into one tall screenshot"

    var body: some View {
        if compact && !showExportActions && onScrollCapture == nil {
            VStack(spacing: 6) {
                HStack(spacing: 4) { toolButtons; Spacer(minLength: 8); historyButtons }
                HStack(spacing: 8) {
                    styleControls.frame(width: styleControlsWidth, alignment: .leading)
                    imageOptions
                    Spacer(minLength: 0)
                }.frame(height: 28)
            }.tint(BoxTheme.accent)
        } else {
            fullToolbar
        }
    }

    private var fullToolbar: some View {
        HStack(spacing: 4) {
            toolButtons

            Divider().frame(height: 24)

            styleControls
                .frame(width: styleControlsWidth, alignment: .leading)

            imageOptions

            Spacer(minLength: 8)

            historyButtons

            if let onScrollCapture {
                Divider().frame(height: 24)

                Button(action: onScrollCapture) {
                    if narrow {
                        Image(systemName: "arrow.down.doc").foregroundStyle(BoxTheme.accent)
                    } else {
                        Label(Self.scrollCaptureTitle, systemImage: "arrow.down.doc")
                            .foregroundStyle(BoxTheme.accent)
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityLabel(Self.scrollCaptureTitle)
                .accessibilityHint("Turns the selection live and stitches the screens you scroll through")
                .overlayTooltip(Self.scrollCaptureTooltip)
            }

            if showExportActions {
                Divider().frame(height: 24)

                Button { viewModel.copyRenderedImage() } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(ToolIconButtonStyle())
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .accessibilityLabel("Copy Image")
                    .overlayTooltip("Copy image to the clipboard (⇧⌘C)")
                Button { viewModel.saveRenderedImage() } label: { Image(systemName: "square.and.arrow.down") }
                    .buttonStyle(ToolIconButtonStyle())
                    .keyboardShortcut("s", modifiers: .command)
                    .accessibilityLabel("Save PNG")
                    .overlayTooltip("Save as PNG… (⌘S)")
                if viewModel.onPin != nil { pinButton }
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(ToolIconButtonStyle())
                    .accessibilityLabel("Cancel Screenshot")
                    .overlayTooltip("Cancel (esc)")
                }
            }

            if showExportActions {
                Button { viewModel.finish() } label: { Image(systemName: "checkmark") }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(viewModel.isEditingText ? nil : .defaultAction)
                    .accessibilityLabel("Copy and Finish")
                    .overlayTooltip("Copy the image and finish (return)")
            }
        }.tint(BoxTheme.accent)
    }

    private var pinButton: some View {
        Button { viewModel.pin() } label: { Image(systemName: "pin") }
            .buttonStyle(ToolIconButtonStyle())
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .accessibilityLabel("Pin to Screen")
            .overlayTooltip("Pin: keep the picture in front of other windows (⇧⌘P)")
    }

    private var toolButtons: some View {
        ForEach(AnnotationTool.allCases) { tool in
            Button {
                viewModel.activeTool = tool
            } label: {
                Image(systemName: tool.symbol)
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(ToolIconButtonStyle(selected: viewModel.activeTool == tool))
            .accessibilityLabel(tool.label)
            .accessibilityValue(viewModel.activeTool == tool ? "Selected" : "Not selected")
            .keyboardShortcut(KeyEquivalent(tool.digit), modifiers: [.command, .option])
            .overlayTooltip("\(Self.tooltip(for: tool)) (\(tool.letter.uppercased()) or ⌥⌘\(tool.digit))")
        }
    }

    private var imageOptions: some View {
        Menu {
            Text("\(Int(viewModel.visibleImageSize.width)) × \(Int(viewModel.visibleImageSize.height)) pixels")
            Button("Reset Crop", action: viewModel.resetCrop)
                .disabled(!viewModel.canResetCrop)
            if viewModel.canCopyAtHalfSize {
                Button("Copy at Half Size", action: viewModel.copyAtHalfSize)
            }
            Divider()
            Text("Tools: V P A R H T N C M E")
            Text("Hold ⇧ for squares and straight lines")
        } label: { Image(systemName: "ellipsis.circle") }
        .toolMenuStyle()
        .fixedSize()
        .accessibilityLabel("Image options")
        .overlayTooltip("Image size, crop and more")
    }

    @ViewBuilder private var historyButtons: some View {
        Button { viewModel.undo() } label: { Image(systemName: "arrow.uturn.backward") }
            .buttonStyle(ToolIconButtonStyle())
            .disabled(!viewModel.canUndo)
            // While a label is being typed, ⌘Z and ⇧⌘Z belong to its text.
            .keyboardShortcut(viewModel.isEditingText ? nil : KeyboardShortcut("z", modifiers: .command))
            .accessibilityLabel("Undo")
            .overlayTooltip("Undo (⌘Z)")

        Button { viewModel.redo() } label: { Image(systemName: "arrow.uturn.forward") }
            .buttonStyle(ToolIconButtonStyle())
            .disabled(!viewModel.canRedo)
            .keyboardShortcut(viewModel.isEditingText ? nil : KeyboardShortcut("z", modifiers: [.command, .shift]))
            .accessibilityLabel("Redo")
            .overlayTooltip("Redo (⇧⌘Z)")
    }

    /// The picked drawing's controls, or the active tool's.
    private var styleTool: AnnotationTool { viewModel.styleTool }

    private var styleControlsWidth: CGFloat {
        switch styleTool {
        case .arrow, .rectangle, .text: return narrow ? 226 : 304
        case .pen, .step: return narrow ? 192 : 270
        case .blur: return 214
        default: return 150
        }
    }

    @ViewBuilder
    private var styleControls: some View {
        switch styleTool {
        case .pen:
            HStack(spacing: 5) { colorControls; widthControl }
        case .arrow:
            HStack(spacing: 5) {
                choiceMenu("Arrow ends", ArrowEnds.allCases, current: viewModel.currentStyle.arrowEnds, label: \.label, symbol: \.symbol) { choice in
                    viewModel.restyle("ends") { $0.arrowEnds = choice }
                }
                colorControls
                widthControl
            }
        case .rectangle:
            HStack(spacing: 5) {
                choiceMenu("Shape", AnnotationShape.allCases, current: viewModel.currentStyle.shape, label: \.label, symbol: \.symbol) { choice in
                    viewModel.restyle("shape") { $0.shape = choice }
                }
                colorControls
                widthControl
            }
        case .text:
            HStack(spacing: 5) {
                Button { viewModel.restyle("plate") { $0.labelPlate.toggle() } } label: { Image(systemName: "a.square.fill") }
                    .buttonStyle(ToolIconButtonStyle(selected: viewModel.currentStyle.labelPlate, size: 24))
                    .accessibilityLabel("Label background")
                    .accessibilityValue(viewModel.currentStyle.labelPlate ? "On" : "Off")
                    .overlayTooltip("Put the words on a filled background")
                colorControls
                sizeControl("Text size")
            }
        case .step:
            HStack(spacing: 5) { colorControls; sizeControl("Step size") }
        case .eraser:
            HStack(spacing: 5) {
                Image(systemName: "circle").font(.system(size: 9)).foregroundStyle(BoxTheme.secondaryText)
                    .accessibilityHidden(true)
                Slider(value: Binding(get: { viewModel.eraserWidth }, set: { viewModel.eraserWidth = $0; viewModel.rememberStyle() }),
                       in: ScreenshotPopupViewModel.eraserWidthRange, step: 2)
                    .accessibilityLabel("Eraser size")
                    .accessibilityValue("\(Int(viewModel.eraserWidth)) pixels")
                    .overlayTooltip("Eraser size: drag over an arrow, line, shape, label, or mask to remove just that part")
                Image(systemName: "circle").font(.system(size: 15)).foregroundStyle(BoxTheme.secondaryText)
                    .accessibilityHidden(true)
                Text("\(Int(viewModel.eraserWidth)) px")
                    .font(.caption2.monospacedDigit())
                    .fixedSize()
            }
        case .highlight:
            HStack(spacing: 2) {
                swatches(AnnotationStyle.highlightPresets, current: viewModel.currentStyle.strokeColor, noun: "highlight") { color in
                    viewModel.restyle("color") { $0 = .highlight(color) }
                }
            }
        case .blur:
            maskControls
        case .select where viewModel.document.annotations.isEmpty:
            Text("\(Int(viewModel.visibleImageSize.width)) × \(Int(viewModel.visibleImageSize.height)) px")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(BoxTheme.secondaryText)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel("\(Int(viewModel.visibleImageSize.width)) by \(Int(viewModel.visibleImageSize.height)) pixels")
        case .select, .crop:
            // Short enough for one line; the button's tooltip has the full text.
            Text(Self.hint(for: viewModel.activeTool))
                .font(.system(size: 11))
                .foregroundStyle(BoxTheme.secondaryText)
                .lineLimit(1)
                .fixedSize()
        }
    }

    /// Opaque fills only: the swatches and the picker both refuse translucency, and the
    /// pattern is drawn over the fill, so a mask never lets pixels show through.
    private var maskControls: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                swatches(AnnotationStyle.maskFillPresets, current: viewModel.currentStyle.maskFill, noun: "mask") { setMask(fill: $0) }
            }
            ColorPicker("Custom mask color", selection: colorBinding(viewModel.currentStyle.maskFill) { setMask(fill: $0) }, supportsOpacity: false)
                .labelsHidden().controlSize(.small)
                .frame(width: 30)
                .overlayTooltip("Custom mask fill (always opaque)")
            choiceMenu("Mask pattern", MaskPattern.allCases, current: viewModel.currentStyle.maskPattern, label: \.label, symbol: \.symbol) { pattern in
                viewModel.restyle("pattern") { $0 = .mask(fill: $0.maskFill, pattern: pattern) }
            }
        }
    }

    private func setMask(fill: CodableColor) {
        viewModel.restyle("color") { $0 = .mask(fill: fill, pattern: $0.maskPattern) }
    }

    @ViewBuilder private func swatches(_ presets: [(name: String, color: CodableColor)], current: CodableColor, noun: String,
                                       choose: @escaping (CodableColor) -> Void) -> some View {
        ForEach(presets, id: \.name) { preset in
            let selected = current == preset.color
            Button { choose(preset.color) } label: {
                Circle()
                    .fill(Color(nsColor: preset.color.nsColor))
                    .frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(BoxTheme.border, lineWidth: 1))
                    .overlay(Circle().strokeBorder(BoxTheme.accent, lineWidth: selected ? 2 : 0).padding(-3))
                    .frame(width: 20, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(preset.name) \(noun)")
            .accessibilityValue(selected ? "Selected" : "Not selected")
            .overlayTooltip("\(preset.name) \(noun)")
        }
    }

    private func colorBinding(_ color: CodableColor, set: @escaping (CodableColor) -> Void) -> Binding<Color> {
        Binding(get: { Color(nsColor: color.nsColor) }, set: { picked in
            guard let cgColor = picked.cgColor, let nsColor = NSColor(cgColor: cgColor) else { return }
            // Strokes and masks are always fully opaque.
            var opaque = CodableColor(nsColor)
            opaque.alpha = 1
            set(opaque)
        })
    }

    private var colorControls: some View {
        HStack(spacing: 0) {
            swatches(narrow ? Array(AnnotationStyle.strokePresets.prefix(3)) : AnnotationStyle.strokePresets,
                     current: viewModel.currentStyle.strokeColor, noun: "color") { setColor($0) }
            ColorPicker("Custom color", selection: colorBinding(viewModel.currentStyle.strokeColor) { setColor($0) }, supportsOpacity: false)
                .labelsHidden().controlSize(.small)
                .frame(width: 30)
                .overlayTooltip("Another color")
        }
    }

    private func setColor(_ color: CodableColor) {
        viewModel.restyle("color") { $0.strokeColor = color }
    }

    private var widthControl: some View {
        let points = Int((viewModel.currentStyle.lineWidth / viewModel.pointScale).rounded())
        return HStack(spacing: 3) {
            Slider(value: Binding(get: { viewModel.currentStyle.lineWidth / viewModel.pointScale },
                                  set: { value in viewModel.restyle("width") { $0.lineWidth = (value * viewModel.pointScale).rounded() } }),
                   in: AnnotationMemory.lineWidths, step: 1)
                .accessibilityLabel("Line width")
                .accessibilityValue("\(points) points")
                .overlayTooltip("Line width")
            Text("\(points)")
                .font(.caption2.monospacedDigit())
                .frame(width: 14, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private func sizeControl(_ name: String) -> some View {
        let points = Int((viewModel.currentStyle.fontSize / viewModel.pointScale).rounded())
        return Stepper(value: Binding(get: { viewModel.currentStyle.fontSize / viewModel.pointScale },
                                      set: { value in viewModel.restyle("size") { $0.fontSize = (value * viewModel.pointScale).rounded() } }),
                       in: AnnotationMemory.fontSizes, step: 2) {
            Text("\(points) pt").font(.caption.monospacedDigit())
        }
        .fixedSize()
        .accessibilityLabel(name)
        .accessibilityValue("\(points) points")
        .overlayTooltip(name)
    }

    private func choiceMenu<Choice: Identifiable & Equatable>(
        _ name: String, _ choices: [Choice], current: Choice,
        label: KeyPath<Choice, String>, symbol: KeyPath<Choice, String>, choose: @escaping (Choice) -> Void
    ) -> some View {
        Menu {
            ForEach(choices) { choice in
                Button { choose(choice) } label: {
                    Label(choice[keyPath: label], systemImage: choice == current ? "checkmark" : choice[keyPath: symbol])
                }
            }
        } label: {
            Image(systemName: current[keyPath: symbol])
                .font(.system(size: 12, weight: .medium))
                .frame(width: 22, height: 22)
        }
        .toolMenuStyle()
        .fixedSize()
        .accessibilityLabel(name)
        .accessibilityValue(current[keyPath: label])
        .overlayTooltip("\(name): \(current[keyPath: label])")
    }

    private static func hint(for tool: AnnotationTool) -> String {
        switch tool {
        case .crop: return "Drag to crop"
        default: return "Click a drawing to change it"
        }
    }

    static func tooltip(for tool: AnnotationTool) -> String {
        switch tool {
        case .select: return "Select: click a drawing to move, resize or restyle it, or press ⌫ to delete it"
        case .pen: return "Pen: draw freehand"
        case .arrow: return "Arrow"
        case .rectangle: return "Rectangle or ellipse"
        case .highlight: return "Highlighter"
        case .text: return "Text label; ⇧Return starts a new line"
        case .step: return "Step: click to place 1, 2, 3…"
        case .crop: return "Crop the screenshot"
        case .blur: return "Mask: hide sensitive content behind an opaque fill"
        case .eraser: return "Eraser: brush away part of an annotation; the screenshot stays intact"
        }
    }
}
