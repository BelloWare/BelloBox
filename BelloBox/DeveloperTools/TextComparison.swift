import Foundation

enum ComparisonMode: String, CaseIterable { case lines = "Lines", words = "Words", json = "JSON fields" }
struct ComparisonRow: Identifiable, Equatable {
    enum Kind { case same, added, removed }
    let id: Int
    let kind: Kind
    let text: String
    fileprivate var marked: String { (kind == .added ? "+ " : kind == .removed ? "− " : "  ") + text }
    /// The parts of a changed line that differ from the line it replaced or became.
    var highlights: [NSRange] = []
    /// Where the line stands in the first and in the second text, from 1.
    var oldLine: Int?, newLine: Int?
}
struct ComparisonResult {
    let rows: [ComparisonRow]
    /// Something the rows alone do not show.
    var notice: String?
    var added: Int { rows.filter { $0.kind == .added }.count }
    var removed: Int { rows.filter { $0.kind == .removed }.count }
    var text: String { rows.map(\.marked).joined(separator: "\n") }

    enum Part: Identifiable, Equatable {
        case row(ComparisonRow), equal(Range<Int>)
        var id: Int { switch self { case .row(let row): return row.id; case .equal(let range): return -1 - range.lowerBound } }
    }
    /// The changes with three equal rows around each; longer equal stretches in between
    /// become one part, unless `opened` holds their first row.
    func changes(context: Int = 3, opened: Set<Int> = []) -> [Part] {
        var parts: [Part] = [], index = 0
        while index < rows.count {
            guard rows[index].kind == .same else { parts.append(.row(rows[index])); index += 1; continue }
            var end = index
            while end < rows.count, rows[end].kind == .same { end += 1 }
            let head = index == 0 ? 0 : context, tail = end == rows.count ? 0 : context
            let gap = min(index + head, end)..<max(min(index + head, end), end - tail)
            if gap.count > 1, !opened.contains(gap.lowerBound) {
                parts += rows[index..<gap.lowerBound].map(Part.row) + [.equal(gap)] + rows[gap.upperBound..<end].map(Part.row)
            } else { parts += rows[index..<end].map(Part.row) }
            index = end
        }
        return parts
    }
    var changedText: String {
        changes().map { part in
            switch part { case .row(let row): return row.marked; case .equal(let range): return "⋯ \(counted(range.count, "equal line", "equal lines"))" }
        }.joined(separator: "\n")
    }
}
enum TextComparison {
    static func compare(_ left: String, _ right: String, mode: ComparisonMode, ignoreWhitespace: Bool) throws -> ComparisonResult {
        try UtilityLimits.check(left); try UtilityLimits.check(right)
        func tokens(_ text: String) throws -> [String] {
            if mode == .json {
                func flatten(_ value: DeveloperJSON, path: String) -> [String] {
                    switch value {
                    case .object(let values) where !values.isEmpty:
                        return values.keys.sorted().flatMap { flatten(values[$0]!, path: path + "[" + DeveloperJSON.quoted($0) + "]") }
                    case .array(let values) where !values.isEmpty:
                        return values.enumerated().flatMap { flatten($0.element, path: path + "[\($0.offset)]") }
                    default: return [path + " = " + value.formatted(pretty: false)]
                    }
                }
                return flatten(try DeveloperJSON.parse(text), path: "$")
            }
            if text.isEmpty { return [] }
            let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            if mode == .words { return normalized.split(whereSeparator: \.isWhitespace).map(String.init) }
            return normalized.components(separatedBy: "\n").map {
                ignoreWhitespace ? $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") : $0
            }
        }
        let a = try tokens(left), b = try tokens(right)
        guard a.count + b.count <= 60_000 else { throw UtilityError("Compare up to 60,000 lines, words, or JSON fields, counting both texts. Narrow the selection first.") }
        // Our copy of Swift 6.3.3's diff, not the OS runtime's `difference(from:)`,
        // whose choice among equally short alignments varies with macOS.
        let (removals, insertions, isShortest) = try differences(a, b)
        var rows: [ComparisonRow] = [], i = 0, j = 0, hasTwins = false
        func append(_ text: String, _ kind: ComparisonRow.Kind) { 
            rows.append(.init(id: rows.count, kind: kind, text: text, oldLine: mode == .lines && kind != .added ? i + 1 : nil, newLine: mode == .lines && kind != .removed ? j + 1 : nil))
        }
        while i < a.count || j < b.count {
            if i < a.count && removals[i] { append(a[i], .removed); i += 1 }
            else if j < b.count && insertions[j] { append(b[j], .added); j += 1 }
            else if i < a.count && j < b.count { hasTwins = hasTwins || !a[i].utf8.elementsEqual(b[j].utf8); append(a[i], .same); i += 1; j += 1 }
            else { break }
        }
        if mode == .lines { try highlightChanges(in: &rows) }
        var notices: [String] = []
        if !isShortest { notices.append("The two differ too much to find every equal line, so some are shown as changed.") }
        if hasTwins { notices.append("Some text shown as equal is written with different Unicode characters, such as é in one or in two parts.") }
        if mode == .lines, left.utf8.contains(13) != right.utf8.contains(13) { notices.append("The line endings differ: only the \(left.utf8.contains(13) ? "first" : "second") text has Windows line breaks (CRLF).") }
        return ComparisonResult(rows: rows, notice: notices.isEmpty ? nil : notices.joined(separator: " "))
    }

    /// Text compared byte by byte, for a patch: String takes the two ways to write é for the same.
    private struct Exact: Hashable {
        let text: String
        static func == (a: Self, b: Self) -> Bool { a.text.utf8.elementsEqual(b.text.utf8) }
        func hash(into hasher: inout Hasher) { var text = text; text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) } }
    }

    /// Each distinct text becomes a number first: comparing lines is then as cheap as comparing two integers.
    private static func differences<Text: Hashable>(_ a: [Text], _ b: [Text]) throws -> (removed: [Bool], inserted: [Bool], isShortest: Bool) {
        var numbers: [Text: Int] = [:]
        func numbered(_ texts: [Text]) -> [Int] { texts.map { text in if let number = numbers[text] { return number }; numbers[text] = numbers.count; return numbers.count - 1 } }
        // Enough for any two texts of 8,000 lines together, and about a second of work.
        let limit = 150_000_000
        let left = numbered(a), right = numbered(b)
        guard left.count + right.count > 8_000 else { return try MyersDifference.changes(from: left, to: right, limit: limit, by: ==) }
        // In long texts, lines the other side does not have are changes without searching for them.
        let inLeft = Set(left), inRight = Set(right)
        let keptLeft = left.indices.filter { inRight.contains(left[$0]) }, keptRight = right.indices.filter { inLeft.contains(right[$0]) }
        let (removed, inserted, isShortest) = try MyersDifference.changes(from: keptLeft.map { left[$0] }, to: keptRight.map { right[$0] }, limit: limit, by: ==)
        try Task.checkCancellation()
        var removals = [Bool](repeating: true, count: left.count), insertions = [Bool](repeating: true, count: right.count)
        for (index, isRemoved) in zip(keptLeft, removed) { removals[index] = isRemoved }
        for (index, isInserted) in zip(keptRight, inserted) { insertions[index] = isInserted }
        return (removals, insertions, isShortest)
    }

    /// The change from the first text to the second as a unified diff, which `patch` and `git apply` accept.
    static func patch(_ left: String, _ right: String) throws -> String {
        try UtilityLimits.check(left); try UtilityLimits.check(right)
        // A last line without a line break is not the same line as one with it.
        let open = "\u{0}"
        func lines(_ text: String) -> [String] {
            if text.isEmpty { return [] }
            // By bytes: a Windows line keeps its CR, or the patch would not apply to the file.
            var lines = text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            if lines.last == "" { lines.removeLast() } else { lines[lines.count - 1] += open }
            return lines
        }
        let a = lines(left), b = lines(right)
        guard a.count + b.count <= 60_000 else { throw UtilityError("Make a patch from up to 60,000 lines, counting both texts.") }
        let (removals, insertions, _) = try differences(a.map(Exact.init), b.map(Exact.init))
        var edits: [(sign: Character, text: String, old: Int, new: Int)] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removals[i] { edits.append(("-", a[i], i, j)); i += 1 }
            else if j < b.count, insertions[j] { edits.append(("+", b[j], i, j)); j += 1 }
            else { edits.append((" ", a[i], i, j)); i += 1; j += 1 }
        }
        var output = "--- a\n+++ b\n", index = 0
        while let first = edits[index...].firstIndex(where: { $0.sign != " " }) {
            let start = max(index, first - 3)
            var end = first, last = first
            while end < edits.count, end - last <= 6 { if edits[end].sign != " " { last = end }; end += 1 }
            end = min(edits.count, last + 4)
            let hunk = edits[start..<end], old = hunk.filter { $0.sign != "+" }.count, new = hunk.filter { $0.sign != "-" }.count
            output += "@@ -\(edits[start].old + (old == 0 ? 0 : 1)),\(old) +\(edits[start].new + (new == 0 ? 0 : 1)),\(new) @@\n"
            for edit in hunk { output += String(edit.sign) + edit.text.replacingOccurrences(of: open, with: "\n\\ No newline at end of file") + "\n" }
            index = end
        }
        return index == 0 ? "" : output
    }

    /// Lines removed and added in one place are paired in order; what changed inside
    /// a pair is marked when the two still have a good part in common.
    private static func highlightChanges(in rows: inout [ComparisonRow]) throws {
        var index = 0, budget = 400_000
        while index < rows.count {
            guard rows[index].kind == .removed else { index += 1; continue }
            let removed = index
            while index < rows.count, rows[index].kind == .removed { index += 1 }
            let added = index
            while index < rows.count, rows[index].kind == .added { index += 1 }
            for offset in 0..<min(added - removed, index - added) {
                try Task.checkCancellation()
                let old = pieces(rows[removed + offset].text), new = pieces(rows[added + offset].text)
                budget -= (old.count + new.count) * 8
                guard budget > 0 else { return }
                guard old.count + new.count <= 1_000 else { continue }
                let (removals, insertions) = MyersDifference.changes(from: old, to: new, by: ==)
                func marked(_ pieces: [Substring], _ changed: [Bool]) -> (ranges: [NSRange], share: Double) {
                    var ranges: [NSRange] = [], position = 0, words = 0, same = 0
                    for (piece, isChanged) in zip(pieces, changed) {
                        let length = piece.utf16.count, isWord = piece.first.map { !$0.isWhitespace } ?? false
                        if isWord { words += length; if !isChanged { same += length } }
                        if isChanged {
                            if let last = ranges.last, NSMaxRange(last) == position { ranges[ranges.count - 1].length += length } else { ranges.append(NSRange(location: position, length: length)) }
                        }
                        position += length
                    }
                    return (ranges, words == 0 ? 0 : Double(same) / Double(words))
                }
                let left = marked(old, Array(removals)), right = marked(new, Array(insertions))
                guard max(left.share, right.share) >= 0.35 else { continue }
                rows[removed + offset].highlights = left.ranges
                rows[added + offset].highlights = right.ranges
            }
        }
    }
    /// Words, runs of spaces and single signs.
    private static func pieces(_ line: String) -> [Substring] {
        var pieces: [Substring] = [], start = line.startIndex
        func kind(_ character: Character) -> Int { character.isLetter || character.isNumber || character == "_" ? 0 : character.isWhitespace ? 1 : 2 }
        var index = line.startIndex
        while index < line.endIndex {
            let next = line.index(after: index)
            if next == line.endIndex || kind(line[index]) == 2 || kind(line[next]) != kind(line[index]) { pieces.append(line[start..<next]); start = next }
            index = next
        }
        return pieces
    }
}
