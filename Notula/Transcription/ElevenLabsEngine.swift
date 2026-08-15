import Foundation
import OSLog

/// Streaming transcription via ElevenLabs Scribe v2 Realtime.
///
/// The most accurate option for this app's primary requirement: ElevenLabs rates
/// Indonesian "Excellent" (≤5% WER, 3.1% on FLEURS) against roughly 10–13% for
/// local Whisper large-v3 zero-shot. Opt-in rather than default, because the
/// audio leaves the machine — which is the trade the user makes knowingly.
actor ElevenLabsEngine: TranscriptionEngine {
    nonisolated let id = "elevenlabs"
    nonisolated let displayName = "ElevenLabs Scribe v2"
    nonisolated let requiresNetwork = true
    nonisolated let supportsLiveTranscript = true
    nonisolated let estimatedCostPerHourUSD: Decimal = 0.40

    private let log = Logger(subsystem: "dev.luqman.Notula", category: "ElevenLabs")
    private let apiKey: String
    private let session: URLSession

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.session = session
    }

    nonisolated func transcribe(
        segments: AsyncStream<SpeechSegment>,
        config: TranscriptionConfig
    ) -> AsyncThrowingStream<TranscriptChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    let router = SourceRouter()
                    group.addTask { await router.pump(segments) }
                    for source in AudioSource.allCases {
                        group.addTask {
                            await self.runSocket(
                                source: source,
                                stream: await router.stream(for: source),
                                config: config,
                                continuation: continuation
                            )
                        }
                    }
                    await group.waitForAll()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runSocket(
        source: AudioSource,
        stream: AsyncStream<SpeechSegment>,
        config: TranscriptionConfig,
        continuation: AsyncThrowingStream<TranscriptChunk, Error>.Continuation
    ) async {
        var components = URLComponents(string: "wss://api.elevenlabs.io/v1/speech-to-text/realtime")!
        var query = [
            URLQueryItem(name: "model_id", value: config.model ?? "scribe_v2_realtime"),
            URLQueryItem(name: "sample_rate", value: String(Int(kTargetSampleRate))),
            URLQueryItem(name: "encoding", value: "pcm_s16le"),
        ]
        if let code = config.language.languageCode {
            // Scribe uses ISO 639-3; Indonesian is "ind".
            query.append(URLQueryItem(name: "language_code", value: Self.iso639_3(code)))
        }
        components.queryItems = query

        var request = URLRequest(url: components.url!)
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        let socket = session.webSocketTask(with: request)
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }

        let offsets = TimelineMap()

        let sender = Task {
            for await segment in stream {
                await offsets.record(segment)
                let pcm = DeepgramEngine.toPCM16(segment.samples)
                let payload: [String: Any] = ["audio": pcm.base64EncodedString()]
                if let data = try? JSONSerialization.data(withJSONObject: payload),
                   let text = String(data: data, encoding: .utf8) {
                    try? await socket.send(.string(text))
                }
            }
            try? await socket.send(.string(#"{"type":"commit"}"#))
        }
        defer { sender.cancel() }

        while !Task.isCancelled {
            do {
                let message = try await socket.receive()
                guard case let .string(text) = message,
                      let data = text.data(using: .utf8) else { continue }
                if let chunk = await Self.decode(data, source: source, offsets: offsets) {
                    continuation.yield(chunk)
                }
            } catch {
                break
            }
        }
    }

    private static func decode(
        _ data: Data,
        source: AudioSource,
        offsets: TimelineMap
    ) async -> TranscriptChunk? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let type = root["type"] as? String
        guard type == "transcript" || type == "partial_transcript" || root["text"] != nil else {
            return nil
        }
        guard let text = root["text"] as? String,
              !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }

        let isFinal = type != "partial_transcript"
        let start = (root["start"] as? Double) ?? (root["audio_start"] as? Double) ?? 0
        let end = (root["end"] as? Double) ?? (root["audio_end"] as? Double) ?? start
        let base = await offsets.meetingTime(forSocketTime: start)
        // Scribe can label speakers itself; prefer that over our diarization.
        let speaker = (root["speaker_id"] as? String).map { "Speaker \($0)" }

        return TranscriptChunk(
            segmentID: UUID(),
            source: source,
            text: text,
            speaker: source == .them ? speaker : nil,
            startTime: base,
            endTime: base + max(0, end - start),
            isFinal: isFinal,
            confidence: root["confidence"] as? Double
        )
    }

    /// Scribe expects ISO 639-3 where the rest of the app uses 639-1.
    static func iso639_3(_ code: String) -> String {
        switch code {
        case "id": "ind"
        case "en": "eng"
        default: code
        }
    }
}
