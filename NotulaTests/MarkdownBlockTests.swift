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
        guard case let .list(items) = blocks[0] else {
            Issue.record("expected a list"); return
        }
        #expect(items.map(\.text) == ["satu", "dua", "tiga"])
        #expect(items.allSatisfy { $0.depth == 0 && $0.number == nil })
    }

    @Test("Numbered lists are recognised")
    func numbered() {
        let blocks = MarkdownBlock.parse("1. pertama\n2. kedua")
        guard case let .list(items) = blocks[0] else {
            Issue.record("expected a numbered list"); return
        }
        #expect(items.map(\.text) == ["pertama", "kedua"])
        #expect(items.map(\.number) == [1, 2])
    }

    // MARK: Nesting
    //
    // The point-by-point write-up style leans on sub-points to carry the
    // specifics — the number, the date, the caveat — so a parser that flattens
    // them loses the structure that makes the notes readable. Indentation was
    // being trimmed off before the bullet test ran, so every sub-point came
    // back as a sibling.

    @Test("Sub-points keep their depth")
    func nestedBullets() {
        let source = """
            - LPT: target sprint 16 tercapai
              - Flip Deals landing: ~280ms
              - Shopee Deals: ~210ms
            - BMT: belum ada inisiatif
            """
        let blocks = MarkdownBlock.parse(source)
        #expect(blocks.count == 1)
        guard case let .list(items) = blocks[0] else {
            Issue.record("expected a list"); return
        }
        #expect(items.map(\.depth) == [0, 1, 1, 0])
        #expect(items[1].text == "Flip Deals landing: ~280ms")
    }

    @Test("Depth comes from the order of indents, not their width")
    func indentWidthDoesNotMatter() {
        // Two spaces, four spaces and a tab all mean "one level in"; models
        // pick whichever they like, and change their mind mid-list.
        for indent in ["  ", "    ", "\t"] {
            let blocks = MarkdownBlock.parse("- induk\n\(indent)- anak\n- induk lagi")
            guard case let .list(items) = blocks[0] else {
                Issue.record("expected a list for indent \(indent.debugDescription)"); return
            }
            #expect(items.map(\.depth) == [0, 1, 0])
        }
    }

    @Test("Three levels of nesting are kept distinct")
    func deepNesting() {
        let source = """
            - satu
              - dua
                - tiga
              - dua lagi
            """
        guard case let .list(items) = MarkdownBlock.parse(source)[0] else {
            Issue.record("expected a list"); return
        }
        #expect(items.map(\.depth) == [0, 1, 2, 1])
    }

    @Test("A blank line between points does not split the list")
    func looseList() {
        // A "loose" list is still one list, and models emit them constantly.
        let blocks = MarkdownBlock.parse("- satu\n\n- dua\n\n## Berikutnya")
        #expect(blocks.count == 2)
        guard case let .list(items) = blocks[0] else {
            Issue.record("expected one list"); return
        }
        #expect(items.map(\.text) == ["satu", "dua"])
    }

    @Test("Numbering restarts per level and continues after a nested run")
    func nestedNumbering() {
        let source = """
            1. pertama
               1. anak pertama
               2. anak kedua
            2. kedua
            """
        guard case let .list(items) = MarkdownBlock.parse(source)[0] else {
            Issue.record("expected a list"); return
        }
        #expect(items.map(\.number) == [1, 1, 2, 2])
        #expect(items.map(\.depth) == [0, 1, 1, 0])
    }

    @Test("A sub-point may use a different marker from its parent")
    func mixedMarkers() {
        guard case let .list(items) = MarkdownBlock.parse("- induk\n  1. anak")[0] else {
            Issue.record("expected a list"); return
        }
        #expect(items.map(\.depth) == [0, 1])
        #expect(items.map(\.number) == [nil, 1])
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
