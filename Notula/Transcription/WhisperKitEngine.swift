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
    private var pipe: WhisperKit?
    private var loadedModel: String?

    /// Progress of the one-time model download, for the UI.
    private(set) var isLoading = false

    /// Load the model. Weights are fetched from HuggingFace on first use and
    /// cached, which is why they are never bundled — it keeps the .app tiny.
    func prepare(model: String? = nil) async throws {
        let wanted = model ?? WhisperModels.default
        if pipe != nil, loadedModel == wanted { return }

        isLoading = true
        defer { isLoading = false }

        let config = WhisperKitConfig(model: wanted, prewarm: true, load: true, download: true)
        pipe = try await WhisperKit(config)
        loadedModel = wanted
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

        return results.flatMap { result in
            result.segments.compactMap { whisperSegment -> TranscriptChunk? in
                let text = whisperSegment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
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
