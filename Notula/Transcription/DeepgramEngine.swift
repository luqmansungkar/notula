import Foundation
import OSLog

/// Streaming transcription via Deepgram Nova-3.
///
/// The cheapest and lowest-latency cloud option (~$0.35/hr multilingual
/// streaming, 200–300 ms). Indonesian arrived in Nova-3's multilingual model.
actor DeepgramEngine: TranscriptionEngine {
    nonisolated let id = "deepgram"
    nonisolated let displayName = "Deepgram Nova-3"
    nonisolated let requiresNetwork = true
    nonisolated let supportsLiveTranscript = true
    nonisolated let estimatedCostPerHourUSD: Decimal = 0.35

    private let log = Logger(subsystem: "dev.luqman.Notula", category: "Deepgram")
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
            // One socket per source keeps "me" and "them" cleanly separated,
            // exactly as the local path does.
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    let routers = SourceRouter()
                    group.addTask { await routers.pump(segments) }
                    for source in AudioSource.allCases {
                        group.addTask {
                            await self.runSocket(
                                source: source,
                                stream: await routers.stream(for: source),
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
        var components = URLComponents(string: "wss://api.deepgram.com/v1/listen")!
        var query = [
            URLQueryItem(name: "model", value: config.model ?? "nova-3"),
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: String(Int(kTargetSampleRate))),
            URLQueryItem(name: "channels", value: "1"),
            URLQueryItem(name: "punctuate", value: "true"),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "interim_results", value: "true"),
        ]
        // Nova-3 needs the multilingual model to reach Indonesian at all.
        if let code = config.language.languageCode {
            query.append(URLQueryItem(name: "language", value: code))
        } else {
            query.append(URLQueryItem(name: "language", value: "multi"))
        }
        if !config.glossaryTerms.isEmpty {
            // Deepgram's own term-boosting; complements our post-correction pass.
            for term in config.glossaryTerms.prefix(100) {
                query.append(URLQueryItem(name: "keyterm", value: term))
            }
        }
        components.queryItems = query

        var request = URLRequest(url: components.url!)
        request.setValue("Token \(apiKey)", forHTTPHeaderField: "Authorization")
        let socket = session.webSocketTask(with: request)
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }

        // Track each segment's offset so Deepgram's socket-relative times can be
        // mapped back onto the meeting clock.
        let offsets = TimelineMap()

        let sender = Task {
            for await segment in stream {
                await offsets.record(segment)
                let pcm = Self.toPCM16(segment.samples)
                try? await socket.send(.data(pcm))
            }
            // Tell Deepgram to flush and close cleanly.
            try? await socket.send(.string(#"{"type":"CloseStream"}"#))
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
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let channel = root["channel"] as? [String: Any],
            let alternatives = channel["alternatives"] as? [[String: Any]],
            let first = alternatives.first,
            let text = first["transcript"] as? String,
            !text.trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }

        let isFinal = (root["is_final"] as? Bool) ?? false
        let start = (root["start"] as? Double) ?? 0
        let duration = (root["duration"] as? Double) ?? 0
        let confidence = first["confidence"] as? Double
        let base = await offsets.meetingTime(forSocketTime: start)

        return TranscriptChunk(
            segmentID: UUID(),
            source: source,
            text: text,
            startTime: base,
            endTime: base + duration,
            isFinal: isFinal,
            confidence: confidence
        )
    }

    static func toPCM16(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let value = Int16(max(-1, min(1, sample)) * 32767)
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }
}

/// Splits one mixed segment stream into a per-source stream.
///
/// Shared by the cloud engines, which need one socket per source to preserve the
/// "me" vs "them" split that the local path gets for free.
actor SourceRouter {
    private var continuations: [AudioSource: AsyncStream<SpeechSegment>.Continuation] = [:]
    private var streams: [AudioSource: AsyncStream<SpeechSegment>] = [:]

    func stream(for source: AudioSource) -> AsyncStream<SpeechSegment> {
        if let existing = streams[source] { return existing }
        let (stream, continuation) = AsyncStream<SpeechSegment>.makeStream(bufferingPolicy: .unbounded)
        streams[source] = stream
        continuations[source] = continuation
        return stream
    }

    func pump(_ segments: AsyncStream<SpeechSegment>) async {
        for await segment in segments {
            _ = stream(for: segment.source)
            continuations[segment.source]?.yield(segment)
        }
        for continuation in continuations.values { continuation.finish() }
    }
}

/// Maps a provider's socket-relative timestamps back onto the meeting clock.
///
/// Necessary because we send discrete voice-active segments rather than a
/// continuous stream, so the provider's clock drifts from the meeting's by the
/// total duration of the silence we skipped.
actor TimelineMap {
    private var sentDuration: TimeInterval = 0
    private var marks: [(socketTime: TimeInterval, meetingTime: TimeInterval)] = []

    func record(_ segment: SpeechSegment) {
        marks.append((sentDuration, segment.startTime))
        sentDuration += segment.duration
    }

    func meetingTime(forSocketTime socketTime: TimeInterval) -> TimeInterval {
        guard let mark = marks.last(where: { $0.socketTime <= socketTime }) else {
            return socketTime
        }
        return mark.meetingTime + (socketTime - mark.socketTime)
    }
}
