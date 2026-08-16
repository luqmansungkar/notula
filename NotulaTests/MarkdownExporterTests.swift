import Testing
import Foundation
@testable import Notula

/// The Markdown mirror is what other tools read, so its format is a contract.
/// Front-matter that fails to parse is worse than no front-matter: Obsidian
/// renders the raw YAML into the note body.
struct MarkdownExporterTests {
    static func meeting(title: String = "Roblox campaign", notes: String = "") -> Meeting {
        var m = Meeting(
            title: title,
            startedAt: Date(timeIntervalSince1970: 1_786_800_000),
            audioDirectoryName: "x"
        )
        m.endedAt = m.startedAt.addingTimeInterval(1_800)
        m.notes = notes
        m.enhancedNotes = "## Ringkasan\nDeploy dipindah ke Selasa."
        m.transcriptionEngineID = "elevenlabs"
        return m
    }

    @Test("Filename sorts by date and carries a stable id")
    func filenameShape() {
        let name = MarkdownExporter.filename(for: Self.meeting())
        #expect(name.hasSuffix(".md"))
        #expect(name.contains("Roblox campaign"))
        // Leading date keeps the folder chronological in Finder.
        #expect(name.first?.isNumber == true)
    }

    @Test("Characters illegal in filenames are stripped")
    func sanitisesFilename() {
        let name = MarkdownExporter.filename(for: Self.meeting(title: "Q3: pricing / margin?"))
        #expect(!name.contains("/"))
        #expect(!name.contains(":"))
        #expect(!name.contains("?"))
        #expect(name.contains("Q3"))
    }

    @Test("A title containing a colon is quoted so YAML still parses")
    func quotesColonInFrontMatter() {
        // Unquoted, "title: Q3: pricing" is a YAML syntax error and the whole
        // front-matter block leaks into the rendered note.
        let front = MarkdownExporter.frontMatter(Self.meeting(title: "Q3: pricing"))
        #expect(front.contains("title: \"Q3: pricing\""))
    }

    @Test("Front-matter carries the fields other tools index on")
    func frontMatterFields() {
        let front = MarkdownExporter.frontMatter(Self.meeting())
        for key in ["title:", "date:", "duration_minutes:", "language:", "notula_id:"] {
            #expect(front.contains(key))
        }
        #expect(front.hasPrefix("---\n"))
        #expect(front.hasSuffix("---\n"))
    }

    @Test("The user's own notes are kept verbatim and clearly separated")
    func keepsOriginalNotes() {
        let meeting = Self.meeting(notes: "rilis jumat?")
        let body = MarkdownExporter.body(meeting, transcript: [], chat: [])
        #expect(body.contains("rilis jumat?"))
        // The model's write-up and the user's own words must not be conflated.
        #expect(body.contains("Original notes"))
        #expect(body.contains("Deploy dipindah ke Selasa."))
    }

    @Test("Transcript is written with speaker and timestamp")
    func writesTranscript() {
        let chunk = TranscriptChunk(
            segmentID: UUID(), source: .them, text: "nanti kita deploy ke staging",
            speaker: "Speaker 2", startTime: 65, endTime: 68, isFinal: true
        )
        let body = MarkdownExporter.body(Self.meeting(), transcript: [chunk], chat: [])
        #expect(body.contains("Speaker 2"))
        #expect(body.contains("01:05"))
        #expect(body.contains("nanti kita deploy ke staging"))
    }

    @Test("An empty title still produces a usable filename")
    func handlesEmptyTitle() {
        let name = MarkdownExporter.filename(for: Self.meeting(title: "   "))
        #expect(name.contains("Untitled"))
    }

    @Test("Renaming replaces the old file rather than leaving a duplicate")
    func rewriteRemovesStaleFile() throws {
        var meeting = Self.meeting(title: "First name")
        let firstURL = try MarkdownExporter.export(meeting, transcript: [])
        #expect(FileManager.default.fileExists(atPath: firstURL.path))

        meeting.title = "Second name"
        let secondURL = try MarkdownExporter.export(meeting, transcript: [])

        #expect(FileManager.default.fileExists(atPath: secondURL.path))
        // The stale file must be gone, or the folder accumulates a copy per rename.
        #expect(!FileManager.default.fileExists(atPath: firstURL.path))

        try? FileManager.default.removeItem(at: secondURL)
    }
}
