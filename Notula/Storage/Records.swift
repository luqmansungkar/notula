import Foundation
import GRDB

// Persistence conformances live here rather than on the domain types, so the
// models in Models.swift stay free of storage concerns.

extension Meeting: FetchableRecord, PersistableRecord {
    static let databaseTableName = "meeting"
}

extension TranscriptRecord: FetchableRecord, PersistableRecord {
    static let databaseTableName = "transcriptRecord"
}

extension GlossaryTerm: FetchableRecord, PersistableRecord {
    static let databaseTableName = "glossaryTerm"
}

extension NoteTemplate: FetchableRecord, PersistableRecord {
    static let databaseTableName = "noteTemplate"
}

/// A chat turn as stored. Kept separate from `ChatMessage` because the stored
/// form needs a meeting foreign key.
struct ChatRecord: Identifiable, Codable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "chatRecord"

    var id: UUID
    var meetingID: UUID
    var kind: String
    var text: String
    var createdAt: Date
    var transcriptTime: TimeInterval?

    init(meetingID: UUID, message: ChatMessage) {
        self.id = message.id
        self.meetingID = meetingID
        self.kind = message.kind.rawValue
        self.text = message.text
        self.createdAt = message.createdAt
        self.transcriptTime = message.transcriptTime
    }

    var message: ChatMessage {
        ChatMessage(
            id: id,
            kind: ChatMessage.Kind(rawValue: kind) ?? .answer,
            text: text,
            createdAt: createdAt,
            transcriptTime: transcriptTime
        )
    }
}

// MARK: - Queries

extension MeetingStore {
    func allMeetings() throws -> [Meeting] {
        try queue.read { db in
            try Meeting.order(Column("startedAt").desc).fetchAll(db)
        }
    }

    func save(_ meeting: Meeting) throws {
        try queue.write { db in try meeting.save(db) }
    }

    func delete(_ meeting: Meeting) throws {
        // Remove the audio alongside the row; leaving orphaned recordings on
        // disk would quietly violate the promise that deleting means deleting.
        let directory = AppSettings.audioDirectory(for: meeting.id)
        try? FileManager.default.removeItem(at: directory)
        _ = try queue.write { db in try meeting.delete(db) }
    }

    func transcript(for meetingID: UUID) throws -> [TranscriptRecord] {
        try queue.read { db in
            try TranscriptRecord
                .filter(Column("meetingID") == meetingID)
                .order(Column("startTime"))
                .fetchAll(db)
        }
    }

    func append(_ records: [TranscriptRecord]) throws {
        guard !records.isEmpty else { return }
        try queue.write { db in
            for record in records { try record.save(db) }
        }
    }

    /// Swap in a re-transcribed version of a meeting.
    ///
    /// Done in one transaction so a meeting is never left with no transcript:
    /// either the refined version lands whole, or the previous one stays.
    func replaceTranscript(meetingID: UUID, with records: [TranscriptRecord]) throws {
        guard !records.isEmpty else { return }
        try queue.write { db in
            try TranscriptRecord
                .filter(Column("meetingID") == meetingID)
                .deleteAll(db)
            for record in records { try record.insert(db) }
        }
    }

    func saveChat(_ messages: [ChatMessage], meetingID: UUID) throws {
        try queue.write { db in
            for message in messages {
                try ChatRecord(meetingID: meetingID, message: message).save(db)
            }
        }
    }

    func chat(for meetingID: UUID) throws -> [ChatMessage] {
        try queue.read { db in
            try ChatRecord
                .filter(Column("meetingID") == meetingID)
                .order(Column("createdAt"))
                .fetchAll(db)
                .map(\.message)
        }
    }

    // MARK: Glossary

    func glossary() throws -> Glossary {
        let terms = try queue.read { db in try GlossaryTerm.fetchAll(db) }
        return Glossary(terms: terms)
    }

    func save(_ term: GlossaryTerm) throws {
        try queue.write { db in try term.save(db) }
    }

    func delete(_ term: GlossaryTerm) throws {
        _ = try queue.write { db in try term.delete(db) }
    }

    // MARK: Templates

    /// Install the shipped templates on first run, then keep the ones the user
    /// still has in step with the app.
    ///
    /// Prompt wording is app code, not user data: when a release changes how the
    /// built-in write-up reads, an existing database has to get that too, or the
    /// improvement only ever reaches people who install fresh. Seeding once and
    /// never looking again left every existing install on the wording it was
    /// first created with.
    ///
    /// So the shipped text is written back over rows still marked `isBuiltIn`,
    /// matched by name. Templates the user deleted are not resurrected, and
    /// anything they wrote themselves is untouched. If template editing is ever
    /// added to the UI, the first edit must clear `isBuiltIn` — that flag is the
    /// only thing standing between this and overwriting the user's own wording.
    func syncBuiltInTemplates() throws {
        try queue.write { db in
            guard try NoteTemplate.fetchCount(db) > 0 else {
                for template in NoteTemplate.builtIns { try template.insert(db) }
                return
            }
            for template in NoteTemplate.builtIns {
                try db.execute(
                    sql: """
                        UPDATE noteTemplate
                           SET summary = ?, instructions = ?, preferredOutput = ?, icon = ?
                         WHERE name = ? AND isBuiltIn = 1
                        """,
                    arguments: [
                        template.summary,
                        template.instructions,
                        template.preferredOutput?.rawValue,
                        template.icon,
                        template.name,
                    ]
                )
            }
        }
    }

    func templates() throws -> [NoteTemplate] {
        try queue.read { db in try NoteTemplate.order(Column("name")).fetchAll(db) }
    }

    func save(_ template: NoteTemplate) throws {
        try queue.write { db in try template.save(db) }
    }

    /// Meetings written up with this template keep their `templateID`, which
    /// now points at nothing — deliberately. It is a record of what produced
    /// the existing write-up, and the write-up itself is unaffected; the next
    /// one falls back to the default template.
    func delete(_ template: NoteTemplate) throws {
        _ = try queue.write { db in try template.delete(db) }
    }

    // MARK: Search

    /// Full-text search across every meeting's transcript.
    func searchTranscripts(_ query: String) throws -> [TranscriptRecord] {
        guard let pattern = FTS5Pattern(matchingAllTokensIn: query) else { return [] }
        return try queue.read { db in
            try TranscriptRecord
                .matching(pattern)
                .limit(200)
                .fetchAll(db)
        }
    }

    func searchMeetings(_ query: String) throws -> [Meeting] {
        guard let pattern = FTS5Pattern(matchingAllTokensIn: query) else { return [] }
        return try queue.read { db in
            try Meeting.matching(pattern).fetchAll(db)
        }
    }
}
