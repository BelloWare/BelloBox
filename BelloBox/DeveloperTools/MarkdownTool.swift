import Foundation

/// One line or box of the preview. Lists and quotes are flattened to an indent,
/// so a long document can be laid out lazily.
struct MarkdownBlock {
    enum Kind {
        case heading(Int), paragraph, code(String?), rule
        case table(columns: [PresentationIntent.TableColumn.Alignment], rows: [[AttributedString]])
    }
    var kind: Kind
    var text = AttributedString()
    /// "•", "3.", "☑" or "☐" in front of the first line of a list item.
    var marker: String?
    var depth = 0, quotes = 0
}

/// GitHub-style Markdown through the system's own parser: nested and numbered
/// lists, tasks, tables and strikethrough. Raw HTML stays visible text, links keep
/// only web, mail and relative addresses, and nothing is ever loaded.
enum MarkdownTool {
    static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
    }

    static func render(_ input: String) throws -> WorkbenchResult {
        // CommonMark line endings: CRLF is one break, including in fenced code.
        let normalized = withoutFrontMatter(input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        let document: AttributedString
        do { document = try AttributedString(markdown: normalized, options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)) }
        catch { throw UtilityError("This Markdown could not be read.") }
        try Task.checkCancellation()
        let (blocks, html) = try walk(document)
        return WorkbenchResult(text: html, status: "Raw HTML stays text · images are not loaded", visual: .markdown(blocks))
    }

    /// Whether a text was written as Markdown, so that showing it formatted helps.
    /// A lone dash or asterisk is ordinary writing.
    static func isFormatted(_ text: String) -> Bool {
        var items = 0
        // One walk over each line, never a search that starts again: an answer can be a single huge line.
        for line in text.prefix(40_000).split(whereSeparator: \.isNewline) {
            let body = line.drop { $0 == " " || $0 == "\t" }
            let marks = body.prefix { $0 == "#" }.count
            if line.count - body.count <= 3, body.hasPrefix("```") || body.hasPrefix("~~~")
                || (1...6).contains(marks) && body.dropFirst(marks).first == " " && body.contains(where: { $0 != "#" && $0 != " " }) { return true }
            if body.contains("|"), body.contains("--"), body.allSatisfy({ " \t:|-".contains($0) }) { return true }
            if isListItem(body) { items += 1; if items > 1 { return true } }
            if hasInlineMarks(body) { return true }
        }
        return false
    }
    private static func isListItem(_ body: Substring) -> Bool {
        var rest = body
        let digits = body.prefix(4).prefix { $0.isASCII && $0.isNumber }.count
        if let first = body.first, "-*+".contains(first) { rest = body.dropFirst() }
        else if (1...3).contains(digits), let sign = body.dropFirst(digits).first, ".)".contains(sign) { rest = body.dropFirst(digits + 1) }
        else { return false }
        return rest.first == " " && rest.dropFirst().first.map { !$0.isWhitespace } ?? false
    }
    /// `code` or **bold** closed on the same line.
    private static func hasInlineMarks(_ line: Substring) -> Bool {
        var ticks: Int?, stars: Int?, place = 0, previous: Character = " "
        for character in line {
            if character == "`" {
                if let open = ticks, place > open + 1 { return true }
                ticks = place
            } else if character == "*" {
                if previous == "*" {
                    if let open = stars, place - 2 > open { return true }
                    stars = place
                }
            } else if stars == place - 1, character.isWhitespace { stars = nil }
            previous = character; place += 1
        }
        return false
    }

    /// The YAML header of a blog post or note describes the page; it is not part of it.
    private static func withoutFrontMatter(_ text: String) -> String {
        guard text.hasPrefix("---\n"), let end = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex) else { return text }
        let header = text[text.index(text.startIndex, offsetBy: 4)..<max(end.lowerBound, text.index(text.startIndex, offsetBy: 4))]
        guard header.split(separator: "\n").allSatisfy({ $0.contains(":") || $0.hasPrefix(" ") || $0.hasPrefix("-") || $0.hasPrefix("#") }) else { return text }
        return String(text[end.upperBound...])
    }

    static func isSafe(_ url: URL) -> Bool { url.scheme.map { ["https", "http", "mailto"].contains($0.lowercased()) } ?? true }

    private static func walk(_ document: AttributedString) throws -> ([MarkdownBlock], String) {
        var blocks: [MarkdownBlock] = [], html = ""
        var open: [PresentationIntent.IntentType] = [], closers: [String] = []
        var cells = 0, columns: [PresentationIntent.TableColumn] = [], loose = Set<Int>(), started = Set<Int>(), leaf: Int?

        // An item with several paragraphs keeps them apart; "- one" needs no <p>.
        var paragraphs: [Int: Int] = [:]
        var last = -1
        for run in document.runs {
            guard let parts = run.presentationIntent?.components, parts.count > 1, parts[0].identity != last, case .paragraph = parts[0].kind, case .listItem = parts[1].kind else { continue }
            last = parts[0].identity
            paragraphs[parts[1].identity, default: 0] += 1
            if paragraphs[parts[1].identity]! > 1 { loose.insert(parts[1].identity) }
        }
        func close(to count: Int) {
            while open.count > count {
                let component = open.removeLast()
                if case .tableHeaderRow = component.kind { fillCells(to: columns.count) } else if case .tableRow = component.kind { fillCells(to: columns.count) }
                html += closers.removeLast()
            }
        }
        /// Empty cells have no text of their own in the parsed document.
        func fillCells(to count: Int) {
            guard cells < count else { return }
            let isHeader = { if case .tableHeaderRow? = open.last?.kind { return true }; return false }()
            for index in cells..<count {
                html += cellTag(isHeader, index) + (isHeader ? "</th>" : "</td>")
                if case .table(let columns, var rows)? = blocks.last?.kind { rows[rows.count - 1].append(AttributedString()); blocks[blocks.count - 1].kind = .table(columns: columns, rows: rows) }
            }
            cells = count
        }
        func cellTag(_ isHeader: Bool, _ index: Int) -> String {
            let alignment = columns.indices.contains(index) ? columns[index].alignment : .left
            return (isHeader ? "<th" : "<td") + (alignment == .left ? "" : " style=\"text-align: \(alignment == .center ? "center" : "right")\"") + ">"
        }

        for run in document.runs {
            try Task.checkCancellation()
            let parts = Array((run.presentationIntent?.components ?? []).reversed())
            var shared = 0
            while shared < open.count, shared < parts.count, open[shared].identity == parts[shared].identity { shared += 1 }
            close(to: shared)
            let lists = parts.filter { if case .listItem = $0.kind { return true }; return false }
            let quotes = parts.filter { if case .blockQuote = $0.kind { return true }; return false }.count
            var text = AttributedString(document[run.range])
            text.presentationIntent = nil
            var isNew = false
            for part in parts.dropFirst(shared) {
                if !html.isEmpty, !html.hasSuffix("\n"), !{ if case .tableCell = part.kind { return true }; return false }(), !html.hasSuffix("<li>") { html += "\n" }
                isNew = true
                var tag = "", closer = ""
                switch part.kind {
                case .header(let level): (tag, closer) = ("<h\(level)>", "</h\(level)>")
                case .paragraph:
                    let isTight = { if case .listItem? = open.last?.kind { return !loose.contains(open.last!.identity) }; return false }()
                    (tag, closer) = isTight ? ("", "") : ("<p>", "</p>")
                case .orderedList:
                    let start = parts.lazy.drop { $0.identity != part.identity }.dropFirst().first.flatMap { item -> Int? in if case .listItem(let ordinal) = item.kind { return ordinal }; return nil } ?? 1
                    (tag, closer) = (start == 1 ? "<ol>" : "<ol start=\"\(start)\">", "\n</ol>")
                case .unorderedList: (tag, closer) = ("<ul>", "\n</ul>")
                case .listItem: (tag, closer) = ("<li>", "</li>")
                case .codeBlock(let language):
                    let name = language?.split(separator: " ").first.map(String.init)
                    (tag, closer) = ("<pre><code" + (name.map { " class=\"language-\(escapeHTML($0))\"" } ?? "") + ">", "</code></pre>")
                case .blockQuote: (tag, closer) = ("<blockquote>", "\n</blockquote>")
                case .thematicBreak: (tag, closer) = ("<hr>", "")
                case .table(let definition):
                    columns = definition
                    blocks.append(MarkdownBlock(kind: .table(columns: definition.map(\.alignment), rows: []), depth: lists.count, quotes: quotes))
                    (tag, closer) = ("<table>", "\n</table>")
                case .tableHeaderRow, .tableRow:
                    cells = 0
                    if case .table(let columns, let rows)? = blocks.last?.kind { blocks[blocks.count - 1].kind = .table(columns: columns, rows: rows + [[]]) }
                    (tag, closer) = ("<tr>", "</tr>")
                case .tableCell(let index):
                    let isHeader = { if case .tableHeaderRow? = open.last?.kind { return true }; return false }()
                    fillCells(to: index)
                    cells = index + 1
                    if case .table(let columns, var rows)? = blocks.last?.kind { rows[rows.count - 1].append(AttributedString()); blocks[blocks.count - 1].kind = .table(columns: columns, rows: rows) }
                    (tag, closer) = (cellTag(isHeader, index), isHeader ? "</th>" : "</td>")
                @unknown default: break
                }
                html += tag
                open.append(part); closers.append(closer)
            }
            if parts.isEmpty, !html.isEmpty, !html.hasSuffix("\n"), leaf != nil || blocks.last.map({ if case .rule = $0.kind { return true }; return false }) == true { html += "\n" }
            let kind = parts.last?.kind
            if case .thematicBreak? = kind { blocks.append(MarkdownBlock(kind: .rule, depth: lists.count, quotes: quotes)); leaf = -1; continue }

            // A task's box is drawn; the brackets go.
            var marker: String?
            if isNew, let item = lists.last, started.insert(item.identity).inserted {
                let holder = parts.last { if case .orderedList = $0.kind { return true }; if case .unorderedList = $0.kind { return true }; return false }
                marker = "•"
                if case .orderedList? = holder?.kind, case .listItem(let ordinal) = item.kind { marker = "\(ordinal)." }
                let start = String(text.characters.prefix(4)).lowercased()
                if start == "[ ] " || start == "[x] " {
                    marker = start == "[x] " ? "☑" : "☐"
                    text.removeSubrange(text.startIndex..<text.index(text.startIndex, offsetByCharacters: 4))
                    html += "<input type=\"checkbox\" disabled\(start == "[x] " ? " checked" : "")> "
                }
            }
            if case .codeBlock(let language)? = kind {
                let code = String(text.characters)
                html += escapeHTML(code)
                blocks.append(MarkdownBlock(kind: .code(language), text: AttributedString(code.hasSuffix("\n") ? String(code.dropLast()) : code), marker: marker, depth: lists.count, quotes: quotes))
                leaf = -1
                continue
            }
            html += inlineHTML(text)
            var shown = display(text)
            if parts.isEmpty, shown.characters.last == "\n" { shown.removeSubrange(shown.index(shown.endIndex, offsetByCharacters: -1)..<shown.endIndex) }
            if case .tableCell? = kind, case .table(let columns, var rows)? = blocks.last?.kind {
                rows[rows.count - 1][rows[rows.count - 1].count - 1] += shown
                blocks[blocks.count - 1].kind = .table(columns: columns, rows: rows)
                leaf = -1
                continue
            }
            if !isNew, leaf == parts.last?.identity, !blocks.isEmpty { blocks[blocks.count - 1].text += shown; continue }
            leaf = parts.last?.identity
            if case .header(let level)? = kind { blocks.append(MarkdownBlock(kind: .heading(level), text: shown, marker: marker, depth: lists.count, quotes: quotes)) }
            else { blocks.append(MarkdownBlock(kind: .paragraph, text: shown, marker: marker, depth: lists.count, quotes: quotes)) }
        }
        close(to: 0)
        return (blocks, html)
    }

    /// The run as the preview shows it: a picture by its description, no unsafe links.
    private static func display(_ run: AttributedString) -> AttributedString {
        var text = run
        if let intent = text.inlinePresentationIntent, intent.contains(.softBreak) { return AttributedString(" ") }
        if text.runs.first?.imageURL != nil { text = AttributedString("[image: " + String(text.characters) + "]") }
        if let link = text.runs.first?.link, !isSafe(link) || link.scheme == nil { text.link = nil }
        return text
    }

    private static func inlineHTML(_ run: AttributedString) -> String {
        guard let attributes = run.runs.first else { return "" }
        let text = String(run.characters), intent = attributes.inlinePresentationIntent ?? []
        if intent.contains(.softBreak) { return "\n" }
        if intent.contains(.lineBreak) { return "<br>\n" }
        var html = escapeHTML(text)
        if let image = attributes.imageURL { html = isSafe(image) ? "<img src=\"\(escapeHTML(image.absoluteString))\" alt=\"\(html)\">" : html }
        if intent.contains(.code) { html = "<code>\(html)</code>" }
        if intent.contains(.emphasized) { html = "<em>\(html)</em>" }
        if intent.contains(.stronglyEmphasized) { html = "<strong>\(html)</strong>" }
        if intent.contains(.strikethrough) { html = "<del>\(html)</del>" }
        if let link = attributes.link, isSafe(link), !text.hasPrefix("^") { html = "<a href=\"\(escapeHTML(link.absoluteString))\" rel=\"noreferrer\">\(html)</a>" }
        return html
    }
}
