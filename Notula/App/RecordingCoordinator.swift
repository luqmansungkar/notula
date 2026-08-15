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

    var isRecording: Bool { session?.isRunning ?? false }

    private let store: MeetingStore
    private let client = LLMClient()
    private var ticker: Task<Void, Never>?

    init(store: MeetingStore = .shared) {
        self.store = store
        try? store.seedBuiltInTemplatesIfNeeded()
        reload()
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
        do {
            engine = try EngineFactory.make(settings.engine, customBaseURL: settings.customSTTBaseURL)
        } catch {
            startupError = error.localizedDescription
            return
        }

        var meeting = Meeting(
            title: Self.provisionalTitle(),
            startedAt: Date(),
            audioDirectoryName: "",
            language: settings.language,
            transcriptionEngineID: engine.id,
            transcriptionModel: settings.engine == .whisperKit ? settings.whisperModel : nil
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
        await newSession.start(audioDirectory: AppSettings.audioDirectory(for: meeting.id))

        if let error = newSession.errorMessage {
            startupError = error
            session = nil
            return
        }
        startTicker()
    }

    /// Stop recording, persist everything, then generate the write-up.
    func stop() async {
        guard let session else { return }
        ticker?.cancel()
        ticker = nil

        await session.stop()

        var meeting = session.meeting
        meeting.notes = session.notes
        try? store.save(meeting)
        try? store.append(session.transcript.map { TranscriptRecord(meetingID: meeting.id, chunk: $0) })
        try? store.saveChat(session.chat.messages, meetingID: meeting.id)

        await enhance(meeting: meeting, session: session)

        self.session = nil
        elapsed = 0
        reload()
    }

    // MARK: - Enhancement

    private func enhance(meeting: Meeting, session: MeetingSession) async {
        let settings = AppSettings.shared
        let templates = (try? store.templates()) ?? NoteTemplate.builtIns
        let template = templates.first { $0.id == meeting.templateID }
            ?? templates.first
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
