import Foundation

/// Which side of the conversation a piece of audio came from.
///
/// The two capture paths are kept separate all the way through the pipeline so
/// that two-party speaker attribution is free and exact — no diarization needed
/// to tell "me" from "them". Diarization is only ever used to split multiple
/// remote speakers *within* `.them`.
enum AudioSource: String, Codable, Sendable, CaseIterable {
    /// Microphone — the local user.
    case me
    /// System audio output — everyone on the far end.
    case them
}

/// The sample rate everything is normalised to before transcription.
///
/// Whisper and every cloud STT provider we target operate at 16 kHz. Capturing
/// or transmitting higher rates buys nothing for speech and costs bandwidth,
/// memory and battery.
let kTargetSampleRate: Double = 16_000

/// A voice-active span of mono 16 kHz audio, tagged with its origin.
///
/// This is the unit handed to a `TranscriptionEngine`. Timestamps are relative
/// to the start of the meeting, not to the audio file, so segments from the two
/// capture paths share one timeline.
struct SpeechSegment: Sendable {
    let id: UUID
    let source: AudioSource
    /// Mono PCM at `kTargetSampleRate`, normalised to [-1, 1].
    let samples: [Float]
    /// Seconds since meeting start.
    let startTime: TimeInterval
    let endTime: TimeInterval

    var duration: TimeInterval { endTime - startTime }

    init(
        id: UUID = UUID(),
        source: AudioSource,
        samples: [Float],
        startTime: TimeInterval,
        endTime: TimeInterval
    ) {
        self.id = id
        self.source = source
        self.samples = samples
        self.startTime = startTime
        self.endTime = endTime
    }
}
