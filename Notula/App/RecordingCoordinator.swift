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

    /// What long-running work is in flight, per meeting.
    ///
    /// Keyed by meeting rather than held as a pair of global flags, because
    /// retries happen on meetings that finished long ago: the user can be
    /// re-transcribing Tuesday's call while Thursday's is still recording, and
    /// one global "is enhancing" flag would light up the wrong row.
    private(set) var jobs: [Meeting.ID: Job] = [:]

    /// The write-up templates, cached here rather than read from SQLite inside
    /// `body`. The picker and the editor are in different windows, so this is
    /// also what keeps them in step: the editor calls `reloadTemplates`.
    private(set) var templates: [NoteTemplate] = []

    enum Job: String, Sendable {
        case transcribing
        case writingUp

        var description: String {
            switch self {
            case .transcribing: "Transcribing the recording…"
            case .writingUp: "Writing up the meeting…"
            }
        }
    }

    func job(for id: Meeting.ID) -> Job? { jobs[id] }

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
        try? store.syncBuiltInTemplates()
        reload()
        reloadTemplates()
        adoptMarkdownEdits()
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

    /// Save a write-up the user edited by hand.
    ///
    /// Goes through the same export as everything else, so the Markdown file
    /// matches the moment the edit is committed rather than at the next
    /// rename or regeneration.
    func updateWriteUp(_ meeting: Meeting, to markdown: String) {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (meeting.enhancedNotes ?? "") else { return }

        var updated = meeting
        updated.enhancedNotes = trimmed.isEmpty ? nil : trimmed
        updated.writeUpEditedAt = Date()
        // Whatever the model failed to finish, this is now the user's text.
        // Leaving the failure notice above their own writing would be reporting
        // a problem they have already solved.
        updated.writeUpError = nil
        try? store.save(updated)
        exportMarkdown(updated)
        reload()
        DiagnosticLog.write("write-up edited by hand: meeting=\(meeting.id)")
    }

    /// Adopt a write-up that was edited in the Markdown file.
    ///
    /// The app is the only other writer of these files and always writes the
    /// database's value into them, so a file whose write-up differs from the
    /// database can only have been changed by hand. That comparison is the
    /// entire conflict resolution — there is no timestamp to trust and nothing
    /// to merge, because the two can never legitimately differ.
    ///
    /// Only the write-up is read back. The transcript and the original notes
    /// are the record of what was actually said and typed, and editing those in
    /// a file should not quietly rewrite history.
    @discardableResult
    func adoptMarkdownEdit(to meeting: Meeting) -> Bool {
        let url = MarkdownExporter.notesDirectory
            .appending(path: MarkdownExporter.filename(for: meeting))
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let incoming = MarkdownExporter.writeUp(fromExported: text)
        else { return false }

        let current = (meeting.enhancedNotes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard incoming != current else { return false }

        var updated = meeting
        updated.enhancedNotes = incoming.isEmpty ? nil : incoming
        updated.writeUpEditedAt = Date()
        updated.writeUpError = nil
        try? store.save(updated)
        // Deliberately no re-export: the file is already the source of this.
        DiagnosticLog.write("adopted Markdown edit: meeting=\(meeting.id)")
        return true
    }

    /// Pick up any edit made to the Markdown files while the app was away.
    func adoptMarkdownEdits() {
        let changed = meetings.reduce(false) { adoptMarkdownEdit(to: $1) || $0 }
        if changed { reload() }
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
        meeting.templateID = Self.template(for: settings.defaultTemplateID, in: store).id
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

    /// Stop recording and persist everything, then write the meeting up.
    ///
    /// The recording ends the moment capture stops. Everything after that — the
    /// final pass, the title, the write-up — is post-processing on an ordinary
    /// finished meeting, and is deliberately *not* allowed to hold the session
    /// open while it runs. It used to: the session was released only after the
    /// write-up returned, so a stopped recording sat in the "Now" section
    /// behind a red dot and a frozen timer for as long as the model took, with
    /// the live note editor still in the detail pane and no way to start
    /// another meeting. On a long recording with a cloud final pass that is
    /// minutes of looking hung, and it is indistinguishable from being hung.
    func stop() async {
        guard let session else { return }
        ticker?.cancel()
        ticker = nil

        await session.stop()
        DiagnosticLog.write("stop: captured \(Int(session.meeting.duration))s, \(session.transcript.count) transcript chunks")

        var meeting = session.meeting
        meeting.notes = session.notes
        // A meeting that captured audio but produced no text is a failure with
        // no error attached to it — the engine simply never returned anything.
        // Recording it as one is what makes the retry button appear, instead of
        // leaving the user with an empty transcript and no way to act on it.
        meeting.transcriptionError = session.transcript.isEmpty
            ? "Nothing was transcribed while recording."
            : nil
        try? store.save(meeting)

        // Persist the live transcript first, so a failed or slow final pass can
        // never leave the meeting with no transcript at all.
        try? store.append(session.transcript.map { TranscriptRecord(meetingID: meeting.id, chunk: $0) })
        try? store.saveChat(session.chat.messages, meetingID: meeting.id)

        let settings = AppSettings.shared
        let runsFinalPass = settings.finalPassEnabled && settings.finalPassEngine.supportsFinalPass

        // Hand the meeting over to the finished list before any of the slow work
        // starts. Claiming the job first means the row arrives already showing
        // its progress spinner, rather than appearing idle for a frame.
        jobs[meeting.id] = runsFinalPass ? .transcribing : .writingUp
        self.session = nil
        elapsed = 0
        reload()

        // Re-transcribe the complete recording with the configured final-pass
        // engine, which may differ from the live one.
        if runsFinalPass {
            DiagnosticLog.write("stop: final pass with \(settings.finalPassEngine.rawValue)")
            do {
                let finalEngine = try EngineFactory.make(
                    settings.finalPassEngine, customBaseURL: settings.customSTTBaseURL)
                let glossary = (try? store.glossary()) ?? Glossary()
                try await session.runFinalPass(using: finalEngine, glossary: glossary)
                try store.replaceTranscript(
                    meetingID: meeting.id,
                    with: session.transcript.map { TranscriptRecord(meetingID: meeting.id, chunk: $0) }
                )
                meeting.transcriptionError = nil
                DiagnosticLog.write("stop: transcript refined by final pass")
            } catch {
                // The live transcript is already saved, so this costs accuracy,
                // never content. Keep the reason so it can be retried later.
                meeting.transcriptionError = error.localizedDescription
                DiagnosticLog.write("stop: final pass failed — \(error)", category: "error")
            }
            // Straight from one job to the next. Clearing it here instead would
            // drop the spinner for the whole of `retitle`, which reads as the
            // meeting having quietly finished with no write-up.
            jobs[meeting.id] = .writingUp
            try? store.save(meeting)
            reload()
        }

        // Name the meeting before writing it up, so the list is navigable even
        // if enhancement fails.
        await retitle(&meeting, session: session)
        reload()

        DiagnosticLog.write("stop: persisted, starting enhancement")
        _ = await enhance(meeting, notes: session.notes, transcript: session.transcript)
        DiagnosticLog.write("stop: enhancement finished")

        jobs[meeting.id] = nil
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

    /// Produce the write-up for a meeting and persist it.
    ///
    /// Takes the notes and transcript as arguments rather than reaching into a
    /// `MeetingSession`, because it has to run in two situations: once when a
    /// meeting ends, and again whenever the user retries. The second has no
    /// session left — only rows in the database — and both must produce the
    /// same thing.
    @discardableResult
    private func enhance(
        _ meeting: Meeting,
        notes: String,
        transcript: [TranscriptChunk]
    ) async -> Meeting {
        let finals = transcript.filter(\.isFinal)
        var updated = meeting

        // Nothing to work from. Not an error — there is simply no meeting here
        // to write up, and saying "failed" would invite a retry that cannot
        // succeed.
        guard !finals.isEmpty || !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            updated.writeUpError = nil
            try? store.save(updated)
            return updated
        }

        let settings = AppSettings.shared
        let template = Self.template(for: meeting.templateID, in: store)

        jobs[meeting.id] = .writingUp
        defer { jobs[meeting.id] = nil }

        let enhancer = Enhancer(client: client)
        let input = Enhancer.Input(
            notes: notes,
            transcript: finals,
            template: template,
            language: meeting.language,
            glossary: (try? store.glossary()) ?? Glossary(),
            meetingTitle: meeting.title,
            durationSeconds: meeting.duration
        )
        let apiKey = settings.enhancementEndpoint.keychainAccount.flatMap { KeychainStore.get($0) }

        var accumulated = ""
        var failure: Error?

        // Retried here rather than through `RetryPolicy.run`, because this one
        // streams. Restarting after a few hundred tokens have already rendered
        // would rewind the write-up in front of the user, so a mid-stream
        // failure keeps what arrived and hands the rest to the user's own retry
        // button. Only a failure before the first token is retried silently.
        for attempt in 0..<RetryPolicy.attempts {
            if attempt > 0 {
                try? await Task.sleep(for: RetryPolicy.backoff[min(attempt - 1, RetryPolicy.backoff.count - 1)])
                DiagnosticLog.write("enhance: attempt \(attempt + 1) of \(RetryPolicy.attempts)", category: "retry")
            }

            do {
                let stream = await enhancer.enhance(
                    input, endpoint: settings.enhancementEndpoint, apiKey: apiKey)
                for try await delta in stream {
                    accumulated += delta
                    updated.enhancedNotes = accumulated
                }
                failure = nil
                break
            } catch {
                failure = error
                guard accumulated.isEmpty, RetryPolicy.isTransient(error) else { break }
            }
        }

        if let failure {
            // The transcript and raw notes are already saved, so a failed
            // write-up costs formatting, never content.
            log.error("Enhancement failed: \(failure.localizedDescription, privacy: .public)")
            DiagnosticLog.write("enhance failed: \(failure)", category: "error")
        }

        if failure != nil, meeting.enhancedNotes != nil {
            // A retry that died part-way must not replace a complete write-up
            // with a truncated one. The user pressed retry to improve on what
            // they had, and losing it to a network blip is strictly worse than
            // the failure they were trying to fix.
            updated.enhancedNotes = meeting.enhancedNotes
        } else {
            updated.enhancedNotes = accumulated.isEmpty ? nil : accumulated
            // This is the model's text now, so it is disposable again. Leaving
            // the mark set would make every later regeneration ask to confirm
            // discarding writing the user never did.
            updated.writeUpEditedAt = nil
        }
        updated.writeUpError = failure?.localizedDescription
        try? store.save(updated)
        exportMarkdown(updated)
        reload()
        return updated
    }

    // MARK: - Retry

    /// Re-transcribe a finished meeting from the audio still on disk.
    ///
    /// Everything a transcription needs outlives the recording session, so this
    /// works on any meeting in the list, however old — including one whose live
    /// transcription failed outright and left nothing behind.
    ///
    /// - Parameter choice: the engine to use. Defaults to whatever the settings
    ///   imply, but is overridable, because the usual reason a transcription
    ///   failed is the engine itself — an expired key, a cloud outage — and the
    ///   useful next move is to try a different one rather than the same one
    ///   again.
    func retryTranscription(_ meeting: Meeting, using choice: EngineChoice? = nil) async {
        guard jobs[meeting.id] == nil else { return }

        let settings = AppSettings.shared
        let choice = choice ?? settings.retranscriptionEngine
        var updated = meeting
        jobs[meeting.id] = .transcribing
        DiagnosticLog.write("retry transcription: meeting=\(meeting.id) engine=\(choice.rawValue)")

        do {
            let engine = try EngineFactory.make(choice, customBaseURL: settings.customSTTBaseURL)
            let glossary = (try? store.glossary()) ?? Glossary()
            let chunks = try await FinalPassRunner.run(
                engine: engine,
                audioDirectory: AppSettings.audioDirectory(for: meeting.id),
                config: TranscriptionConfig(
                    language: meeting.language.spoken,
                    glossaryTerms: glossary.terms.map(\.term),
                    model: choice == .whisperKit ? settings.whisperModel : meeting.transcriptionModel
                ),
                glossary: glossary
            )

            try store.replaceTranscript(
                meetingID: meeting.id,
                with: chunks.map { TranscriptRecord(meetingID: meeting.id, chunk: $0) }
            )
            updated.transcriptionError = nil
            updated.transcriptionEngineID = engine.id
            try? store.save(updated)
            reload()
            DiagnosticLog.write("retry transcription: \(chunks.count) chunks from \(engine.id)")

            jobs[meeting.id] = nil
            // The existing write-up describes a transcript that no longer
            // exists. Leaving it in place would quietly present a summary of
            // text the user can no longer find anywhere in the app.
            await enhance(updated, notes: updated.notes, transcript: chunks)
        } catch {
            jobs[meeting.id] = nil
            updated.transcriptionError = error.localizedDescription
            try? store.save(updated)
            reload()
            DiagnosticLog.write("retry transcription failed: \(error)", category: "error")
        }
    }

    /// Generate the write-up again from the stored transcript and notes.
    func retryWriteUp(_ meeting: Meeting) async {
        guard jobs[meeting.id] == nil else { return }
        DiagnosticLog.write("retry write-up: meeting=\(meeting.id)")
        let transcript = ((try? store.transcript(for: meeting.id)) ?? []).map(\.chunk)
        await enhance(meeting, notes: meeting.notes, transcript: transcript)
    }

    /// Write the meeting up again with a different template.
    ///
    /// The choice is stored on the meeting, not just used for this run: the
    /// write-up on screen and the template named above it have to agree after a
    /// relaunch, and a later retry should repeat what the user last chose
    /// rather than reverting to the default.
    func rewrite(_ meeting: Meeting, using template: NoteTemplate) async {
        guard jobs[meeting.id] == nil else { return }
        DiagnosticLog.write("rewrite: meeting=\(meeting.id) template=\(template.name)")

        var updated = meeting
        updated.templateID = template.id
        try? store.save(updated)
        reload()

        let transcript = ((try? store.transcript(for: meeting.id)) ?? []).map(\.chunk)
        await enhance(updated, notes: updated.notes, transcript: transcript)
    }

    /// Resolve a stored template id to the template to actually use.
    ///
    /// Falling back to `templates.first` picked whichever name sorted first —
    /// "1:1" — so an Indonesian meeting was written up with an English 1:1
    /// structure. In an Indonesian-first app the default has to be the
    /// Indonesian one. A user-chosen default takes precedence over both, and
    /// an id pointing at a deleted template lands on the same fallback.
    static func template(for id: UUID?, in templates: [NoteTemplate]) -> NoteTemplate {
        templates.first { $0.id == id }
            ?? templates.first { $0.id == AppSettings.shared.defaultTemplateID }
            ?? templates.first { $0.name == NoteTemplate.notulenRapat.name }
            ?? NoteTemplate.notulenRapat
    }

    static func template(for id: UUID?, in store: MeetingStore) -> NoteTemplate {
        template(for: id, in: (try? store.templates()) ?? NoteTemplate.builtIns)
    }

    func reloadTemplates() {
        templates = (try? store.templates()) ?? NoteTemplate.builtIns
    }

    func save(_ template: NoteTemplate) {
        try? store.save(template)
        reloadTemplates()
    }

    /// Deleting the default falls back to the shipped one rather than leaving
    /// the setting pointing at nothing.
    func delete(_ template: NoteTemplate) {
        try? store.delete(template)
        if AppSettings.shared.defaultTemplateID == template.id {
            AppSettings.shared.defaultTemplateID = nil
        }
        reloadTemplates()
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
