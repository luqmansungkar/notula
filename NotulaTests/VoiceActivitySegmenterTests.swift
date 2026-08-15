import Testing
import Foundation
@testable import Notula

/// The segmenter decides what reaches the transcriber at all, so its boundary
/// arithmetic is worth pinning down. Everything here is synthetic audio — no
/// device, no model.
struct VoiceActivitySegmenterTests {
    /// 16 kHz mono tone at a given amplitude.
    static func tone(seconds: Double, amplitude: Float = 0.3, frequency: Double = 220) -> [Float] {
        let count = Int(seconds * kTargetSampleRate)
        return (0..<count).map { i in
            amplitude * Float(sin(2 * .pi * frequency * Double(i) / kTargetSampleRate))
        }
    }

    static func silence(seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * kTargetSampleRate))
    }

    @Test("Speech followed by silence produces one segment")
    func singleUtterance() {
        var segmenter = VoiceActivitySegmenter(source: .me)
        var segments = segmenter.append(Self.silence(seconds: 0.5))
        segments += segmenter.append(Self.tone(seconds: 1.5))
        segments += segmenter.append(Self.silence(seconds: 1.2))

        #expect(segments.count == 1)
        let segment = try! #require(segments.first)
        #expect(segment.source == .me)
        // Padding widens the span, so allow slack rather than asserting exact bounds.
        #expect(segment.duration >= 1.5)
        #expect(segment.duration <= 2.6)
    }

    @Test("Two utterances separated by silence stay separate")
    func twoUtterances() {
        var segmenter = VoiceActivitySegmenter(source: .them)
        var segments = segmenter.append(Self.tone(seconds: 1.0))
        segments += segmenter.append(Self.silence(seconds: 1.2))
        segments += segmenter.append(Self.tone(seconds: 1.0))
        segments += segmenter.append(Self.silence(seconds: 1.2))

        #expect(segments.count == 2)
        #expect(segments.allSatisfy { $0.source == .them })
    }

    @Test("Pure silence never produces a segment")
    func silenceOnly() {
        var segmenter = VoiceActivitySegmenter(source: .me)
        let segments = segmenter.append(Self.silence(seconds: 5))
        #expect(segments.isEmpty)
        #expect(segmenter.finish() == nil)
    }

    @Test("A blip shorter than the minimum is rejected as noise")
    func rejectsShortBlip() {
        var segmenter = VoiceActivitySegmenter(source: .me)
        var segments = segmenter.append(Self.silence(seconds: 0.3))
        segments += segmenter.append(Self.tone(seconds: 0.1))
        segments += segmenter.append(Self.silence(seconds: 1.2))
        #expect(segments.isEmpty)
    }

    @Test("A monologue is cut so text keeps flowing")
    func longSpeechIsChunked() {
        var config = VoiceActivitySegmenter.Configuration()
        config.maxSegmentDuration = 5
        var segmenter = VoiceActivitySegmenter(source: .them, configuration: config)

        var segments: [SpeechSegment] = []
        // 20 s of unbroken speech, fed in realistic buffer-sized pieces.
        for _ in 0..<20 {
            segments += segmenter.append(Self.tone(seconds: 1.0))
        }
        #expect(segments.count >= 3)
        #expect(segments.allSatisfy { $0.duration <= 7 })
    }

    @Test("Stopping mid-sentence flushes the pending utterance")
    func finishFlushesPendingSpeech() {
        var segmenter = VoiceActivitySegmenter(source: .me)
        _ = segmenter.append(Self.silence(seconds: 0.3))
        let segments = segmenter.append(Self.tone(seconds: 1.5))
        #expect(segments.isEmpty)  // no trailing silence yet

        let tail = segmenter.finish()
        #expect(tail != nil)
        #expect(tail?.duration ?? 0 >= 1.0)
    }

    /// Regression: three utterances fed in realistic callback-sized chunks.
    ///
    /// The original implementation returned a single segment here and silently
    /// dropped the other two. It kept one long shared buffer addressed by
    /// absolute sample indices, and once compaction advanced past an utterance's
    /// start the slice bounds went negative and the segment was discarded with
    /// no error. Live capture of three spoken sentences produced one 4.8s
    /// segment out of ~14s of speech; the earlier two-utterance test passed
    /// throughout, because the bug needed enough history to trigger compaction.
    @Test("Three utterances in realistic chunks all survive")
    func threeUtterancesSurviveCompaction() {
        var segmenter = VoiceActivitySegmenter(source: .them)
        var segments: [SpeechSegment] = []

        // Feed in ~100 ms pieces, the way an audio callback actually arrives,
        // so buffer turnover happens mid-utterance as it does in production.
        func feed(_ samples: [Float]) {
            for start in stride(from: 0, to: samples.count, by: 1600) {
                let slice = Array(samples[start..<min(start + 1600, samples.count)])
                segments += segmenter.append(slice)
            }
        }

        for _ in 0..<3 {
            feed(Self.tone(seconds: 4.5))
            feed(Self.silence(seconds: 1.2))
        }

        #expect(segments.count == 3)

        // And the audio must actually be there — not just the right count.
        let captured = segments.reduce(0.0) { $0 + $1.duration }
        #expect(captured >= 13.0)
        #expect(segments.allSatisfy { $0.samples.count > 4 * Int(kTargetSampleRate) })
    }

    @Test("Timestamps advance monotonically across utterances")
    func timestampsAreMonotonic() {
        var segmenter = VoiceActivitySegmenter(source: .them)
        var segments: [SpeechSegment] = []
        for _ in 0..<3 {
            segments += segmenter.append(Self.tone(seconds: 2.0))
            segments += segmenter.append(Self.silence(seconds: 1.2))
        }

        #expect(segments.count == 3)
        for (earlier, later) in zip(segments, segments.dropFirst()) {
            #expect(later.startTime >= earlier.startTime)
            // Segments must not overlap: padding is capped, not unbounded.
            #expect(later.startTime >= earlier.endTime - 0.5)
        }
    }

    @Test("Trailing silence is not shipped to the transcriber")
    func trailingSilenceIsTrimmed() {
        var segmenter = VoiceActivitySegmenter(source: .me)
        var segments = segmenter.append(Self.tone(seconds: 2.0))
        segments += segmenter.append(Self.silence(seconds: 5.0))

        let segment = try! #require(segments.first)
        // 2s speech plus padding, nowhere near the 5s of silence that followed.
        #expect(segment.duration < 2.8)
    }
}
