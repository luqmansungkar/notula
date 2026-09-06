import SwiftUI

struct MeetingListView: View {
    let recorder: RecordingCoordinator
    @State private var selection: Meeting.ID?
    @State private var search = ""

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                if let session = recorder.session {
                    Section("Now") {
                        liveRow(session)
                    }
                }
                Section("Meetings") {
                    ForEach(filteredMeetings) { meeting in
                        row(meeting)
                            .tag(meeting.id)
                            .contextMenu {
                                Button("Write Up Again") {
                                    Task { await recorder.retryWriteUp(meeting) }
                                }
                                .disabled(recorder.job(for: meeting.id) != nil)

                                Button("Transcribe Again") {
                                    Task { await recorder.retryTranscription(meeting) }
                                }
                                .disabled(recorder.job(for: meeting.id) != nil || !meeting.hasStoredAudio)

                                Divider()

                                Button("Reveal Markdown") {
                                    recorder.exportMarkdown(meeting)
                                    NSWorkspace.shared.activateFileViewerSelecting(
                                        [MarkdownExporter.notesDirectory
                                            .appending(path: MarkdownExporter.filename(for: meeting))]
                                    )
                                }
                                Button("Delete", role: .destructive) {
                                    recorder.delete(meeting)
                                }
                            }
                    }
                }
            }
            .searchable(text: $search, prompt: "Search meetings and transcripts")
            .navigationSplitViewColumnWidth(min: 240, ideal: 280)
            .safeAreaInset(edge: .bottom) {
                recordButton.padding(10)
            }
        } detail: {
            detail
        }
        .onAppear { recorder.reload() }
        .alert(
            "Could not start recording",
            isPresented: .constant(recorder.startupError != nil),
            presenting: recorder.startupError
        ) { _ in
            Button("OK") { recorder.clearStartupError() }
        } message: { error in
            Text(error)
        }
    }

    /// Primary action, available wherever the user happens to be looking.
    private var recordButton: some View {
        Button {
            Task {
                if recorder.isRecording {
                    await recorder.stop()
                } else {
                    await recorder.start()
                    selection = recorder.session?.meeting.id
                }
            }
        } label: {
            Label(
                recorder.isRecording ? "Stop Recording" : "Start Recording",
                systemImage: recorder.isRecording ? "stop.fill" : "record.circle"
            )
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .buttonStyle(.borderedProminent)
        .tint(recorder.isRecording ? .red : .accentColor)
        .keyboardShortcut("r", modifiers: [.command, .shift])
    }

    /// Search titles and notes in memory, and transcripts through FTS5.
    ///
    /// The in-memory pass alone missed anything that was only ever *said* — the
    /// index existed and went unqueried, so searching for a topic discussed but
    /// never written down silently returned nothing.
    private var filteredMeetings: [Meeting] {
        guard !search.isEmpty else { return recorder.meetings }
        let needle = search.lowercased()

        var matches = recorder.meetings.filter {
            $0.title.lowercased().contains(needle)
                || $0.notes.lowercased().contains(needle)
                || ($0.enhancedNotes?.lowercased().contains(needle) ?? false)
        }

        let spoken = Set(transcriptMatches)
        if !spoken.isEmpty {
            let existing = Set(matches.map(\.id))
            matches += recorder.meetings.filter { spoken.contains($0.id) && !existing.contains($0.id) }
        }
        return matches.sorted { $0.startedAt > $1.startedAt }
    }

    private var transcriptMatches: [Meeting.ID] {
        guard let records = try? MeetingStore.shared.searchTranscripts(search) else { return [] }
        return records.map(\.meetingID)
    }

    private func liveRow(_ session: MeetingSession) -> some View {
        HStack {
            Image(systemName: "record.circle.fill").foregroundStyle(.red)
            VStack(alignment: .leading) {
                Text(session.meeting.title)
                Text(recorder.elapsedDescription)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .tag(session.meeting.id)
    }

    private func row(_ meeting: Meeting) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.title)
                Text(meeting.startedAt, format: .dateTime.day().month().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)

            // A meeting whose transcript or write-up failed looks identical to
            // a finished one from here, which is how a failure goes unnoticed
            // until the notes are needed. Mark it in the list.
            if let job = recorder.job(for: meeting.id) {
                ProgressView()
                    .controlSize(.small)
                    .help(job.description)
            } else if meeting.transcriptionError != nil || meeting.writeUpError != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(meeting.transcriptionError ?? meeting.writeUpError ?? "")
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let session = recorder.session, session.meeting.id == selection {
            NoteEditorView(session: session)
        } else if let meeting = recorder.meetings.first(where: { $0.id == selection }) {
            FinishedMeetingView(meeting: meeting, recorder: recorder)
        } else {
            ContentUnavailableView {
                Label("No meeting selected", systemImage: "waveform")
            } description: {
                Text("Start a recording from the menu bar, or pick a past meeting.")
            }
        }
    }
}

/// A finished meeting: the write-up, the user's raw notes, and the transcript.
struct FinishedMeetingView: View {
    let meeting: Meeting
    let recorder: RecordingCoordinator
    @State private var tab: Tab = .notes
    @State private var transcript: [TranscriptChunk] = []
    @State private var titleDraft = ""
    @FocusState private var titleFocused: Bool

    enum Tab: String, CaseIterable, Identifiable {
        case notes = "Notes"
        case raw = "My notes"
        case transcript = "Transcript"
        var id: String { rawValue }
    }

    /// An editable document title: reads as a heading, behaves as a field.
    ///
    /// It was previously a TextField in the toolbar, where macOS gave it a
    /// rounded border that made it look like a search box rather than the
    /// meeting's name.
    private var titleField: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField("Untitled meeting", text: $titleDraft)
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
                .focused($titleFocused)
                .onSubmit { commitTitle(); titleFocused = false }
                .onChange(of: titleFocused) { _, focused in
                    if !focused { commitTitle() }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(titleFocused ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
                )

            HStack(spacing: 6) {
                Text(meeting.startedAt, format: .dateTime.weekday(.wide).day().month().hour().minute())
                if meeting.endedAt != nil {
                    Text("·")
                    Text("\(Int(meeting.duration / 60)) min")
                }
                if let engine = meeting.transcriptionEngineID {
                    Text("·")
                    Text(engine)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private func commitTitle() {
        recorder.rename(meeting, to: titleDraft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleField

            HStack {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 300)
                Spacer()
                if tab == .notes { templateMenu }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            Divider()

            switch tab {
            case .notes:
                notesTab
            case .raw:
                ScrollView {
                    Text(meeting.notes.isEmpty ? "No notes were taken." : meeting.notes)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
            case .transcript:
                transcriptTab
            }
        }
        .navigationTitle(meeting.title)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                retryMenu

                Button("Reveal Markdown", systemImage: "doc.text.magnifyingglass") {
                    recorder.exportMarkdown(meeting)
                    NSWorkspace.shared.activateFileViewerSelecting(
                        [MarkdownExporter.notesDirectory
                            .appending(path: MarkdownExporter.filename(for: meeting))]
                    )
                }
                .help("Show this meeting's Markdown file in Finder")

                Button("Delete", systemImage: "trash", role: .destructive) {
                    recorder.delete(meeting)
                }
                .help("Delete the meeting, its audio, and its Markdown file")
            }
        }
        .task(id: meeting.id) {
            titleDraft = meeting.title
            loadTranscript()
        }
        .onChange(of: recorder.job(for: meeting.id)) { _, _ in
            // A retry rewrites the stored transcript in place, so re-read it
            // whenever work on this meeting changes state. Without this the
            // view keeps showing the transcript the retry just replaced.
            loadTranscript()
        }
    }

    private func loadTranscript() {
        transcript = ((try? MeetingStore.shared.transcript(for: meeting.id)) ?? []).map(\.chunk)
    }

    // MARK: - Tabs

    private var job: RecordingCoordinator.Job? { recorder.job(for: meeting.id) }

    @ViewBuilder
    private var notesTab: some View {
        if job == .writingUp {
            ProgressView("Writing up the meeting…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let error = meeting.writeUpError {
                        FailureNotice(
                            title: meeting.enhancedNotes == nil
                                ? "The write-up could not be generated"
                                : "The write-up stopped part-way through",
                            detail: error,
                            actionTitle: "Write Up Again",
                            isDisabled: job != nil
                        ) {
                            Task { await recorder.retryWriteUp(meeting) }
                        }
                    }

                    if let enhanced = meeting.enhancedNotes {
                        MarkdownView(markdown: enhanced)
                    } else if meeting.writeUpError == nil {
                        missingWriteUp
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
        }
    }

    /// No write-up and no failure: either the meeting was empty, or the user
    /// asked for the notes before the model was configured. Offer the action
    /// rather than only describing the absence.
    private var missingWriteUp: some View {
        ContentUnavailableView {
            Label("No write-up", systemImage: "doc.text")
        } description: {
            Text("Your notes and the transcript are still in the other tabs.")
        } actions: {
            Button("Write Up This Meeting") {
                Task { await recorder.retryWriteUp(meeting) }
            }
            .disabled(job != nil)
        }
    }

    @ViewBuilder
    private var transcriptTab: some View {
        VStack(spacing: 0) {
            if job == .transcribing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Transcribing the recording again…").foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(12)
            } else if let error = meeting.transcriptionError {
                FailureNotice(
                    title: transcript.isEmpty
                        ? "This meeting has no transcript"
                        : "The transcript could not be improved",
                    detail: meeting.hasStoredAudio
                        ? error
                        : "\(error) The recording is no longer on disk, so it cannot be transcribed again.",
                    actionTitle: "Transcribe Again",
                    isDisabled: job != nil || !meeting.hasStoredAudio
                ) {
                    Task { await recorder.retryTranscription(meeting) }
                }
                .padding(12)
            }

            TranscriptView(chunks: transcript, autoScroll: false)
        }
    }

    // MARK: - Template

    /// Switches the write-up to a different template, and re-runs it.
    ///
    /// Sits beside the notes rather than in the toolbar because it names what
    /// you are looking at: the same meeting written up as a standup, as client
    /// notes, or as formal minutes is a different document, and which one is on
    /// screen should not be a mystery. Picking one regenerates immediately —
    /// there is no separate "apply", because choosing a template you do not
    /// want to see the result of is not a thing anyone does.
    private var templateMenu: some View {
        Menu {
            Button("Write Up Again", systemImage: "arrow.clockwise") {
                Task { await recorder.retryWriteUp(meeting) }
            }

            Section("Templates") {
                ForEach(templates) { candidate in
                    Button {
                        Task { await recorder.rewrite(meeting, using: candidate) }
                    } label: {
                        // A checkmark rather than a disabled row: re-picking the
                        // template you are already on is a legitimate way to ask
                        // for another go at the same write-up.
                        let title = "\(candidate.icon.map { $0 + "  " } ?? "")\(candidate.name)"
                        if candidate.id == currentTemplate.id {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            }

            Divider()
            SettingsLink { Text("Edit Templates…") }
        } label: {
            // The template's own emoji is the icon; a sparkles glyph next to it
            // would be two icons saying nothing about which template this is.
            Text("\(currentTemplate.icon.map { $0 + " " } ?? "")\(currentTemplate.name)")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(job != nil)
        .help("Write this meeting up with a different template")
    }

    private var templates: [NoteTemplate] { recorder.templates }

    private var currentTemplate: NoteTemplate {
        RecordingCoordinator.template(for: meeting.templateID, in: templates)
    }

    // MARK: - Retry

    /// Both halves of the pipeline can be run again from here.
    ///
    /// Re-transcribing offers a choice of engine, because the usual reason a
    /// transcription failed is the engine itself — a lapsed key, a cloud
    /// outage, a model that handled this recording badly — and repeating the
    /// same call is the least likely thing to help.
    private var retryMenu: some View {
        Menu {
            Button("Write Up Again", systemImage: "sparkles") {
                Task { await recorder.retryWriteUp(meeting) }
            }

            Section("Transcribe Again") {
                if meeting.hasStoredAudio {
                    ForEach(EngineChoice.allCases.filter(\.supportsFinalPass)) { choice in
                        Button(choice.displayName) {
                            Task { await recorder.retryTranscription(meeting, using: choice) }
                        }
                        .disabled(!AppSettings.shared.hasAPIKey(for: choice.keychainAccount))
                    }
                } else {
                    Text("The recording is no longer on disk")
                }
            }
        } label: {
            Label("Redo", systemImage: "arrow.clockwise")
        }
        .disabled(job != nil)
        .help("Transcribe the recording again, or generate the write-up again")
    }
}
