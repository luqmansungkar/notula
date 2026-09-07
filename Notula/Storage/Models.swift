import Foundation

/// A recorded meeting.
///
/// Plain `Codable` structs rather than ORM-specific types: persistence
/// conformances are added alongside, so the domain model does not bend around
/// the storage layer.
struct Meeting: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var title: String
    var startedAt: Date
    var endedAt: Date?

    /// Folder under Application Support holding this meeting's audio, stored
    /// relative so the whole data directory can be moved or backed up.
    var audioDirectoryName: String

    var language: LanguageProfile = .default
    var templateID: UUID?
    /// Which engine produced the transcript — worth recording, since accuracy
    /// questions later are unanswerable without it.
    var transcriptionEngineID: String?
    var transcriptionModel: String?

    /// The user's own notes, typed during the meeting.
    var notes: String = ""
    /// The enhanced write-up, once generated.
    var enhancedNotes: String?

    /// When the write-up was last changed by hand rather than by a model —
    /// either in the app, or in the Markdown file and adopted from it.
    ///
    /// Only exists so regenerating can ask first. A write-up the model wrote is
    /// disposable, since the transcript that produced it is still there; one
    /// the user wrote is not reproducible from anything.
    var writeUpEditedAt: Date?

    /// Why the last attempt to transcribe or write up this meeting failed, if
    /// it did.
    ///
    /// Persisted rather than shown once and forgotten. A failure that only
    /// existed in a dismissed alert is one the user cannot act on afterwards,
    /// and both inputs outlive the failure — the audio stays on disk and the
    /// transcript stays in the database — so every one of these is retryable.
    var transcriptionError: String?
    var writeUpError: String?

    // Reserved for calendar integration. Nullable from the start so adding it
    // later is a migration rather than a refactor.
    var calendarEventID: String?
    var attendees: [String] = []

    var duration: TimeInterval {
        (endedAt ?? Date()).timeIntervalSince(startedAt)
    }

    var isFinished: Bool { endedAt != nil }
}

/// A persisted line of transcript.
struct TranscriptRecord: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var meetingID: UUID
    var source: AudioSource
    var speaker: String?
    var text: String
    var startTime: TimeInterval
    var endTime: TimeInterval
    var confidence: Double?

    init(meetingID: UUID, chunk: TranscriptChunk) {
        self.meetingID = meetingID
        self.source = chunk.source
        self.speaker = chunk.speaker
        self.text = chunk.text
        self.startTime = chunk.startTime
        self.endTime = chunk.endTime
        self.confidence = chunk.confidence
    }

    var chunk: TranscriptChunk {
        TranscriptChunk(
            id: id,
            segmentID: id,
            source: source,
            text: text,
            speaker: speaker,
            startTime: startTime,
            endTime: endTime,
            isFinal: true,
            confidence: confidence
        )
    }
}
