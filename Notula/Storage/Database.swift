import Foundation
import GRDB

/// Local, file-backed storage. No account, no sync, no server.
///
/// Everything lives under one directory the user can back up, move, or delete
/// wholesale — that is what "local only" has to mean in practice.
final class MeetingStore: Sendable {
    let queue: DatabaseQueue

    static let shared: MeetingStore = {
        do {
            return try MeetingStore()
        } catch {
            fatalError("Could not open the Notula database: \(error)")
        }
    }()

    init(path: URL? = nil) throws {
        let directory = AppSettings.dataDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var configuration = Configuration()
        // Meetings are written from a background pipeline while the UI reads;
        // WAL keeps readers from blocking the writer.
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL")
        }

        queue = try DatabaseQueue(
            path: (path ?? directory.appending(path: "notula.sqlite")).path,
            configuration: configuration
        )
        try Self.migrator.migrate(queue)
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            try db.create(table: "meeting") { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("startedAt", .datetime).notNull()
                t.column("endedAt", .datetime)
                t.column("audioDirectoryName", .text).notNull()
                t.column("language", .blob).notNull()
                t.column("templateID", .text)
                t.column("transcriptionEngineID", .text)
                t.column("transcriptionModel", .text)
                t.column("notes", .text).notNull().defaults(to: "")
                t.column("enhancedNotes", .text)
                // Reserved for calendar integration, which is deliberately out
                // of v1 scope. Present from the start so adding it later is a
                // migration rather than a refactor.
                t.column("calendarEventID", .text)
                t.column("attendees", .blob).notNull()
            }

            try db.create(table: "transcriptRecord") { t in
                t.primaryKey("id", .text)
                t.belongsTo("meeting", onDelete: .cascade).notNull()
                t.column("source", .text).notNull()
                t.column("speaker", .text)
                t.column("text", .text).notNull()
                t.column("startTime", .double).notNull()
                t.column("endTime", .double).notNull()
                t.column("confidence", .double)
            }
            try db.create(index: "transcript_by_meeting", on: "transcriptRecord",
                          columns: ["meetingID", "startTime"])

            try db.create(table: "chatRecord") { t in
                t.primaryKey("id", .text)
                t.belongsTo("meeting", onDelete: .cascade).notNull()
                t.column("kind", .text).notNull()
                t.column("text", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("transcriptTime", .double)
            }

            try db.create(table: "glossaryTerm") { t in
                t.primaryKey("id", .text)
                t.column("term", .text).notNull().unique()
                t.column("variants", .blob).notNull()
                t.column("note", .text)
            }

            try db.create(table: "noteTemplate") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("summary", .text).notNull()
                t.column("instructions", .text).notNull()
                t.column("preferredOutput", .text)
                t.column("isBuiltIn", .boolean).notNull().defaults(to: false)
            }
        }

        // Full-text search across transcripts and notes, so a question like
        // "when did we discuss pricing?" is answerable across all meetings.
        migrator.registerMigration("v1-fts") { db in
            try db.create(virtualTable: "transcriptSearch", using: FTS5()) { t in
                t.synchronize(withTable: "transcriptRecord")
                t.column("text")
                t.tokenizer = .unicode61(diacritics: .remove)
            }
            try db.create(virtualTable: "meetingSearch", using: FTS5()) { t in
                t.synchronize(withTable: "meeting")
                t.column("title")
                t.column("notes")
                t.column("enhancedNotes")
                t.tokenizer = .unicode61(diacritics: .remove)
            }
        }

        // Retry state. Recorded on the meeting so a failed transcription or
        // write-up is still visible — and still actionable — after a relaunch.
        //
        // `.immediate` rather than the default: a deferred migration disables
        // foreign keys and then audits the *entire* database on the way out.
        // A real database here already held transcript rows whose meeting was
        // gone, so that audit turned an added column into a fatal error on
        // launch — losing access to every meeting over two nullable columns.
        // Adding a column cannot create a violation, so there is nothing here
        // worth checking the whole file for.
        migrator.registerMigration("v2-retry", foreignKeyChecks: .immediate) { db in
            try db.alter(table: "meeting") { t in
                t.add(column: "transcriptionError", .text)
                t.add(column: "writeUpError", .text)
            }
        }

        // Templates became editable, so they need an icon to be picked out of a
        // menu — and, more importantly, the user can now write their own.
        // `.immediate` for the same reason as above.
        migrator.registerMigration("v3-template-icon", foreignKeyChecks: .immediate) { db in
            try db.alter(table: "noteTemplate") { t in
                t.add(column: "icon", .text)
            }
        }

        // The write-up became editable by hand, which needs recording so that
        // regenerating can ask before discarding it. `.immediate` again.
        migrator.registerMigration("v4-write-up-edited", foreignKeyChecks: .immediate) { db in
            try db.alter(table: "meeting") { t in
                t.add(column: "writeUpEditedAt", .datetime)
            }
        }

        return migrator
    }
}
