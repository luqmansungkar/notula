import Foundation

/// Transcribes a finished recording as a single piece, from the WAVs on disk.
///
/// Extracted from `MeetingSession` because it needs to run in two situations,
/// not one: automatically when a meeting ends, and again later when the user
/// asks for a retry. The second case has no session, no capture chain and no
/// live transcript — only a meeting ID and the audio still sitting in
/// Application Support. Keeping one implementation means a retry produces
/// exactly what the automatic pass would have.
enum FinalPassRunner {
    enum Failure: LocalizedError {
        case unsupported(String)
        case noAudio
        case producedNothing(String)

        var errorDescription: String? {
            switch self {
            case let .unsupported(name):
                "\(name) cannot re-transcribe a finished recording. Pick WhisperKit or ElevenLabs Scribe instead."
            case .noAudio:
                "The recording for this meeting is no longer on disk, so it cannot be transcribed again."
            case let .producedNothing(name):
                "\(name) returned an empty transcript for this recording."
            }
        }
    }

    /// The two streams the recorder writes, kept separate end to end so "me"
    /// and "them" stay exact without diarization.
    static func audioFiles(in directory: URL) -> [(source: AudioSource, url: URL)] {
        let candidates: [(source: AudioSource, url: URL)] = [
            (.them, directory.appending(path: "system.wav")),
            (.me, directory.appending(path: "mic.wav")),
        ]
        return candidates.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    /// Re-transcribe a meeting's audio and apply glossary corrections.
    ///
    /// Transient network failures are retried here rather than surfaced, since
    /// the caller's only sensible response would be to try again anyway.
    static func run(
        engine: any TranscriptionEngine,
        audioDirectory: URL,
        config: TranscriptionConfig,
        glossary: Glossary
    ) async throws -> [TranscriptChunk] {
        guard engine.supportsFinalPass else { throw Failure.unsupported(engine.displayName) }

        let files = audioFiles(in: audioDirectory)
        guard !files.isEmpty else { throw Failure.noAudio }

        let refined = try await RetryPolicy.run(label: "final pass (\(engine.id))") {
            try await engine.finalPass(audioFiles: files, config: config)
        }
        // An empty result is a failure, not an answer: replacing a transcript
        // with nothing would destroy the live one for no gain.
        guard !refined.isEmpty else { throw Failure.producedNothing(engine.displayName) }

        return refined.map { chunk in
            var corrected = chunk
            corrected.text = glossary.correct(chunk.text)
            return corrected
        }
    }
}

extension Meeting {
    /// Whether the original recording is still available to transcribe again.
    ///
    /// Audio is removed only when the meeting is deleted, but a user who
    /// cleared the folder by hand should see the option disabled rather than
    /// be handed an error after waiting.
    var hasStoredAudio: Bool {
        !FinalPassRunner.audioFiles(in: AppSettings.audioDirectory(for: id)).isEmpty
    }
}
