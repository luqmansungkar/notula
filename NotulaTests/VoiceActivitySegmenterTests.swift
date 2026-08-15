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
}
