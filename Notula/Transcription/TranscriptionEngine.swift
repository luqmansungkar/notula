import Foundation

/// A single piece of transcribed speech.
///
/// Engines emit these incrementally. A chunk with `isFinal == false` is a
/// hypothesis that may be revised or replaced; only final chunks are persisted
/// and fed to `LiveContextBuffer`.
struct TranscriptChunk: Sendable, Identifiable {
    let id: UUID
    let segmentID: UUID
    let source: AudioSource
    var text: String
    /// Set only once diarization has run over a `.them` segment, or when a
    /// cloud engine returns speaker labels of its own.
    var speaker: String?
    let startTime: TimeInterval
    let endTime: TimeInterval
    var isFinal: Bool
    /// Engine-reported confidence in [0, 1], when the engine provides one.
    var confidence: Double?

    init(
        id: UUID = UUID(),
        segmentID: UUID,
        source: AudioSource,
        text: String,
        speaker: String? = nil,
        startTime: TimeInterval,
        endTime: TimeInterval,
        isFinal: Bool,
        confidence: Double? = nil
    ) {
        self.id = id
        self.segmentID = segmentID
        self.source = source
        self.text = text
        self.speaker = speaker
        self.startTime = startTime
        self.endTime = endTime
        self.isFinal = isFinal
        self.confidence = confidence
    }
}

/// What language the transcriber should assume.
///
/// `auto` is deliberately *not* the default. Whisper decides the language from
/// roughly the first 30 seconds of audio, which misfires badly on the
/// English/Indonesian code-switching that is normal in Indonesian meetings — a
/// meeting that opens with English small talk gets locked into English for its
/// entire duration. Forcing the language avoids that failure outright.
enum TranscriptionLanguage: String, Codable, Sendable, CaseIterable {
    case indonesian = "id"
    case english = "en"
    case auto

    /// The value to hand to an engine, or nil to request detection.
    var languageCode: String? {
        self == .auto ? nil : rawValue
    }

    var displayName: String {
        switch self {
        case .indonesian: "Bahasa Indonesia"
        case .english: "English"
        case .auto: "Auto-detect"
        }
    }
}

/// Configuration handed to an engine at the start of a meeting.
struct TranscriptionConfig: Sendable {
    var language: TranscriptionLanguage = .indonesian
    /// Terms to bias decoding toward: names, product names, internal jargon.
    /// See `Glossary` — biasing is best-effort, the post-correction pass is the
    /// reliable path.
    var glossaryTerms: [String] = []
    /// Engine-specific model identifier (e.g. "large-v3-turbo", "nova-3").
    var model: String?
}

/// The seam that makes the app model-agnostic.
///
/// Every implementation consumes tagged audio segments and produces transcript
/// chunks. Local and cloud engines are interchangeable at runtime; the app
/// defaults to the local one so it works offline and free unless asked otherwise.
protocol TranscriptionEngine: Sendable {
    /// Stable identifier used for persistence and settings.
    var id: String { get }
    var displayName: String { get }

    /// True if the engine sends audio off this machine. Drives the privacy
    /// indicator and the cost meter in the UI.
    var requiresNetwork: Bool { get }

    /// False only for batch engines that return nothing until recording stops.
    /// Gates the mid-meeting chat panel: you cannot ask "what did I miss?" of a
    /// transcript that does not exist yet.
    var supportsLiveTranscript: Bool { get }

    /// Estimated cost per hour of audio in USD. Zero for local engines.
    var estimatedCostPerHourUSD: Decimal { get }

    /// Consume segments, produce chunks. The returned stream finishes when the
    /// input stream finishes and all pending work has drained.
    func transcribe(
        segments: AsyncStream<SpeechSegment>,
        config: TranscriptionConfig
    ) -> AsyncThrowingStream<TranscriptChunk, Error>

    /// Whether this engine can re-transcribe the finished recording in one pass.
    ///
    /// Segment-by-segment transcription is what makes a live transcript possible,
    /// but it costs accuracy: each utterance is transcribed blind, with no
    /// surrounding conversation to disambiguate a word, keep a product name
    /// spelled consistently, or place a sentence boundary. Given the whole file
    /// at once, the same engine does measurably better.
    ///
    /// So engines that can do both are used both ways — live for responsiveness,
    /// then once more over the complete audio to produce the transcript that is
    /// actually kept and summarised.
    ///
    /// **This and `finalPass` must stay declared here, not only in the extension
    /// below.** Engines are held as `any TranscriptionEngine`, and a member that
    /// exists only in a protocol extension is dispatched statically: every call
    /// through the existential took the default `false`, so the whole final pass
    /// silently never ran, whatever the settings said. Making them requirements
    /// is what restores dynamic dispatch to the engine's own implementation.
    var supportsFinalPass: Bool { get }

    /// Re-transcribe complete recordings. Returns an empty array if unsupported.
    func finalPass(
        audioFiles: [(source: AudioSource, url: URL)],
        config: TranscriptionConfig
    ) async throws -> [TranscriptChunk]
}

extension TranscriptionEngine {
    var supportsFinalPass: Bool { false }

    func finalPass(
        audioFiles: [(source: AudioSource, url: URL)],
        config: TranscriptionConfig
    ) async throws -> [TranscriptChunk] {
        []
    }
}
