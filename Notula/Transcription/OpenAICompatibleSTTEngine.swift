import Foundation

/// Batch transcription against any OpenAI-compatible `/v1/audio/transcriptions`
/// endpoint — OpenAI itself, Groq's Whisper, or a self-hosted whisper server.
///
/// The one engine that cannot support mid-meeting Q&A: it returns nothing until
/// the audio is uploaded, so there is no live transcript to ask questions about.
/// `supportsLiveTranscript` is false and the chat panel disables itself
/// accordingly rather than appearing broken.
actor OpenAICompatibleSTTEngine: TranscriptionEngine {
    nonisolated let id = "openai-compatible"
    nonisolated let displayName = "OpenAI-compatible (batch)"
    nonisolated let requiresNetwork = true
    nonisolated let supportsLiveTranscript = false
    nonisolated let estimatedCostPerHourUSD: Decimal = 0.36

    private let baseURL: URL
    private let apiKey: String
    private let session: URLSession

    init(baseURL: URL, apiKey: String, session: URLSession = .shared) {
        self.baseURL = baseURL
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
                        if let chunk = try await self.upload(segment, config: config) {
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

    private func upload(_ segment: SpeechSegment, config: TranscriptionConfig) async throws -> TranscriptChunk? {
        let boundary = "notula-\(UUID().uuidString)"
        var request = URLRequest(url: baseURL.appending(path: "audio/transcriptions"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        field("model", config.model ?? "whisper-1")
        if let code = config.language.languageCode { field("language", code) }
        if !config.glossaryTerms.isEmpty {
            // Whisper's `prompt` biases decoding toward these spellings.
            field("prompt", config.glossaryTerms.prefix(40).joined(separator: ", "))
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(Self.wavData(segment.samples))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw LLMError.http(code, String(data: data, encoding: .utf8) ?? "")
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
            startTime: segment.startTime,
            endTime: segment.endTime,
            isFinal: true
        )
    }

    /// A complete in-memory WAV, since this endpoint takes a file rather than a stream.
    static func wavData(_ samples: [Float]) -> Data {
        let pcm = DeepgramEngine.toPCM16(samples)
        var data = Data()
        func str(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let rate = UInt32(kTargetSampleRate)

        str("RIFF"); u32(UInt32(36 + pcm.count)); str("WAVE")
        str("fmt "); u32(16); u16(1); u16(1)
        u32(rate); u32(rate * 2); u16(2); u16(16)
        str("data"); u32(UInt32(pcm.count))
        data.append(pcm)
        return data
    }
}
