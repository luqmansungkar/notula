import Foundation
import Observation
import OSLog

/// Owns the lifecycle of recording and is the single source of truth the UI
/// observes. Bridges the menu bar to a live `MeetingSession`.
@MainActor
@Observable
final class RecordingCoordinator {
    private let log = Logger(subsystem: "dev.luqman.Notula", category: "Coordinator")

    private(set) var session: MeetingSession?
    private(set) var meetings: [Meeting] = []
    private(set) var elapsed: TimeInterval = 0
    private(set) var startupError: String?
    /// Set while the write-up streams in after a meeting ends.
    private(set) var isEnhancing = false
    /// Set while the finished recording is re-transcribed in one pass.
    private(set) var isRefiningTranscript = false

    var isRecording: Bool { session?.isRunning ?? false }

    private let store: MeetingStore
    private let client = LLMClient()
    private var ticker: Task<Void, Never>?

    /// Shared engine instance, so the model loaded at launch is the same one
    /// the first recording uses. Building a fresh engine per meeting would
    /// throw away the prewarm and reintroduce the stall it exists to avoid.
    private var localEngine: WhisperKitEngine?

    init(store: MeetingStore = .shared) {
        self.store = store
        try? store.seedBuiltInTemplatesIfNeeded()
        reload()
        prewarmLocalEngine()
    }

    /// Load the local model in the background at launch.
    ///
    /// Core ML specialises a model for this specific chip the first time it is
    /// loaded, which measured in minutes for large-v3. Left until the first
    /// recording, that entire wait lands the moment a meeting starts — the one
    /// time the user cannot afford it. Doing it now costs an idle background
    /// task and nothing else.
    private func prewarmLocalEngine() {
        let settings = AppSettings.shared
        guard settings.liveEngine == .whisperKit else { return }
        let engine = WhisperKitEngine()
        localEngine = engine
        Task.detached(priority: .utility) {
            await engine.warmUp(model: settings.whisperModel)
        }
    }

    func clearStartupError() { startupError = nil }

    /// Rename a meeting.
    ///
    /// The generated title is a starting point, not a decision — it is derived
    /// from the opening of the transcript and will sometimes name the wrong
    /// topic. The user's own title always wins, and the Markdown mirror follows
    /// it.
    func rename(_ meeting: Meeting, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != meeting.title else { return }
        var updated = meeting
        updated.title = trimmed
        try? store.save(updated)
        exportMarkdown(updated)
        reload()
    }

    func delete(_ meeting: Meeting) {
        MarkdownExporter.remove(meeting)
        try? store.delete(meeting)
        reload()
    }

    /// Keep the Markdown mirror in step with the database.
    func exportMarkdown(_ meeting: Meeting) {
        let transcript = ((try? store.transcript(for: meeting.id)) ?? []).map(\.chunk)
        let chat = (try? store.chat(for: meeting.id)) ?? []
        do {
            try MarkdownExporter.export(meeting, transcript: transcript, chat: chat)
        } catch {
            DiagnosticLog.write("markdown export failed: \(error)", category: "error")
        }
    }

    func reload() {
        meetings = (try? store.allMeetings()) ?? []
    }

    // MARK: - Recording

    func start() async {
        guard session == nil else { return }
        startupError = nil

        let settings = AppSettings.shared

        // Ask for the microphone before anything else, so a denial surfaces as a
        // clear message rather than a silent half-recording.
        guard await MicRecorder.requestAccess() else {
            startupError = """
                Notula needs microphone access to record your side of the meeting. \
                Grant it in System Settings › Privacy & Security › Microphone.
                """
            return
        }

        let engine: any TranscriptionEngine
        if settings.liveEngine == .whisperKit, let warmed = localEngine {
            // Reuse the instance warmed at launch rather than loading again.
            engine = warmed
        } else {
            do {
                engine = try EngineFactory.make(settings.liveEngine, customBaseURL: settings.customSTTBaseURL)
            } catch {
                startupError = error.localizedDescription
                return
            }
        }

        var meeting = Meeting(
            title: Self.provisionalTitle(),
            startedAt: Date(),
            audioDirectoryName: "",
            language: settings.language,
            transcriptionEngineID: engine.id,
            transcriptionModel: settings.liveEngine == .whisperKit ? settings.whisperModel : nil
        )
        meeting.audioDirectoryName = meeting.id.uuidString

        let glossary = (try? store.glossary()) ?? Glossary()
        let newSession = MeetingSession(
            meeting: meeting,
            engine: engine,
            glossary: glossary,
            client: client,
            liveEndpoint: settings.liveEndpoint,
            liveAPIKey: settings.liveEndpoint.keychainAccount.flatMap { KeychainStore.get($0) }
        )
        session = newSession

        try? store.save(meeting)
        DiagnosticLog.write("start: meeting=\(meeting.id) engine=\(engine.id) model=\(meeting.transcriptionModel ?? "-")")

        await newSession.start(audioDirectory: AppSettings.audioDirectory(for: meeting.id))

        if let error = newSession.errorMessage, !newSession.isRunning {
            // Only tear down when capture genuinely never started. Releasing the
            // session while it is recording deallocates the capture chain, which
            // stops the microphone mid-sentence and leaves the meeting row
            // orphaned with no end time and no transcript — the audio is simply
            // lost. A transcription error is not a reason to throw away the
            // recording; the audio is still on disk and still worth keeping.
            DiagnosticLog.write("start FAILED before capture began: \(error)", category: "error")
            startupError = error
            session = nil
            try? store.delete(meeting)
            return
        }
        if let error = newSession.errorMessage {
            // Capture is running; surface the problem but keep recording.
            DiagnosticLog.write("start: non-fatal error while capturing: \(error)", category: "error")
            startupError = error
        }
        DiagnosticLog.write("start: capture running")
        startTicker()
    }

    /// Stop recording, persist everything, then generate the write-up.
    func stop() async {
        guard let session else { return }
        ticker?.cancel()
        ticker = nil

        await session.stop()
        DiagnosticLog.write("stop: captured \(Int(session.meeting.duration))s, \(session.transcript.count) transcript chunks")

        var meeting = session.meeting
        meeting.notes = session.notes
        try? store.save(meeting)

        // Persist the live transcript first, so a failed or slow final pass can
        // never leave the meeting with no transcript at all.
        try? store.append(session.transcript.map { TranscriptRecord(meetingID: meeting.id, chunk: $0) })
        try? store.saveChat(session.chat.messages, meetingID: meeting.id)

        // Then re-transcribe the complete recording with the configured
        // final-pass engine, which may differ from the live one.
        let settings = AppSettings.shared
        if settings.finalPassEnabled, settings.finalPassEngine.supportsFinalPass,
           let finalEngine = try? EngineFactory.make(
               settings.finalPassEngine, customBaseURL: settings.customSTTBaseURL) {
            isRefiningTranscript = true
            DiagnosticLog.write("stop: final pass with \(settings.finalPassEngine.rawValue)")
            let glossary = (try? store.glossary()) ?? Glossary()
            if await session.runFinalPass(using: finalEngine, glossary: glossary) {
                try? store.replaceTranscript(
                    meetingID: meeting.id,
                    with: session.transcript.map { TranscriptRecord(meetingID: meeting.id, chunk: $0) }
                )
                DiagnosticLog.write("stop: transcript refined by final pass")
            }
            isRefiningTranscript = false
        }

        // Name the meeting before writing it up, so the list is navigable even
        // if enhancement fails.
        await retitle(&meeting, session: session)

        DiagnosticLog.write("stop: persisted, starting enhancement")
        await enhance(meeting: meeting, session: session)
        DiagnosticLog.write("stop: enhancement finished")

        self.session = nil
        elapsed = 0
        reload()
    }

    /// Replace the placeholder timestamp title with one drawn from the content.
    private func retitle(_ meeting: inout Meeting, session: MeetingSession) async {
        let settings = AppSettings.shared
        let generator = TitleGenerator(client: client)
        guard let title = await generator.title(
            notes: session.notes,
            transcript: session.transcript,
            language: meeting.language,
            endpoint: settings.liveEndpoint,
            apiKey: settings.liveEndpoint.keychainAccount.flatMap { KeychainStore.get($0) }
        ) else { return }

        meeting.title = title
        try? store.save(meeting)
        DiagnosticLog.write("stop: titled \"\(title)\"")
    }

    // MARK: - Enhancement

    private func enhance(meeting: Meeting, session: MeetingSession) async {
        let settings = AppSettings.shared
        let templates = (try? store.templates()) ?? NoteTemplate.builtIns
        // Falling back to `templates.first` picked whichever name sorted first
        // — "1:1" — so an Indonesian meeting was written up with an English 1:1
        // structure. In an Indonesian-first app the default has to be the
        // Indonesian one.
        let template = templates.first { $0.id == meeting.templateID }
            ?? templates.first { $0.name == NoteTemplate.notulenRapat.name }
            ?? NoteTemplate.notulenRapat

        isEnhancing = true
        defer { isEnhancing = false }

        let enhancer = Enhancer(client: client)
        let input = Enhancer.Input(
            notes: session.notes,
            transcript: session.transcript.filter(\.isFinal),
            template: template,
            language: meeting.language,
            glossary: (try? store.glossary()) ?? Glossary(),
            meetingTitle: meeting.title,
            durationSeconds: meeting.duration
        )

        var updated = meeting
        var accumulated = ""
        do {
            let stream = await enhancer.enhance(
                input,
                endpoint: settings.enhancementEndpoint,
                apiKey: settings.enhancementEndpoint.keychainAccount.flatMap { KeychainStore.get($0) }
            )
            for try await delta in stream {
                accumulated += delta
                updated.enhancedNotes = accumulated
            }
        } catch {
            // The transcript and raw notes are already saved, so a failed
            // write-up costs formatting, never content.
            log.error("Enhancement failed: \(error.localizedDescription, privacy: .public)")
            startupError = "Could not generate the write-up: \(error.localizedDescription)"
        }

        updated.enhancedNotes = accumulated.isEmpty ? nil : accumulated
        try? store.save(updated)
        exportMarkdown(updated)
    }

    // MARK: - Helpers

    private func startTicker() {
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let started = self.session?.meeting.startedAt else { return }
                self.elapsed = Date().timeIntervalSince(started)
            }
        }
    }

    /// A real title is generated from the transcript later; this is just enough
    /// to identify the meeting in the list while it is running.
    private static func provisionalTitle() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE HH:mm"
        return formatter.string(from: Date())
    }

    var elapsedDescription: String {
        let total = Int(elapsed)
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%02d:%02d", m, s)
    }
}
