import Testing
@testable import Notula

/// Meeting write-ups are almost entirely headings, bullets and action-item
/// tables — precisely the block constructs SwiftUI's built-in Markdown support
/// ignores, which is why they were rendering as literal "##" and "|".
struct MarkdownBlockTests {
    @Test("Headings are parsed with their level")
    func headings() {
        let blocks = MarkdownBlock.parse("# Title\n\n## Ringkasan\n\n### Detail")
        #expect(blocks.count == 3)
        guard case let .heading(l1, t1) = blocks[0],
              case let .heading(l2, _) = blocks[1],
              case let .heading(l3, _) = blocks[2] else {
            Issue.record("expected three headings"); return
        }
        #expect((l1, l2, l3) == (1, 2, 3))
        #expect(t1 == "Title")
    }

    @Test("A hash without a space is not a heading")
    func hashWithoutSpace() {
        // "#deploy" is a tag or a channel name, not a heading.
        let blocks = MarkdownBlock.parse("#deploy hari Selasa")
        guard case .paragraph = blocks[0] else {
            Issue.record("expected a paragraph"); return
        }
    }

    @Test("Bullet lists group into one block")
    func bullets() {
        let blocks = MarkdownBlock.parse("- satu\n- dua\n- tiga")
        #expect(blocks.count == 1)
        guard case let .bulleted(items) = blocks[0] else {
            Issue.record("expected a list"); return
        }
        #expect(items == ["satu", "dua", "tiga"])
    }

    @Test("Numbered lists are recognised")
    func numbered() {
        let blocks = MarkdownBlock.parse("1. pertama\n2. kedua")
        guard case let .numbered(items) = blocks[0] else {
            Issue.record("expected a numbered list"); return
        }
        #expect(items == ["pertama", "kedua"])
    }

    @Test("Action-item tables parse into headers and rows")
    func table() {
        // The shape every Notulen Rapat ends with.
        let source = """
            | Tindakan | PIC | Tenggat |
            |---|---|---|
            | Kirim pull request | Adrian | Jumat |
            | Deploy ke production | | Selasa |
            """
        let blocks = MarkdownBlock.parse(source)
        guard case let .table(headers, rows) = blocks[0] else {
            Issue.record("expected a table"); return
        }
        #expect(headers == ["Tindakan", "PIC", "Tenggat"])
        #expect(rows.count == 2)
        #expect(rows[0] == ["Kirim pull request", "Adrian", "Jumat"])
        // An unspecified owner must stay empty rather than shifting the columns.
        #expect(rows[1] == ["Deploy ke production", "", "Selasa"])
    }

    @Test("Paragraph lines are joined, blank lines separate blocks")
    func paragraphs() {
        let blocks = MarkdownBlock.parse("baris satu\nbaris dua\n\nparagraf kedua")
        #expect(blocks.count == 2)
        guard case let .paragraph(first) = blocks[0] else {
            Issue.record("expected a paragraph"); return
        }
        #expect(first == "baris satu baris dua")
    }

    @Test("Quotes and rules are recognised")
    func quotesAndRules() {
        let blocks = MarkdownBlock.parse("> catatan penting\n\n---\n\nsetelahnya")
        guard case let .quote(text) = blocks[0] else {
            Issue.record("expected a quote"); return
        }
        #expect(text == "catatan penting")
        guard case .rule = blocks[1] else {
            Issue.record("expected a rule"); return
        }
    }

    @Test("Code fences are kept verbatim")
    func codeFence() {
        let blocks = MarkdownBlock.parse("```\nlet x = 1\n```")
        guard case let .code(text) = blocks[0] else {
            Issue.record("expected code"); return
        }
        #expect(text == "let x = 1")
    }

    @Test("A realistic write-up parses into the expected block sequence")
    func realWriteUp() {
        let source = """
            ## Ringkasan
            Rapat membahas proses rilis.

            ## Keputusan
            - Deploy ke staging dulu
            - Rilis hari Selasa

            ## Tindak Lanjut
            | Tindakan | PIC | Tenggat |
            |---|---|---|
            | Kirim PR | Adrian | Jumat |
            """
        let blocks = MarkdownBlock.parse(source)
        #expect(blocks.count == 6)
        guard case .table = blocks[5] else {
            Issue.record("expected the write-up to end with a table"); return
        }
    }
}
