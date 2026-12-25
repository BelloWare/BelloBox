import SwiftUI

/// The rows of a comparison. Equal to itself while the result is the same, so
/// typing in the editors never walks a long difference again.
struct ComparisonRowsView: View, Equatable {
    let resultID: UUID
    let comparison: ComparisonResult
    let onlyChanges: Bool
    /// Equal stretches someone asked to see, by their first row.
    @State private var opened: Set<Int> = []

    nonisolated static func == (a: Self, b: Self) -> Bool { a.resultID == b.resultID && a.onlyChanges == b.onlyChanges }

    var body: some View {
        let parts = onlyChanges ? comparison.changes(opened: opened) : comparison.rows.map(ComparisonResult.Part.row)
        let digits = CGFloat(String(comparison.rows.count).count)
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(parts) { part in
                switch part {
                case .row(let row): line(row, digits: digits)
                case .equal(let range):
                    Button { opened.insert(range.lowerBound) } label: {
                        Label("\(counted(range.count, "equal line", "equal lines"))", systemImage: "chevron.up.chevron.down")
                            .font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                            .padding(.horizontal, 10).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).background(Color.primary.opacity(0.045)).help("Show these lines")
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.025)))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .onChange(of: resultID) { _ in opened = [] }
    }

    private func line(_ row: ComparisonRow, digits: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if row.oldLine != nil || row.newLine != nil {
                Group {
                    Text(row.oldLine.map(String.init) ?? "")
                    Text(row.newLine.map(String.init) ?? "")
                }.frame(width: digits * 7 + 2, alignment: .trailing).foregroundStyle(BoxTheme.secondaryText).accessibilityHidden(true)
            }
            Text(row.kind == .added ? "+" : row.kind == .removed ? "−" : " ").frame(width: 12)
                .accessibilityLabel(row.kind == .added ? "Added" : row.kind == .removed ? "Removed" : "")
            Text(Self.highlighted(row)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
        .font(.system(size: 12, design: .monospaced)).padding(.horizontal, 10).padding(.vertical, 3)
        .background(Self.color(row.kind).opacity(0.1))
    }

    static func color(_ kind: ComparisonRow.Kind) -> Color { kind == .added ? BoxTheme.success : kind == .removed ? BoxTheme.danger : .clear }
    private static func highlighted(_ row: ComparisonRow) -> AttributedString {
        var line = AttributedString(row.text.isEmpty ? " " : row.text)
        for range in row.highlights {
            guard let bounds = Range(range, in: row.text), let part = Range(bounds, in: line) else { continue }
            line[part].backgroundColor = color(row.kind).opacity(0.28)
        }
        return line
    }
}
