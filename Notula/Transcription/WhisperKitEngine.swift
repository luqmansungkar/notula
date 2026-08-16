import Foundation
import OSLog
import WhisperKit

/// Local transcription on the Neural Engine. The default engine.
///
/// Chosen over Apple's `SpeechAnalyzer` for one decisive reason: as of macOS 26
/// `SpeechTranscriber.supportedLocales` does not include `id_ID`. It covers
/// `ms_MY` (Malay), which is a related but genuinely different language and not
/// an acceptable substitute. Whisper is the only on-device option that handles
/// Indonesian properly.
actor WhisperKitEngine: TranscriptionEngine {
    nonisolated let id = "whisperkit"
    nonisolated let displayName = "WhisperKit (on this Mac)"
    nonisolated let requiresNetwork = false
    nonisolated let supportsLiveTranscript = true
    nonisolated let estimatedCostPerHourUSD: Decimal = 0


    private let log = Logger(subsystem: "dev.luqman.Notula", category: "WhisperKit")

    /// Above this no-speech probability, a short segment is treated as
    /// hallucinated rather than heard. Only applied to short segments: a long
    /// one almost certainly contains real speech even if the score is poor, and
    /// deleting real discussion is worse than keeping a stray phrase.
    static let noSpeechProbLimit: Float = 0.6
    static let shortSegmentWordLimit = 6

    /// Where Whisper weights live. Not bundled — a large-v3 download is well
    /// over a gigabyte, and bundling it would balloon a 15 MB app.
    static var modelDirectory: URL {
        AppSettings.dataDirectory.appending(path: "Models", directoryHint: .isDirectory)
    }

    /// Adopt weights already downloaded to WhisperKit's default location.
    ///
    /// Moves rather than re-downloads, because the alternative is asking the
    /// user to pull another gigabyte for a path change.
    static func migrateLegacyModelsIfNeeded() {
        let legacy = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Documents/huggingface")
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacy.path),
              !fm.fileExists(atPath: modelDirectory.appending(path: "models").path)
        else { return }

        try? fm.createDirectory(at: modelDirectory, withIntermediateDirectories: true)
        try? fm.moveItem(at: legacy.appending(path: "models"),
                         to: modelDirectory.appending(path: "models"))
        // Only remove the legacy root if emptying it left nothing behind.
        if let rest = try? fm.contentsOfDirectory(atPath: legacy.path), rest.isEmpty {
            try? fm.removeItem(at: legacy)
        }
    }
    private var pipe: WhisperKit?
    private var loadedModel: String?

    /// Progress of the one-time model download and specialisation, for the UI.
    private(set) var isLoading = false

    /// What the engine is doing, so the UI can explain a long first run rather
    /// than appearing frozen.
    enum Readiness: Sendable, Equatable {
        case idle
        case downloading
        /// Core ML compiles the model for this specific chip on first use. It
        /// can take several minutes for a large model and happens once.
        case preparing
        case ready
        case failed(String)
    }

    private(set) var readiness: Readiness = .idle

    /// Load the model. Weights are fetched from HuggingFace on first use and
    /// cached, which is why they are never bundled — it keeps the .app tiny.
    func prepare(model: String? = nil) async throws {
        let wanted = model ?? WhisperModels.default
        if pipe != nil, loadedModel == wanted { return }

        isLoading = true
        defer { isLoading = false }

        Self.migrateLegacyModelsIfNeeded()

        let alreadyDownloaded = FileManager.default.fileExists(
            atPath: Self.modelDirectory.appending(path: "models").path)
        readiness = alreadyDownloaded ? .preparing : .downloading

        // Keep weights inside the app's own data directory. WhisperKit
        // otherwise defaults to ~/Documents/huggingface, which drops a couple of
        // gigabytes into the user's Documents folder and breaks the promise that
        // everything Notula owns sits under one directory they can back up or
        // delete wholesale.
        let config = WhisperKitConfig(
            model: wanted,
            downloadBase: Self.modelDirectory,
            prewarm: true,
            load: true,
            download: true
        )
        do {
            pipe = try await WhisperKit(config)
        } catch {
            readiness = .failed(error.localizedDescription)
            throw error
        }
        loadedModel = wanted
        readiness = .ready
        log.info("Loaded \(wanted, privacy: .public)")
    }

    nonisolated func transcribe(
        segments: AsyncStream<SpeechSegment>,
        config: TranscriptionConfig
    ) -> AsyncThrowingStream<TranscriptChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await prepare(model: config.model)
                    // Segments are processed one at a time on purpose. Two
                    // concurrent Whisper instances would double memory and
                    // thrash the ANE for no throughput gain.
                    for await segment in segments {
                        if Task.isCancelled { break }
                        for chunk in try await transcribeOne(segment, config: config) {
                            continuation.yield(chunk)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func transcribeOne(
        _ segment: SpeechSegment,
        config: TranscriptionConfig
    ) async throws -> [TranscriptChunk] {
        guard let pipe else { return [] }

        let options = decodingOptions(for: config, pipe: pipe)
        var results = try await pipe.transcribe(audioArray: segment.samples, decodeOptions: options)

        // Defence against argmax-oss-swift issue #372: supplying promptTokens
        // can make transcription come back empty. A missing product name is a
        // blemish; a missing minute of meeting is data loss. If biasing produced
        // nothing, retry once without it.
        if options.promptTokens != nil, Self.isEffectivelyEmpty(results) {
            log.warning("Empty result with glossary biasing — retrying without it (issue #372)")
            var fallback = options
            fallback.promptTokens = nil
            results = try await pipe.transcribe(audioArray: segment.samples, decodeOptions: fallback)
        }

        let filter = HallucinationFilter()
        return results.flatMap { result in
            result.segments.compactMap { whisperSegment -> TranscriptChunk? in
                let raw = whisperSegment.text.trimmingCharacters(in: .whitespacesAndNewlines)

                // Whisper's own estimate that a window contains no speech is
                // better evidence than any pattern match, so use it first. This
                // is what catches a bare "Terima kasih." emitted over a quiet
                // passage — a phrase far too ordinary to blocklist outright,
                // since people genuinely say it in meetings.
                if whisperSegment.noSpeechProb > Self.noSpeechProbLimit,
                   raw.split(whereSeparator: \.isWhitespace).count <= Self.shortSegmentWordLimit {
                    return nil
                }

                // Drop invented text before it reaches the transcript, the
                // summary prompt, or the search index.
                guard let text = filter.clean(raw), !text.isEmpty else { return nil }
                return TranscriptChunk(
                    segmentID: segment.id,
                    source: segment.source,
                    text: text,
                    // Times are segment-relative; shift onto the meeting clock.
                    startTime: segment.startTime + Double(whisperSegment.start),
                    endTime: segment.startTime + Double(whisperSegment.end),
                    isFinal: true,
                    confidence: Double(exp(whisperSegment.avgLogprob))
                )
            }
        }
    }

    private func decodingOptions(for config: TranscriptionConfig, pipe: WhisperKit) -> DecodingOptions {
        var options = DecodingOptions()
        // Forcing the language is the single most important setting in this
        // file. Left to detect, Whisper decides from roughly the first 30
        // seconds; an Indonesian meeting that opens with English small talk gets
        // locked into English for its entire duration.
        options.language = config.language.languageCode
        options.detectLanguage = (config.language == .auto)
        options.wordTimestamps = false
        // Whisper emits control tokens (<|startoftranscript|>, <|id|>,
        // <|transcribe|>, timestamp markers) inline with the text. Left on,
        // they land verbatim in the transcript and corrupt every downstream
        // consumer — the summary prompt, full-text search, the chat context.
        options.skipSpecialTokens = true
        options.chunkingStrategy = .vad
        options.temperature = 0
        options.temperatureFallbackCount = 3

        if let bias = Glossary(terms: config.glossaryTerms.map { GlossaryTerm(term: $0) }).biasPrompt(),
           let tokenizer = pipe.tokenizer {
            options.promptTokens = tokenizer
                .encode(text: " " + bias.trimmingCharacters(in: .whitespaces))
                .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            options.usePrefillPrompt = true
        }
        return options
    }

    private static func isEffectivelyEmpty(_ results: [TranscriptionResult]) -> Bool {
        results.allSatisfy {
            $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

extension WhisperKitEngine {
    /// Load the model ahead of time, at app launch.
    ///
    /// Core ML specialises a model for the specific chip the first time it is
    /// loaded, which measured at several minutes for large-v3 here. Left to
    /// happen lazily, that entire cost lands on the user's first recording —
    /// the one moment they are least able to wait, because a meeting is already
    /// underway. Doing it in the background at launch trades an idle wait for a
    /// blocking one.
    func warmUp(model: String) async {
        do {
            try await prepare(model: model)
        } catch {
            log.warning("Prewarm failed, will retry on first recording: \(error.localizedDescription, privacy: .public)")
        }
    }
}
