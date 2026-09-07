import Foundation

/// Writes each meeting to a plain Markdown file on disk.
///
/// The database is the app's own format; this is the copy other tools can read.
/// A local-first app that traps your notes inside its own SQLite file has only
/// moved the lock-in, so every meeting is mirrored to Markdown with YAML
/// front-matter — the shape Obsidian, Bear, iA Writer, static site generators
/// and `grep` all already understand.
///
/// Files are rewritten whenever the meeting changes, so the folder is always a
/// faithful mirror rather than a one-off export the user has to remember to run.
struct MarkdownExporter: Sendable {
    /// Where the Markdown mirror lives.
    static var notesDirectory: URL {
        AppSettings.dataDirectory.appending(path: "Notes", directoryHint: .isDirectory)
    }

    /// Write (or rewrite) the file for one meeting, returning its location.
    @discardableResult
    static func export(
        _ meeting: Meeting,
        transcript: [TranscriptChunk],
        chat: [ChatMessage] = []
    ) throws -> URL {
        let directory = notesDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Remove any file previously written for this meeting under a different
        // name, so renaming a meeting does not leave a stale duplicate behind.
        removeStaleFiles(for: meeting.id, in: directory)

        let url = directory.appending(path: filename(for: meeting))
        try body(meeting, transcript: transcript, chat: chat)
            .write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static func remove(_ meeting: Meeting) {
        removeStaleFiles(for: meeting.id, in: notesDirectory)
    }

    // MARK: - Naming

    /// `2026-08-16 Roblox campaign [a88b2848].md`
    ///
    /// The date leads so the folder sorts chronologically; the short id lets a
    /// rename find and replace the previous file without a schema change.
    static func filename(for meeting: Meeting) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let date = formatter.string(from: meeting.startedAt)
        return "\(date) \(sanitise(meeting.title)) [\(shortID(meeting.id))].md"
    }

    static func shortID(_ id: UUID) -> String {
        String(id.uuidString.prefix(8)).lowercased()
    }

    /// Strip characters that are illegal in filenames or awkward in a shell.
    static func sanitise(_ title: String) -> String {
        let cleaned = title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t"))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let collapsed = cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? "Untitled" : String(collapsed.prefix(60))
    }

    private static func removeStaleFiles(for id: UUID, in directory: URL) {
        let marker = "[\(shortID(id))].md"
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where file.lastPathComponent.hasSuffix(marker) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - Sections

    // The headings `body` writes and `writeUp(fromExported:)` reads back. They
    // are constants because the round trip is only exact while the two agree:
    // reword one in place and the reader stops finding the boundary, silently
    // treating the rest of the file as part of the write-up.
    static let originalNotesHeading = "## Catatan asli / Original notes"
    static let questionsHeading = "## Tanya jawab / Questions asked"
    static let transcriptHeading = "## Transkrip / Transcript"

    // MARK: - Content

    static func body(_ meeting: Meeting, transcript: [TranscriptChunk], chat: [ChatMessage]) -> String {
        var out = frontMatter(meeting)
        out += "\n# \(meeting.title)\n"

        if let enhanced = meeting.enhancedNotes, !enhanced.isEmpty {
            out += "\n\(enhanced)\n"
        }

        let notes = meeting.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty {
            // Kept verbatim and clearly separated: these are the user's own
            // words, and the write-up above is a model's interpretation of them.
            out += "\n\(originalNotesHeading)\n\n\(notes)\n"
        }

        let questions = chat.filter { $0.kind != .question || !$0.text.isEmpty }
        if !questions.isEmpty {
            out += "\n\(questionsHeading)\n\n"
            for message in chat {
                switch message.kind {
                case .question: out += "**Q:** \(message.text)\n\n"
                case .answer: out += "\(message.text)\n\n"
                case .catchUp: out += "> \(message.text.replacingOccurrences(of: "\n", with: "\n> "))\n\n"
                }
            }
        }

        if !transcript.isEmpty {
            out += "\n\(transcriptHeading)\n\n"
            for chunk in transcript {
                let who = chunk.speaker ?? (chunk.source == .me ? "Me" : "Them")
                out += "**[\(LiveContextBuffer.timestamp(chunk.startTime))] \(who):** \(chunk.text)\n\n"
            }
        }
        return out
    }

    // MARK: - Reading back

    /// The write-up section of a file this exporter wrote, if it has one.
    ///
    /// The inverse of the write-up part of `body`, and the whole of how an edit
    /// made outside the app gets back in. It deliberately reads only that one
    /// section: the transcript and the original notes are records of what
    /// happened and are not the user's to revise, and the front matter is
    /// derived from columns that have their own editors.
    ///
    /// Returns nil when the text is not a file this exporter produced. An empty
    /// string means the file is one of ours and has no write-up in it, which is
    /// a different thing from not being able to read it at all.
    static func writeUp(fromExported markdown: String) -> String? {
        let lines = markdown.components(separatedBy: "\n")

        // Skip the front matter before looking for the title, so a `#` that
        // happens to sit in a YAML value cannot be mistaken for the heading.
        var index = 0
        if lines.first == "---" {
            guard let close = lines.dropFirst().firstIndex(of: "---") else { return nil }
            index = close + 1
        }

        guard let titleIndex = lines[index...].firstIndex(where: { $0.hasPrefix("# ") }) else {
            return nil
        }

        let boundaries: Set<String> = [originalNotesHeading, questionsHeading, transcriptHeading]
        let rest = lines[(titleIndex + 1)...]
        let end = rest.firstIndex(where: { boundaries.contains($0) }) ?? lines.endIndex

        return rest[..<end]
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func frontMatter(_ meeting: Meeting) -> String {
        let iso = ISO8601DateFormatter()
        var lines = [
            "---",
            "title: \(yamlString(meeting.title))",
            "date: \(iso.string(from: meeting.startedAt))",
        ]
        if meeting.endedAt != nil {
            lines.append("duration_minutes: \(Int(meeting.duration / 60))")
        }
        lines.append("language: \(meeting.language.spoken.rawValue)")
        if let engine = meeting.transcriptionEngineID {
            lines.append("transcription_engine: \(engine)")
        }
        if let model = meeting.transcriptionModel {
            lines.append("transcription_model: \(yamlString(model))")
        }
        if !meeting.attendees.isEmpty {
            lines.append("attendees:")
            lines += meeting.attendees.map { "  - \(yamlString($0))" }
        }
        lines.append("notula_id: \(meeting.id.uuidString)")
        lines.append("---")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Quote anything YAML would otherwise misread — a title containing a colon
    /// is the common case and silently breaks front-matter parsers.
    static func yamlString(_ value: String) -> String {
        let needsQuoting = value.contains(":") || value.contains("#")
            || value.hasPrefix("-") || value.hasPrefix("[") || value.hasPrefix("{")
            || value != value.trimmingCharacters(in: .whitespaces)
        guard needsQuoting else { return value }
        return "\"\(value.replacingOccurrences(of: "\"", with: "\\\""))\""
    }
}
