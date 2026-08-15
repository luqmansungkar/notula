import Testing
import Foundation
@testable import Notula

/// The read-marker arithmetic is the whole correctness story of "what did I
/// miss?" — if the window is wrong the feature answers a different question than
/// the one asked. These tests feed synthetic transcripts and assert exact bounds.
struct LiveContextBufferTests {
    static func chunk(_ text: String, at start: TimeInterval, duration: TimeInterval = 5,
                      source: AudioSource = .them) -> TranscriptChunk {
        TranscriptChunk(
            segmentID: UUID(),
            source: source,
            text: text,
            startTime: start,
            endTime: start + duration,
            isFinal: true
        )
    }

    @Test("Catch-up covers only what came after the marker")
    func catchUpWindowIsExact() async {
        let buffer = LiveContextBuffer()
        for i in 0..<10 {
            await buffer.append(Self.chunk("line \(i)", at: Double(i) * 10))
        }
        // The user was present through the first five lines.
        await buffer.markSeen(upTo: 50)

        let result = await buffer.missedSinceLastSeen()
        let missed = try! #require(result?.missed)

        #expect(missed.count == 5)
        #expect(missed.first?.text == "line 5")
        #expect(missed.last?.text == "line 9")
    }

    @Test("Nothing missed reports nothing rather than re-summarising")
    func nothingMissedIsDistinguishable() async {
        let buffer = LiveContextBuffer()
        for i in 0..<3 {
            await buffer.append(Self.chunk("line \(i)", at: Double(i) * 10))
        }
        await buffer.markCaughtUp()

        let result = await buffer.missedSinceLastSeen()
        #expect(result == nil)
    }

    @Test("Catch-up includes lead-in context so the summary is anchored")
    func catchUpHasLeadIn() async {
        let buffer = LiveContextBuffer()
        for i in 0..<10 {
            await buffer.append(Self.chunk("line \(i)", at: Double(i) * 10))
        }
        await buffer.markSeen(upTo: 50)

        let leadIn = try! #require(await buffer.missedSinceLastSeen()?.leadIn)
        #expect(!leadIn.isEmpty)
        // Lead-in must come from before the marker, never overlap the missed window.
        #expect(leadIn.allSatisfy { $0.endTime < 50 })
    }

    @Test("Typing notes advances the marker so catch-up does not replay")
    func markSeenNeverGoesBackwards() async {
        let buffer = LiveContextBuffer()
        await buffer.append(Self.chunk("a", at: 0))
        await buffer.markSeen(upTo: 100)
        await buffer.markSeen(upTo: 50)  // a stale event must not rewind it
        #expect(await buffer.lastSeenTime == 100)
    }

    @Test("Only final chunks are retained")
    func ignoresInterimChunks() async {
        let buffer = LiveContextBuffer()
        var interim = Self.chunk("hypothesis", at: 0)
        interim.isFinal = false
        await buffer.append(interim)
        await buffer.append(Self.chunk("confirmed", at: 10))

        let tail = await buffer.verbatimTail()
        #expect(tail.count == 1)
        #expect(tail.first?.text == "confirmed")
    }

    @Test("Prompt size stays bounded as the meeting grows")
    func compactionBoundsPromptSize() async {
        var config = LiveContextBuffer.Configuration()
        config.verbatimWindow = 60
        config.compactionInterval = 0
        let buffer = LiveContextBuffer(configuration: config)

        // 30 minutes of continuous talking.
        for i in 0..<360 {
            await buffer.append(Self.chunk("this is a sentence of meeting dialogue", at: Double(i) * 5))
        }

        #expect(await buffer.needsCompaction())
        let pending = try! #require(await buffer.pendingCompactionText())
        #expect(!pending.isEmpty)

        await buffer.beginCompaction()
        await buffer.finishCompaction(newSummary: "Earlier: they discussed the roadmap.")

        // After compaction the verbatim tail covers only the window, not 30 min.
        let tail = await buffer.verbatimTail()
        let span = (tail.last?.endTime ?? 0) - (tail.first?.startTime ?? 0)
        #expect(span <= 70)
        #expect(await buffer.compactedSummary.contains("roadmap"))
    }

    @Test("A failed compaction loses no transcript")
    func abortedCompactionKeepsChunks() async {
        let buffer = LiveContextBuffer()
        for i in 0..<20 {
            await buffer.append(Self.chunk("line \(i)", at: Double(i) * 60))
        }
        await buffer.beginCompaction()
        await buffer.abortCompaction()

        // Nothing was dropped, because the replacement summary never arrived.
        let missed = await buffer.missedSinceLastSeen()
        #expect(missed?.missed.count == 20)
    }
}
