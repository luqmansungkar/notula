import Foundation
import Testing
@testable import Notula

/// A stand-in engine, so the runner can be tested without a model or a network.
private struct StubEngine: TranscriptionEngine {
    let id = "stub"
    let displayName = "Stub"
    let requiresNetwork = false
    let supportsLiveTranscript = true
    let estimatedCostPerHourUSD: Decimal = 0

    var supportsFinalPass = true
    var chunks: [TranscriptChunk] = []
    var failure: LLMError?

    func transcribe(
        segments: AsyncStream<SpeechSegment>,
        config: TranscriptionConfig
    ) -> AsyncThrowingStream<TranscriptChunk, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func finalPass(
        audioFiles: [(source: AudioSource, url: URL)],
        config: TranscriptionConfig
    ) async throws -> [TranscriptChunk] {
        if let failure { throw failure }
        return chunks
    }
}

private func chunk(_ text: String) -> TranscriptChunk {
    TranscriptChunk(
        segmentID: UUID(), source: .them, text: text,
        startTime: 0, endTime: 1, isFinal: true
    )
}

struct FinalPassRunnerTests {
    /// Creates a directory holding the named WAV stubs and removes it after.
    private func withAudioDirectory(
        _ names: [String],
        _ body: (URL) async throws -> Void
    ) async throws {
        let directory = URL.temporaryDirectory.appending(path: "notula-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in names {
            try Data("RIFF".utf8).write(to: directory.appending(path: name))
        }
        try await body(directory)
    }

    @Test("Both streams are found, and a missing one is skipped")
    func findsAudioFiles() async throws {
        try await withAudioDirectory(["system.wav", "mic.wav"]) { directory in
            let files = FinalPassRunner.audioFiles(in: directory)
            #expect(files.count == 2)
            // System audio first, so "them" leads the merged transcript the way
            // it does in the live one.
            #expect(files[0].source == .them)
            #expect(files[1].source == .me)
        }

        try await withAudioDirectory(["mic.wav"]) { directory in
            let files = FinalPassRunner.audioFiles(in: directory)
            #expect(files.map(\.source) == [.me])
        }

        try await withAudioDirectory([]) { directory in
            #expect(FinalPassRunner.audioFiles(in: directory).isEmpty)
        }
    }

    /// Regression test for a bug that made the whole feature a no-op.
    ///
    /// `supportsFinalPass` and `finalPass` were declared only in a protocol
    /// extension. Engines are held as `any TranscriptionEngine`, and extension
    /// members are dispatched statically through an existential, so every call
    /// took the default — `false`, and an empty transcript. Two-pass
    /// transcription was switched on in Settings and silently never ran. This
    /// test fails if either member is moved back out of the protocol body.
    @Test("An engine's own final pass is reached through the existential")
    func finalPassDispatchesToTheEngine() async throws {
        let engine: any TranscriptionEngine = StubEngine(chunks: [chunk("halo semua")])
        #expect(engine.supportsFinalPass)

        try await withAudioDirectory(["system.wav"]) { directory in
            let result = try await FinalPassRunner.run(
                engine: engine,
                audioDirectory: directory,
                config: TranscriptionConfig(),
                glossary: Glossary()
            )
            #expect(result.map(\.text) == ["halo semua"])
        }
    }

    @Test("Glossary corrections are applied to the refined transcript")
    func appliesGlossary() async throws {
        let engine: any TranscriptionEngine = StubEngine(chunks: [chunk("kirim ke toko pedia")])
        let glossary = Glossary(terms: [GlossaryTerm(term: "Tokopedia", variants: ["toko pedia"])])

        try await withAudioDirectory(["system.wav"]) { directory in
            let result = try await FinalPassRunner.run(
                engine: engine, audioDirectory: directory,
                config: TranscriptionConfig(), glossary: glossary
            )
            #expect(result.map(\.text) == ["kirim ke Tokopedia"])
        }
    }

    /// An empty result must not be mistaken for a successful transcription:
    /// the caller replaces the stored transcript with whatever comes back, so
    /// returning `[]` would delete a good live transcript and leave nothing.
    @Test("An empty result is a failure, not an answer")
    func emptyResultThrows() async throws {
        let engine: any TranscriptionEngine = StubEngine(chunks: [])
        try await withAudioDirectory(["system.wav"]) { directory in
            await #expect(throws: FinalPassRunner.Failure.self) {
                try await FinalPassRunner.run(
                    engine: engine, audioDirectory: directory,
                    config: TranscriptionConfig(), glossary: Glossary()
                )
            }
        }
    }

    @Test("Missing audio and unsupported engines are rejected before any work")
    func rejectsImpossibleRuns() async throws {
        let unsupported: any TranscriptionEngine = StubEngine(supportsFinalPass: false)
        try await withAudioDirectory(["system.wav"]) { directory in
            await #expect(throws: FinalPassRunner.Failure.self) {
                try await FinalPassRunner.run(
                    engine: unsupported, audioDirectory: directory,
                    config: TranscriptionConfig(), glossary: Glossary()
                )
            }
        }

        let engine: any TranscriptionEngine = StubEngine(chunks: [chunk("x")])
        try await withAudioDirectory([]) { directory in
            await #expect(throws: FinalPassRunner.Failure.self) {
                try await FinalPassRunner.run(
                    engine: engine, audioDirectory: directory,
                    config: TranscriptionConfig(), glossary: Glossary()
                )
            }
        }
    }
}
