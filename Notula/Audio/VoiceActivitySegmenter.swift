import Foundation

/// Splits a continuous 16 kHz mono stream into utterance-sized `SpeechSegment`s.
///
/// Segmentation matters for more than tidiness: it is what lets a local Whisper
/// model produce text within seconds instead of at the end of the meeting, which
/// is in turn what makes mid-meeting Q&A possible at all.
///
/// The detector is energy-based (RMS against an adaptive noise floor) rather than
/// a neural VAD. That is a deliberate trade: it costs microseconds per frame and
/// leaves the ANE free for transcription. Whisper is robust to a little leading
/// and trailing silence, so occasional over-capture is harmless — whereas
/// clipping a word is not, hence the padding below.
///
/// Audio is accumulated into the utterance being built rather than into one long
/// shared buffer addressed by absolute sample indices. An earlier version did the
/// latter and silently dropped whole utterances: once buffer compaction advanced
/// past an utterance's start index, the slice bounds went negative and the
/// segment was discarded without a trace. Owning only the current utterance
/// makes that class of bug impossible.
struct VoiceActivitySegmenter {
    struct Configuration {
        /// Analysis frame length. 30 ms is the usual VAD granularity.
        var frameDuration: TimeInterval = 0.03
        /// Silence needed before an utterance is considered finished.
        var trailingSilence: TimeInterval = 0.6
        /// Audio kept either side of detected speech so nothing is clipped.
        var padding: TimeInterval = 0.2
        /// Utterances longer than this are cut regardless of silence, so a
        /// monologue still yields incremental text.
        var maxSegmentDuration: TimeInterval = 25
        /// Shorter runs of speech are treated as noise (a cough, a keystroke).
        var minSegmentDuration: TimeInterval = 0.35
        /// How far above the running noise floor a frame must sit to count as
        /// speech. Multiplicative so it adapts to both quiet and loud rooms.
        var speechThresholdMultiplier: Float = 3.0
        /// Absolute floor, so pure digital silence never registers as speech.
        var absoluteSilenceRMS: Float = 0.0015
    }

    var configuration: Configuration

    private let source: AudioSource

    private var frameSize: Int { Int(configuration.frameDuration * kTargetSampleRate) }
    private var padSamples: Int { Int(configuration.padding * kTargetSampleRate) }
    private var silenceFramesNeeded: Int {
        max(1, Int(configuration.trailingSilence / configuration.frameDuration))
    }

    /// Rolling estimate of background noise, adapted only on non-speech frames.
    private var noiseFloor: Float = 0.01

    /// Samples not yet forming a whole analysis frame.
    private var leftover: [Float] = []
    /// Recent audio kept while idle, prepended to the next utterance as padding.
    private var preroll: [Float] = []
    /// The utterance being accumulated, including its leading padding.
    private var current: [Float] = []
    /// Silence seen since the last speech frame. Either becomes an internal
    /// pause (speech resumes) or trailing padding (the utterance ends).
    private var pendingSilence: [Float] = []

    private var isInSpeech = false
    private var silentFrameRun = 0

    /// Absolute count of samples consumed, for meeting-clock timestamps.
    private var position = 0
    /// Absolute index of the first sample of `current`.
    private var currentStart = 0
    /// Total speech-only samples in the current utterance, used for the
    /// minimum-duration test so padding cannot promote a transient.
    private var speechSamples = 0

    init(source: AudioSource, configuration: Configuration = Configuration()) {
        self.source = source
        self.configuration = configuration
    }

    /// Feed newly captured samples; get back any utterances that just completed.
    mutating func append(_ samples: [Float]) -> [SpeechSegment] {
        leftover.append(contentsOf: samples)
        var completed: [SpeechSegment] = []

        while leftover.count >= frameSize {
            let frame = Array(leftover.prefix(frameSize))
            leftover.removeFirst(frameSize)
            if let segment = process(frame) {
                completed.append(segment)
            }
        }
        return completed
    }

    /// Flush any utterance in progress. Call when recording stops.
    mutating func finish() -> SpeechSegment? {
        guard isInSpeech else { return nil }
        return endUtterance()
    }

    // MARK: - Frame handling

    private mutating func process(_ frame: [Float]) -> SpeechSegment? {
        let rms = Self.rms(frame)
        let threshold = max(
            noiseFloor * configuration.speechThresholdMultiplier,
            configuration.absoluteSilenceRMS
        )
        let isSpeech = rms > threshold
        defer { position += frameSize }

        if isSpeech {
            silentFrameRun = 0
            if !isInSpeech {
                // Open a new utterance, back-padded with recent idle audio.
                isInSpeech = true
                current = preroll
                currentStart = position - preroll.count
                speechSamples = 0
                preroll.removeAll(keepingCapacity: true)
            } else {
                // A pause inside an utterance: keep it, it is part of the speech.
                current.append(contentsOf: pendingSilence)
            }
            pendingSilence.removeAll(keepingCapacity: true)
            current.append(contentsOf: frame)
            speechSamples += frameSize

            // Force a cut on very long utterances so text keeps flowing.
            if Double(speechSamples) / kTargetSampleRate >= configuration.maxSegmentDuration {
                let segment = endUtterance(continuing: true)
                return segment
            }
            return nil
        }

        // Adapt the noise floor only while quiet, so a long utterance cannot
        // drag the threshold up and cut itself off.
        noiseFloor = noiseFloor * 0.95 + rms * 0.05

        guard isInSpeech else {
            preroll.append(contentsOf: frame)
            if preroll.count > padSamples {
                preroll.removeFirst(preroll.count - padSamples)
            }
            return nil
        }

        silentFrameRun += 1
        pendingSilence.append(contentsOf: frame)
        guard silentFrameRun >= silenceFramesNeeded else { return nil }
        return endUtterance()
    }

    /// Close the current utterance and emit it, if it is long enough to be real.
    ///
    /// - Parameter continuing: true when cutting a still-ongoing monologue, in
    ///   which case a fresh utterance is opened immediately rather than
    ///   returning to idle.
    private mutating func endUtterance(continuing: Bool = false) -> SpeechSegment? {
        // Trailing padding, capped — the rest of the silence is dropped rather
        // than shipped to the transcriber as dead air.
        let trailing = Array(pendingSilence.prefix(padSamples))
        let samples = current + trailing

        let startTime = Double(currentStart) / kTargetSampleRate
        let endTime = startTime + Double(samples.count) / kTargetSampleRate
        let longEnough = Double(speechSamples) / kTargetSampleRate >= configuration.minSegmentDuration

        // Keep the tail as the next utterance's leading padding.
        let carry = Array((current + pendingSilence).suffix(padSamples))

        if continuing {
            current = carry
            currentStart = position + frameSize - carry.count
            speechSamples = 0
            pendingSilence.removeAll(keepingCapacity: true)
            silentFrameRun = 0
        } else {
            isInSpeech = false
            current.removeAll(keepingCapacity: true)
            pendingSilence.removeAll(keepingCapacity: true)
            silentFrameRun = 0
            speechSamples = 0
            preroll = carry
        }

        guard longEnough, !samples.isEmpty else { return nil }
        return SpeechSegment(
            source: source,
            samples: samples,
            startTime: startTime,
            endTime: endTime
        )
    }

    private static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sumSquares = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return (sumSquares / Float(samples.count)).squareRoot()
    }
}
