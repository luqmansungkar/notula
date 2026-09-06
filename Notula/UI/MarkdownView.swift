import SwiftUI

/// Renders the Markdown the model produces.
///
/// SwiftUI's `Text(LocalizedStringKey:)` handles only *inline* Markdown — bold,
/// italic, links. Headings, lists, tables and block quotes pass through as
/// literal "##" and "|" characters, which is exactly the shape of everything
/// these write-ups are made of. So blocks are parsed here and inline spans are
/// handed to `AttributedString`, which does that part well.
///
/// Deliberately small: enough for meeting minutes (headings, bullets, numbered
/// lists, tables, quotes, code, rules) rather than a general Markdown engine.
struct MarkdownView: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(MarkdownBlock.parse(markdown).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case let .heading(level, text):
            Text(inline(text))
                .font(headingFont(level))
                .padding(.top, level <= 2 ? 8 : 4)

        case let .paragraph(text):
            Text(inline(text))
                .fixedSize(horizontal: false, vertical: true)

        case let .list(items):
            // Sub-points carry the specifics — the number, the date, the
            // caveat — so the indent is load-bearing, not decoration.
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker(for: item))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text(inline(item.text)).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(min(item.depth, 4)) * 18)
                }
            }

        case let .quote(text):
            HStack(alignment: .top, spacing: 8) {
                Rectangle()
                    .fill(.tertiary)
                    .frame(width: 3)
                Text(inline(text))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case let .table(headers, rows):
            // Action-item tables are the reason this exists; a meeting write-up
            // without them is much less useful.
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
                        Text(inline(header)).font(.callout.weight(.semibold))
                    }
                }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(inline(cell))
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(.vertical, 4)

        case let .code(text):
            Text(text)
                .font(.callout.monospaced())
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))

        case .rule:
            Divider().padding(.vertical, 4)
        }
    }

    /// Bullet glyphs change with depth so nesting survives being pasted
    /// somewhere that drops the indentation.
    private func marker(for item: MarkdownBlock.ListItem) -> String {
        if let number = item.number { return "\(number)." }
        switch item.depth {
        case 0: return "•"
        case 1: return "◦"
        default: return "▪"
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.weight(.bold)
        case 2: .title3.weight(.semibold)
        default: .headline
        }
    }

    /// Inline formatting is the part SwiftUI already does correctly.
    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }
}

/// The block structures that appear in meeting minutes.
enum MarkdownBlock {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list([ListItem])
    case quote(String)
    case table(headers: [String], rows: [[String]])
    case code(String)
    case rule

    /// One line of a list, flattened but carrying the nesting it came with.
    struct ListItem: Equatable, Sendable {
        /// 0 for a top-level point, 1 for a sub-point, and so on.
        var depth: Int
        var text: String
        /// The ordinal to show, when the item was written as a numbered one.
        var number: Int?
    }

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        let lines = markdown.components(separatedBy: .newlines)
        var index = 0

        func flushParagraph(_ buffer: inout [String]) {
            guard !buffer.isEmpty else { return }
            blocks.append(.paragraph(buffer.joined(separator: " ")))
            buffer.removeAll()
        }

        var paragraph: [String] = []

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph(&paragraph)
                index += 1
                continue
            }

            if trimmed.hasPrefix("```") {
                flushParagraph(&paragraph)
                index += 1
                var code: [String] = []
                while index < lines.count,
                      !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[index])
                    index += 1
                }
                index += 1
                blocks.append(.code(code.joined(separator: "\n")))
                continue
            }

            if trimmed.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }), trimmed.count >= 3 {
                flushParagraph(&paragraph)
                blocks.append(.rule)
                index += 1
                continue
            }

            if let hashes = trimmed.firstIndex(where: { $0 != "#" }),
               trimmed.starts(with: "#"),
               trimmed[trimmed.startIndex..<hashes].count <= 6,
               trimmed[hashes] == " " {
                flushParagraph(&paragraph)
                let level = trimmed.distance(from: trimmed.startIndex, to: hashes)
                let text = String(trimmed[hashes...]).trimmingCharacters(in: .whitespaces)
                blocks.append(.heading(level: level, text: text))
                index += 1
                continue
            }

            // A table is a header row, a separator of dashes, then body rows.
            if trimmed.hasPrefix("|"), index + 1 < lines.count,
               isSeparatorRow(lines[index + 1]) {
                flushParagraph(&paragraph)
                let headers = cells(trimmed)
                index += 2
                var rows: [[String]] = []
                while index < lines.count,
                      lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(cells(lines[index]))
                    index += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            if trimmed.hasPrefix("> ") {
                flushParagraph(&paragraph)
                var quoted: [String] = []
                while index < lines.count,
                      lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    let text = lines[index].trimmingCharacters(in: .whitespaces)
                    quoted.append(String(text.dropFirst()).trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                blocks.append(.quote(quoted.joined(separator: " ")))
                continue
            }

            if listItem(line) != nil {
                flushParagraph(&paragraph)
                // Indent width is whatever the model felt like using — two
                // spaces, four, a tab — and it is not always consistent within
                // one list. So depth comes from the *order* of the indents
                // seen rather than from dividing by an assumed unit.
                var items: [ListItem] = []
                var indents: [Int] = []
                var counters: [Int] = []

                while index < lines.count {
                    // A blank line between points is a loose list, not the end
                    // of one; models emit those constantly.
                    if lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                        var lookahead = index
                        while lookahead < lines.count,
                              lines[lookahead].trimmingCharacters(in: .whitespaces).isEmpty {
                            lookahead += 1
                        }
                        guard lookahead < lines.count, listItem(lines[lookahead]) != nil else { break }
                        index = lookahead
                        continue
                    }

                    guard let parsed = listItem(lines[index]) else { break }

                    while let last = indents.last, parsed.indent < last {
                        indents.removeLast()
                        counters.removeLast()
                    }
                    if indents.isEmpty || parsed.indent > indents[indents.count - 1] {
                        indents.append(parsed.indent)
                        counters.append(0)
                    }

                    let depth = indents.count - 1
                    counters[depth] += 1
                    items.append(ListItem(
                        depth: depth,
                        text: parsed.text,
                        number: parsed.ordered ? counters[depth] : nil
                    ))
                    index += 1
                }

                blocks.append(.list(items))
                continue
            }

            paragraph.append(trimmed)
            index += 1
        }

        flushParagraph(&paragraph)
        return blocks
    }

    /// Splits a raw (untrimmed) line into its indent, marker kind and text.
    ///
    /// The indent has to be measured before trimming, which is why this takes
    /// the raw line: reading it off a trimmed one is how nesting gets lost.
    static func listItem(_ line: String) -> (indent: Int, ordered: Bool, text: String)? {
        var indent = 0
        var start = line.startIndex
        while start < line.endIndex {
            switch line[start] {
            case " ": indent += 1
            case "\t": indent += 4
            default:
                let rest = String(line[start...])
                if isBullet(rest) {
                    return (indent, false, String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                }
                if let drop = numberedPrefixLength(rest) {
                    return (indent, true, String(rest.dropFirst(drop)).trimmingCharacters(in: .whitespaces))
                }
                return nil
            }
            start = line.index(after: start)
        }
        return nil
    }

    static func isBullet(_ line: String) -> Bool {
        line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ")
    }

    /// Length of a "1. " style prefix, or nil when the line is not a list item.
    static func numberedPrefixLength(_ line: String) -> Int? {
        var digits = 0
        for character in line {
            if character.isNumber { digits += 1 } else { break }
        }
        guard digits > 0 else { return nil }
        let rest = line.dropFirst(digits)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return digits + 2
    }

    static func isSeparatorRow(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|") else { return false }
        return trimmed.allSatisfy { "|-: ".contains($0) } && trimmed.contains("-")
    }

    static func cells(_ line: String) -> [String] {
        line.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "|"))
            .components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
