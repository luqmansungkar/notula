import Foundation
import Observation
import OSLog

/// Runs one live meeting end to end: capture → transcription → live context,
/// with the notepad and chat panel reading from it.
///
/// The ordering rule this class enforces is that audio always wins. Transcript
/// chunks fan out to the UI, the persistence queue and the live-context buffer,
/// but nothing downstream is allowed to block the capture stream — a slow model
/// or a stalled network call must never cost us speech.
@MainActor
@Observable
final class MeetingSession {
    private let log = Logger(subsystem: "dev.luqman.Notula", category: "Session")

    private(set) var meeting: Meeting
    private(set) var transcript: [TranscriptChunk] = []
    private(set) var isRunning = false
    private(set) var errorMessage: String?

    /// The user's notes. Typing here also tells the context buffer the user is
    /// present, which keeps "what did I miss?" honest.
    var notes: String = "" {
        didSet { noteDidChange() }
    }

    let contextBuffer: LiveContextBuffer
    private(set) var chat: MeetingChat

    private let capture = AudioCaptureService()
    private let engine: any TranscriptionEngine
    private let glossary: Glossary
    private var pipelineTask: Task<Void, Never>?
    private var compactionTask: Task<Void, Never>?

    /// Cost accrued so far, shown live whenever a paid engine is selected.
    private(set) var accruedCostUSD: Decimal = 0

    init(
        meeting: Meeting,
        engine: any TranscriptionEngine,
        glossary: Glossary,
        client: LLMClient,
        liveEndpoint: LLMEndpoint,
        liveAPIKey: String?
    ) {
        self.meeting = meeting
        self.engine = engine
        self.glossary = glossary
        let buffer = LiveContextBuffer()
        self.contextBuffer = buffer
        self.chat = MeetingChat(
            buffer: buffer,
            client: client,
            endpoint: liveEndpoint,
            apiKey: liveAPIKey,
            language: meeting.language
        )
    }

    var supportsLiveQA: Bool { engine.supportsLiveTranscript }
    var isUsingCloudEngine: Bool { engine.requiresNetwork }

    // MARK: - Lifecycle

    func start(audioDirectory: URL) async {
        guard !isRunning else { return }
        errorMessage = nil

        do {
            let segments = try await capture.start(
                options: .init(audioDirectory: audioDirectory)
            )
            isRunning = true
            DiagnosticLog.write("capture started, engine=\(engine.id) live=\(engine.supportsLiveTranscript)", category: "session")

            let config = TranscriptionConfig(
                language: meeting.language.spoken,
                glossaryTerms: glossary.terms.map(\.term),
                model: meeting.transcriptionModel
            )

            pipelineTask = Task { [weak self] in
                guard let self else { return }
                do {
                    for try await chunk in self.engine.transcribe(segments: segments, config: config) {
                        await self.ingest(chunk)
                    }
                } catch {
                    DiagnosticLog.write("transcription pipeline failed: \(error)", category: "error")
                    await MainActor.run { self.errorMessage = error.localizedDescription }
                }
            }

            startCompactionLoop()
        } catch {
            errorMessage = error.localizedDescription
            DiagnosticLog.write("capture failed to start: \(error)", category: "error")
            log.error("Capture failed to start: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stop() async {
        guard isRunning else { return }
        isRunning = false
        await capture.stop()
        pipelineTask?.cancel()
        compactionTask?.cancel()
        meeting.endedAt = Date()
    }

    // MARK: - Ingest

    private func ingest(_ chunk: TranscriptChunk) async {
        var corrected = chunk
        // The correction pass always runs, regardless of whether decoder biasing
        // was applied or silently failed.
        corrected.text = glossary.correct(chunk.text)

        if corrected.isFinal {
            if transcript.isEmpty {
                DiagnosticLog.write("first transcript chunk at \(Int(corrected.startTime))s", category: "session")
            }
            transcript.append(corrected)
            await contextBuffer.append(corrected)
            accrueCost(for: corrected)
        } else {
            // Replace any existing interim line for this segment rather than
            // appending, so the UI does not stutter with duplicates.
            if let index = transcript.lastIndex(where: { $0.segmentID == corrected.segmentID && !$0.isFinal }) {
                transcript[index] = corrected
            } else {
                transcript.append(corrected)
            }
        }
    }

    private func accrueCost(for chunk: TranscriptChunk) {
        guard engine.estimatedCostPerHourUSD > 0 else { return }
        let hours = Decimal(chunk.endTime - chunk.startTime) / 3600
        accruedCostUSD += engine.estimatedCostPerHourUSD * hours
    }

    // MARK: - Attention tracking

    /// Typing means the user is present and following along, so the catch-up
    /// marker moves with them. Without this, "what did I miss?" would replay
    /// material they were awake for.
    private func noteDidChange() {
        let now = transcript.last?.endTime ?? 0
        Task { await contextBuffer.markSeen(upTo: now) }
    }

    // MARK: - Compaction

    /// Folds older transcript into a running summary so prompt size stays flat
    /// on long meetings. Runs off the audio path entirely.
    private func startCompactionLoop() {
        compactionTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self else { return }
                await self.compactIfNeeded()
            }
        }
    }

    private func compactIfNeeded() async {
        guard await contextBuffer.needsCompaction(),
              let pending = await contextBuffer.pendingCompactionText()
        else { return }

        await contextBuffer.beginCompaction()
        let existing = await contextBuffer.compactedSummary

        do {
            let summary = try await chat.summariseForCompaction(existing: existing, newText: pending)
            await contextBuffer.finishCompaction(newSummary: summary)
        } catch {
            // Keep the verbatim chunks rather than dropping them uncompacted.
            await contextBuffer.abortCompaction()
            log.warning("Compaction failed, retaining verbatim transcript: \(error.localizedDescription, privacy: .public)")
        }
    }
}
