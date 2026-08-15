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
        /// Shorter runs of "speech" are treated as noise (a cough, a keystroke).
        var minSegmentDuration: TimeInterval = 0.35
        /// How far above the running noise floor a frame must sit to count as
        /// speech. Multiplicative so it adapts to both quiet and loud rooms.
        var speechThresholdMultiplier: Float = 3.0
        /// Absolute floor, so pure digital silence never registers as speech.
        var absoluteSilenceRMS: Float = 0.0015
    }

    var configuration = Configuration()

    private var frameSize: Int { Int(configuration.frameDuration * kTargetSampleRate) }

    /// Rolling estimate of background noise, adapted only on non-speech frames.
    private var noiseFloor: Float = 0.01
    private var buffer: [Float] = []
    /// Sample index, since meeting start, of `buffer[0]`.
    private var bufferStartSample: Int = 0
    private var totalSamplesSeen: Int = 0

    private var isInSpeech = false
    private var speechStartSample: Int?
    /// End of the most recent frame that actually contained speech. Distinct
    /// from where the silence run finishes, which is `trailingSilence` later.
    private var lastSpeechEndSample: Int?
    private var silentFrameRun = 0

    private let source: AudioSource

    init(source: AudioSource, configuration: Configuration = Configuration()) {
        self.source = source
        self.configuration = configuration
    }

    /// Feed newly captured samples; get back any segments that just completed.
    mutating func append(_ samples: [Float]) -> [SpeechSegment] {
        buffer.append(contentsOf: samples)
        totalSamplesSeen += samples.count

        var completed: [SpeechSegment] = []
        let silenceFramesNeeded = Int(configuration.trailingSilence / configuration.frameDuration)

        while availableFrames >= 1 {
            let frameStart = consumedFrames * frameSize
            let frame = buffer[frameStart..<(frameStart + frameSize)]
            let rms = Self.rms(frame)
            let isSpeech = rms > max(noiseFloor * configuration.speechThresholdMultiplier,
                                     configuration.absoluteSilenceRMS)

            if isSpeech {
                silentFrameRun = 0
                if !isInSpeech {
                    isInSpeech = true
                    speechStartSample = bufferStartSample + frameStart
                }
                lastSpeechEndSample = bufferStartSample + frameStart + frameSize
            } else {
                // Adapt the noise floor only while quiet, so a long utterance
                // cannot drag the threshold up and cut itself off.
                noiseFloor = noiseFloor * 0.95 + rms * 0.05
                if isInSpeech {
                    silentFrameRun += 1
                    if silentFrameRun >= silenceFramesNeeded {
                        // End the segment where speech stopped, not where the
                        // silence run finished — otherwise every segment carries
                        // `trailingSilence` of dead air into the transcriber.
                        let endSample = lastSpeechEndSample ?? (bufferStartSample + frameStart + frameSize)
                        if let segment = makeSegment(endingAt: endSample) {
                            completed.append(segment)
                        }
                        resetSpeechState()
                    }
                }
            }

            consumedFrames += 1

            // Force a cut on very long utterances so text keeps flowing.
            if isInSpeech, let start = speechStartSample {
                let current = bufferStartSample + consumedFrames * frameSize
                if Double(current - start) / kTargetSampleRate >= configuration.maxSegmentDuration {
                    if let segment = makeSegment(endingAt: current) {
                        completed.append(segment)
                    }
                    // Stay in speech: the person is still talking, we only cut
                    // the segment. Restart the clock from here.
                    speechStartSample = current
                    silentFrameRun = 0
                    compactBuffer(keepingFrom: current)
                }
            }
        }

        compactBufferToRetentionWindow()
        return completed
    }

    /// Flush any in-progress utterance. Call when recording stops.
    mutating func finish() -> SpeechSegment? {
        guard isInSpeech else { return nil }
        let segment = makeSegment(endingAt: lastSpeechEndSample ?? (bufferStartSample + buffer.count))
        resetSpeechState()
        return segment
    }

    // MARK: - Internals

    private var consumedFrames: Int = 0
    private var availableFrames: Int {
        max(0, (buffer.count - consumedFrames * frameSize) / frameSize)
    }

    private mutating func makeSegment(endingAt endSample: Int) -> SpeechSegment? {
        guard let rawStart = speechStartSample else { return nil }

        // Measure the *detected speech*, not the padded span. Checking the
        // padded duration would let 0.2 s of padding on each side promote a
        // 0.1 s transient — a cough, a keystroke — past the minimum, and Whisper
        // reliably hallucinates confident text for noise-only clips.
        let speechDuration = Double(endSample - rawStart) / kTargetSampleRate
        guard speechDuration >= configuration.minSegmentDuration else { return nil }

        let padSamples = Int(configuration.padding * kTargetSampleRate)
        let start = max(bufferStartSample, rawStart - padSamples)
        let end = min(bufferStartSample + buffer.count, endSample + padSamples)
        guard end > start else { return nil }

        let lower = start - bufferStartSample
        let upper = end - bufferStartSample
        guard lower >= 0, upper <= buffer.count, lower < upper else { return nil }

        return SpeechSegment(
            source: source,
            samples: Array(buffer[lower..<upper]),
            startTime: Double(start) / kTargetSampleRate,
            endTime: Double(end) / kTargetSampleRate
        )
    }

    private mutating func resetSpeechState() {
        isInSpeech = false
        speechStartSample = nil
        lastSpeechEndSample = nil
        silentFrameRun = 0
    }

    private mutating func compactBuffer(keepingFrom sample: Int) {
        let dropTo = max(0, sample - bufferStartSample - Int(configuration.padding * kTargetSampleRate))
        guard dropTo > 0, dropTo <= buffer.count else { return }
        buffer.removeFirst(dropTo)
        bufferStartSample += dropTo
        consumedFrames = max(0, consumedFrames - dropTo / frameSize)
    }

    /// Keep the buffer bounded. While idle we only need enough history to
    /// back-pad the start of the next utterance.
    private mutating func compactBufferToRetentionWindow() {
        guard !isInSpeech else { return }
        let retain = Int((configuration.padding + configuration.trailingSilence + 0.5) * kTargetSampleRate)
        guard buffer.count > retain else { return }
        let drop = buffer.count - retain
        buffer.removeFirst(drop)
        bufferStartSample += drop
        consumedFrames = max(0, consumedFrames - drop / frameSize)
    }

    private static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sumSquares = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return (sumSquares / Float(samples.count)).squareRoot()
    }
}
