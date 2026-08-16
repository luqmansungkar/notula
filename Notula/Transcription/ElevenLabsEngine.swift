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

        Self.applyCommonFields(config: config, diarize: segment.source == .them, field: field)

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

    /// Options shared by the live and final passes.
    static func applyCommonFields(
        config: TranscriptionConfig,
        diarize: Bool,
        field: (String, String) -> Void
    ) {
        field("model_id", config.model ?? "scribe_v2")
        if let code = config.language.languageCode {
            // Scribe expects ISO 639-3 where the rest of the app uses 639-1.
            field("language_code", iso639_3(code))
        }

        // Deterministic decoding. Meeting minutes should not change wording
        // between runs over the same audio.
        field("temperature", "0.0")
        field("seed", "42")

        // Audio-event tags like "(laughter)" and "(footsteps)" are noise in a
        // meeting transcript, and they flow straight into the summary prompt.
        field("tag_audio_events", "false")

        // Bias toward the user's own vocabulary. This is the single most
        // effective setting for Indonesian meetings: product names, colleagues
        // and internal jargon are what transcription actually gets wrong, and
        // the surrounding sentence is usually fine.
        for term in config.glossaryTerms.prefix(100) {
            field("keyterms", term)
        }

        // Only the far-end stream can contain more than one person; the
        // microphone is by construction a single speaker.
        if diarize {
            field("diarize", "true")
        }
    }

    static func iso639_3(_ code: String) -> String {
        switch code {
        case "id": "ind"
        case "en": "eng"
        default: code
        }
    }
}

extension ElevenLabsEngine {
    nonisolated var supportsFinalPass: Bool { true }

    /// Re-transcribe the complete recording once it has stopped.
    ///
    /// Worth the second call because whole-file context measurably improves the
    /// result: given three minutes at once rather than in utterances, Scribe
    /// kept a product name spelled consistently and resolved words that came
    /// back garbled when the same audio was sent in pieces. The live transcript
    /// exists so the meeting feels responsive; this is the version that gets
    /// stored and summarised.
    func finalPass(
        audioFiles: [(source: AudioSource, url: URL)],
        config: TranscriptionConfig
    ) async throws -> [TranscriptChunk] {
        var chunks: [TranscriptChunk] = []

        for entry in audioFiles {
            let attributes = try? FileManager.default.attributesOfItem(atPath: entry.url.path)
            let size = (attributes?[.size] as? Int) ?? 0
            // A header-only WAV means that side never produced audio — a
            // microphone-only meeting, or nobody on the far end.
            guard size > 1024 else { continue }

            do {
                chunks += try await transcribeWholeFile(entry.url, source: entry.source, config: config)
            } catch {
                // A failed final pass must not cost the user their meeting: the
                // live transcript is already saved and remains the fallback.
                log.error("Final pass failed for \(entry.url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
                throw error
            }
        }
        return chunks.sorted { $0.startTime < $1.startTime }
    }

    private func transcribeWholeFile(
        _ url: URL,
        source: AudioSource,
        config: TranscriptionConfig
    ) async throws -> [TranscriptChunk] {
        let boundary = "notula-final-\(UUID().uuidString)"
        var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        // A long meeting is a large upload and a longer transcription.
        request.timeoutInterval = 900

        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        Self.applyCommonFields(config: config, diarize: source == .them, field: field)

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"meeting.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(try Data(contentsOf: url))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw LLMError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.malformedResponse
        }
        return Self.chunks(from: root, source: source)
    }

    /// Split a whole-file response into per-speaker, per-sentence chunks.
    ///
    /// Word-level output is regrouped rather than kept as one wall of text, so
    /// the transcript stays readable and the timeline stays useful for jumping
    /// to a moment in the recording.
    static func chunks(from root: [String: Any], source: AudioSource) -> [TranscriptChunk] {
        guard let words = root["words"] as? [[String: Any]], !words.isEmpty else {
            guard let text = (root["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return [] }
            return [TranscriptChunk(
                segmentID: UUID(), source: source, text: text,
                startTime: 0, endTime: 0, isFinal: true
            )]
        }

        var chunks: [TranscriptChunk] = []
        var current = ""
        var speaker: String?
        var start: Double?
        var end: Double = 0

        func flush() {
            let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let startTime = start else { current = ""; return }
            chunks.append(TranscriptChunk(
                segmentID: UUID(),
                source: source,
                text: text,
                speaker: source == .them ? speaker.map(Self.speakerLabel) : nil,
                startTime: startTime,
                endTime: end,
                isFinal: true
            ))
            current = ""
            start = nil
        }

        for word in words {
            let type = word["type"] as? String ?? "word"
            let text = word["text"] as? String ?? ""
            let wordSpeaker = word["speaker_id"] as? String

            // A change of speaker always ends the chunk.
            if type == "word", let wordSpeaker, wordSpeaker != speaker {
                flush()
                speaker = wordSpeaker
            }
            if start == nil, let s = word["start"] as? Double { start = s }
            if let e = word["end"] as? Double { end = e }
            current += text

            // Break on sentence end so chunks stay readable.
            if type == "word", text.hasSuffix(".") || text.hasSuffix("?") || text.hasSuffix("!") {
                flush()
            }
        }
        flush()
        return chunks
    }

    static func speakerLabel(_ id: String) -> String {
        let number = id.replacingOccurrences(of: "speaker_", with: "")
        return "Speaker \((Int(number) ?? 0) + 1)"
    }
}
