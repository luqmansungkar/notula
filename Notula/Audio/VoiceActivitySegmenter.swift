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
        /// How far above the noise floor a frame must sit to *start* speech.
        var speechThresholdMultiplier: Float = 2.0
        /// Once speaking, the bar drops to this fraction of the start threshold.
        /// Without hysteresis, normal dips in volume mid-sentence end the
        /// utterance and chop words in half.
        var releaseRatio: Float = 0.55
        /// Absolute floor, so pure digital silence never registers as speech.
        var absoluteSilenceRMS: Float = 0.0015
        /// How much recent audio the noise-floor estimate considers.
        var noiseWindow: TimeInterval = 10
        /// The noise floor is this percentile of recent frame energy. Tracking
        /// the quiet tail rather than an average is the whole point — see the
        /// note on `recentEnergies`.
        var noiseFloorPercentile: Double = 0.15
        /// The floor is never allowed above this share of the loudest recent
        /// frame, so continuous speech cannot raise it to its own level.
        var noiseFloorMaxShareOfPeak: Float = 0.25
    }

    var configuration: Configuration

    private let source: AudioSource

    private var frameSize: Int { Int(configuration.frameDuration * kTargetSampleRate) }
    private var padSamples: Int { Int(configuration.padding * kTargetSampleRate) }
    private var silenceFramesNeeded: Int {
        max(1, Int(configuration.trailingSilence / configuration.frameDuration))
    }

    /// Recent frame energies, used to estimate the noise floor from the quiet
    /// tail of the distribution.
    ///
    /// An earlier version kept an exponential average updated only on frames
    /// classified as non-speech, which is circular: the classification depends
    /// on the floor. Measured on a real meeting, that produced a death spiral —
    /// speech quieter than the threshold was treated as noise, which pulled the
    /// floor up toward speech level, which raised the threshold, which rejected
    /// more speech. It detected 7 seconds of speech in a 180-second recording
    /// that is almost entirely people talking.
    ///
    /// A percentile over a fixed window has no such feedback: it measures what
    /// the room sounds like when nobody is talking, regardless of how the
    /// current frame is classified.
    private var recentEnergies: [Float] = []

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

        recentEnergies.append(rms)
        let windowFrames = Int(configuration.noiseWindow / configuration.frameDuration)
        if recentEnergies.count > windowFrames {
            recentEnergies.removeFirst(recentEnergies.count - windowFrames)
        }

        let floor = noiseFloorEstimate()
        let attack = max(floor * configuration.speechThresholdMultiplier,
                         configuration.absoluteSilenceRMS)
        // Hysteresis: harder to start speaking than to keep speaking.
        let release = max(attack * configuration.releaseRatio,
                          configuration.absoluteSilenceRMS)
        let isSpeech = rms > (isInSpeech ? release : attack)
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

    /// Noise floor as a low percentile of recent energy.
    ///
    /// Until the window has filled, fall back to the absolute floor rather than
    /// guessing, so the opening seconds of a recording are not misjudged.
    private func noiseFloorEstimate() -> Float {
        guard recentEnergies.count >= 20 else { return configuration.absoluteSilenceRMS }
        let sorted = recentEnergies.sorted()
        let index = min(sorted.count - 1,
                        max(0, Int(Double(sorted.count) * configuration.noiseFloorPercentile)))
        let percentile = sorted[index]

        // Cap the floor well below the loudest recent audio. If the window
        // happens to contain no quiet frames — someone talking without pause,
        // or a constant tone — the percentile *is* the speech, and an uncapped
        // floor would rise to meet it and silence the detector. The cap makes
        // the estimate degrade to "a fraction of the loudest thing here", which
        // still separates speech from background.
        let ceiling = (recentEnergies.max() ?? percentile) * configuration.noiseFloorMaxShareOfPeak
        return min(percentile, ceiling)
    }

    private static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sumSquares = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return (sumSquares / Float(samples.count)).squareRoot()
    }
}
