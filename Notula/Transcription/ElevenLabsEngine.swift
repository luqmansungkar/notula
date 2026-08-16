import Foundation
import OSLog

/// Transcription via ElevenLabs Scribe v2.
///
/// The most accurate option for this app's primary requirement, by a wide margin
/// measured on real Indonesian meeting audio. Against Whisper large-v3 on the
/// same three minutes it kept the brand name consistent, recovered "maskot"
/// where Whisper produced "si mas kok", read "di Filipina beda" where Whisper
/// produced "di berita beda", hallucinated nothing, and returned in 12 seconds
/// against 100.
///
/// It posts each voice-active segment to the batch endpoint rather than holding
/// a realtime WebSocket. That is a deliberate simplification: at roughly 15x
/// realtime, a 10-second utterance comes back in under a second, which is
/// comfortably inside what mid-meeting Q&A needs, and it avoids depending on a
/// streaming protocol for a latency budget that does not require one.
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
                do {
                    for await segment in segments {
                        if Task.isCancelled { break }
                        if let chunk = try await self.transcribeOne(segment, config: config) {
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
    ) async throws -> TranscriptChunk? {
        let boundary = "notula-\(UUID().uuidString)"
        var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60

        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        field("model_id", config.model ?? "scribe_v2")
        if let code = config.language.languageCode {
            // Scribe expects ISO 639-3 where the rest of the app uses 639-1.
            field("language_code", Self.iso639_3(code))
        }
        // Only the far-end stream can contain more than one person; the
        // microphone is always the local user.
        if segment.source == .them {
            field("diarize", "true")
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(OpenAICompatibleSTTEngine.wavData(segment.samples))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LLMError.malformedResponse }
        guard (200..<300).contains(http.statusCode) else {
            let detail = String(data: data, encoding: .utf8) ?? ""
            log.error("Scribe returned \(http.statusCode, privacy: .public): \(detail, privacy: .public)")
            throw LLMError.http(http.statusCode, detail)
        }

        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let text = (root["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        else { return nil }

        return TranscriptChunk(
            segmentID: segment.id,
            source: segment.source,
            text: text,
            speaker: Self.dominantSpeaker(root, source: segment.source),
            startTime: segment.startTime,
            endTime: segment.endTime,
            isFinal: true,
            confidence: root["language_probability"] as? Double
        )
    }

    /// The speaker who said most of this segment.
    ///
    /// Scribe labels individual words; a whole utterance almost always belongs
    /// to one person, so the majority label is the useful summary.
    private static func dominantSpeaker(_ root: [String: Any], source: AudioSource) -> String? {
        guard source == .them, let words = root["words"] as? [[String: Any]] else { return nil }
        var tally: [String: Int] = [:]
        for word in words {
            guard word["type"] as? String == "word",
                  let speaker = word["speaker_id"] as? String else { continue }
            tally[speaker, default: 0] += 1
        }
        guard let best = tally.max(by: { $0.value < $1.value })?.key else { return nil }
        // "speaker_0" reads badly in a transcript.
        let number = best.replacingOccurrences(of: "speaker_", with: "")
        return "Speaker \((Int(number) ?? 0) + 1)"
    }

    static func iso639_3(_ code: String) -> String {
        switch code {
        case "id": "ind"
        case "en": "eng"
        default: code
        }
    }
}
