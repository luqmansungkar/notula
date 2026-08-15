import Foundation

/// Keeps a bounded, always-current view of the meeting for mid-meeting Q&A.
///
/// The naive approach — put the whole transcript in every prompt — breaks
/// exactly the small local models this app exists to support: a 90-minute
/// meeting is well past the context window of an 8B model running in Ollama, and
/// it makes every question slower and more expensive than the last.
///
/// Instead the recent past is kept verbatim (where questions usually point) and
/// the older past is compacted into a running summary. Prompt size then stays
/// roughly flat no matter how long the meeting runs.
actor LiveContextBuffer {
    struct Configuration: Sendable {
        /// How much recent transcript to keep word for word.
        var verbatimWindow: TimeInterval = 600
        /// Compact at most this often, to avoid burning tokens on a chatty meeting.
        var compactionInterval: TimeInterval = 300
        /// Compact early if the verbatim tail grows past this many characters,
        /// regardless of the clock. Roughly 4 chars per token.
        var compactionCharacterBudget: Int = 12_000
    }

    private var configuration: Configuration
    private var chunks: [TranscriptChunk] = []
    /// Rolling summary of everything already dropped from `chunks`.
    private(set) var compactedSummary: String = ""
    private var lastCompaction: Date = .distantPast
    private var isCompacting = false

    /// Where the user's attention last was. Everything after this is what they
    /// missed — this is what makes "what did I miss?" answer the actual question
    /// rather than re-summarising the whole meeting.
    private(set) var lastSeenTime: TimeInterval = 0

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    // MARK: - Ingest

    func append(_ chunk: TranscriptChunk) {
        guard chunk.isFinal else { return }
        chunks.append(chunk)
    }

    /// The user is demonstrably present — they are typing notes. Move the marker
    /// up so a later catch-up does not replay what they were awake for.
    func markSeen(upTo time: TimeInterval) {
        lastSeenTime = max(lastSeenTime, time)
    }

    var currentTime: TimeInterval { chunks.last?.endTime ?? 0 }

    // MARK: - Reads

    /// Transcript kept verbatim: the tail of the meeting.
    func verbatimTail() -> [TranscriptChunk] {
        let cutoff = currentTime - configuration.verbatimWindow
        return chunks.filter { $0.endTime >= cutoff }
    }

    /// Everything said since the user last paid attention.
    ///
    /// Returns nil when nothing new has been said, so the caller can say "you
    /// haven't missed anything" instead of fabricating a summary of silence.
    func missedSinceLastSeen() -> (missed: [TranscriptChunk], leadIn: [TranscriptChunk])? {
        let missed = chunks.filter { $0.startTime >= lastSeenTime }
        guard !missed.isEmpty else { return nil }

        // A little prior context so the summary is not unanchored mid-sentence.
        let leadIn = chunks
            .filter { $0.endTime < lastSeenTime }
            .suffix(4)
        return (missed, Array(leadIn))
    }

    /// Advance the marker to now. Called after a catch-up is delivered.
    func markCaughtUp() {
        lastSeenTime = currentTime
    }

    /// Assemble the bounded context handed to the model for a question.
    func promptContext() -> String {
        var parts: [String] = []
        if !compactedSummary.isEmpty {
            parts.append("## Earlier in the meeting (summarised)\n\(compactedSummary)")
        }
        let tail = Self.render(verbatimTail())
        if !tail.isEmpty {
            parts.append("## Recent transcript (verbatim)\n\(tail)")
        }
        return parts.joined(separator: "\n\n")
    }

    static func render(_ chunks: [TranscriptChunk]) -> String {
        chunks.map { chunk in
            let who = chunk.speaker ?? (chunk.source == .me ? "Me" : "Them")
            return "[\(timestamp(chunk.startTime))] \(who): \(chunk.text)"
        }.joined(separator: "\n")
    }

    static func timestamp(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    // MARK: - Compaction

    /// True when the verbatim tail has outgrown its budget or its time slot.
    func needsCompaction() -> Bool {
        guard !isCompacting else { return false }
        let older = chunks.filter { $0.endTime < currentTime - configuration.verbatimWindow }
        guard !older.isEmpty else { return false }

        let tailSize = Self.render(verbatimTail()).count
        let dueByClock = Date().timeIntervalSince(lastCompaction) >= configuration.compactionInterval
        return dueByClock || tailSize > configuration.compactionCharacterBudget
    }

    /// The text that should be folded into the summary, or nil if there is none.
    func pendingCompactionText() -> String? {
        let older = chunks.filter { $0.endTime < currentTime - configuration.verbatimWindow }
        guard !older.isEmpty else { return nil }
        return Self.render(older)
    }

    func beginCompaction() { isCompacting = true }

    /// Install a freshly computed summary and drop the chunks it now covers.
    ///
    /// Chunks are only discarded once their replacement exists, so a failed
    /// compaction loses nothing.
    func finishCompaction(newSummary: String) {
        compactedSummary = newSummary
        let cutoff = currentTime - configuration.verbatimWindow
        chunks.removeAll { $0.endTime < cutoff }
        lastCompaction = Date()
        isCompacting = false
    }

    func abortCompaction() { isCompacting = false }
}
