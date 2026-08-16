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

    /// Install the shipped templates once, so the user can edit or delete them
    /// without them reappearing on next launch.
    func seedBuiltInTemplatesIfNeeded() throws {
        try queue.write { db in
            guard try NoteTemplate.fetchCount(db) == 0 else { return }
            for template in NoteTemplate.builtIns { try template.insert(db) }
        }
    }

    func templates() throws -> [NoteTemplate] {
        try queue.read { db in try NoteTemplate.order(Column("name")).fetchAll(db) }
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
