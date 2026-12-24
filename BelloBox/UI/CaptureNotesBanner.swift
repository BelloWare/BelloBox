import SwiftUI

/// The capture notes card. `CaptureNotesBanner.inlineCount` notes are always
/// visible; "Show all" reveals the rest in a scrolling list capped in height.
struct CaptureNotesBanner: View {
    static let inlineCount = 2
    static let expandedMaxHeight: CGFloat = 132

    var title: String
    var notes: [String]
    @Binding var showsAll: Bool
    var onDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill").foregroundStyle(BoxTheme.warning).padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title).font(.caption.weight(.semibold))
                    if notes.count > Self.inlineCount {
                        Text("\(notes.count) notes").font(.caption2).foregroundStyle(BoxTheme.secondaryText)
                    }
                }
                if showsAll {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                                Text(note).font(.caption).foregroundStyle(BoxTheme.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(maxHeight: Self.expandedMaxHeight)
                    .accessibilityIdentifier("captureNotesAll")
                } else {
                    ForEach(Array(notes.prefix(Self.inlineCount).enumerated()), id: \.offset) { _, note in
                        Text(note).font(.caption).foregroundStyle(BoxTheme.secondaryText).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if notes.count > Self.inlineCount {
                    Button(showsAll ? "Show fewer" : "Show all \(notes.count) notes") {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { showsAll.toggle() }
                    }
                    .buttonStyle(ToolLinkButtonStyle()).font(.caption)
                    .accessibilityIdentifier("captureNotesToggle")
                }
            }
            Spacer(minLength: 8)
            Button("Dismiss", action: onDismiss)
                .buttonStyle(ToolLinkButtonStyle()).font(.caption)
                .accessibilityLabel("Dismiss capture notes")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(BoxTheme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Capture notes")
        .accessibilityValue(notes.joined(separator: ". "))
    }
}
