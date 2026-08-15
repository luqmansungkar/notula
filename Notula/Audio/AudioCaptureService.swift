import AVFoundation
import Foundation
import OSLog

/// Runs both capture paths for a meeting and emits tagged speech segments.
///
/// The mic and system-audio streams are deliberately kept apart end to end. That
/// single decision gives exact two-party attribution ("me" vs "them") with no
/// diarization at all, and means diarization is only ever needed to separate
/// multiple remote speakers within the system stream.
///
/// Both paths share one meeting clock so their segments interleave correctly on
/// a single timeline.
actor AudioCaptureService {
    private let log = Logger(subsystem: "dev.luqman.Notula", category: "Capture")

    private let tap = ProcessTapRecorder()
    private let mic = MicRecorder()

    private var tapSegmenter = VoiceActivitySegmenter(source: .them)
    private var micSegmenter = VoiceActivitySegmenter(source: .me)

    private var tapWriter: WAVWriter?
    private var micWriter: WAVWriter?

    private var continuation: AsyncStream<SpeechSegment>.Continuation?
    private var isCapturing = false

    struct Options: Sendable {
        /// Where to archive the raw audio. Also the M1 listening gate.
        var audioDirectory: URL?
        var captureMicrophone: Bool = true
        var captureSystemAudio: Bool = true
    }

    /// Begin capturing. The returned stream yields segments from both sources
    /// until `stop()` is called.
    func start(options: Options) throws -> AsyncStream<SpeechSegment> {
        guard !isCapturing else {
            throw CoreAudioError.osStatus("Capture already running", -1)
        }

        let (stream, continuation) = AsyncStream<SpeechSegment>.makeStream(
            // Audio must never be dropped, so the buffer is unbounded. Back
            // pressure here would mean losing speech.
            bufferingPolicy: .unbounded
        )
        self.continuation = continuation

        if let directory = options.audioDirectory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            tapWriter = try WAVWriter(url: directory.appending(path: "system.wav"))
            micWriter = try WAVWriter(url: directory.appending(path: "mic.wav"))
        }

        // The recorders resample on the audio thread and hand over value
        // types, so crossing into the actor here is safe and cheap.
        if options.captureSystemAudio {
            try tap.start { [weak self] samples in
                guard let self else { return }
                Task { await self.handle(samples, from: .them) }
            }
        }

        if options.captureMicrophone {
            try mic.start { [weak self] samples in
                guard let self else { return }
                Task { await self.handle(samples, from: .me) }
            }
        }

        isCapturing = true
        return stream
    }

    func stop() async {
        guard isCapturing else { return }
        isCapturing = false

        try? tap.stop()
        mic.stop()

        // Flush any utterance still in progress when the user hit stop.
        if let tail = tapSegmenter.finish() { continuation?.yield(tail) }
        if let tail = micSegmenter.finish() { continuation?.yield(tail) }

        try? tapWriter?.close()
        try? micWriter?.close()
        tapWriter = nil
        micWriter = nil

        continuation?.finish()
        continuation = nil
    }

    // MARK: - Per-buffer handling

    /// Archive the audio, then run it through that source's segmenter.
    ///
    /// The two sources have independent segmenters so an utterance from one side
    /// is never split or merged by silence on the other.
    private func handle(_ samples: [Float], from source: AudioSource) {
        switch source {
        case .them:
            try? tapWriter?.append(samples)
            for segment in tapSegmenter.append(samples) {
                continuation?.yield(segment)
            }
        case .me:
            try? micWriter?.append(samples)
            for segment in micSegmenter.append(samples) {
                continuation?.yield(segment)
            }
        }
    }
}
