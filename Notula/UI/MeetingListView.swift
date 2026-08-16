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
        VStack(alignment: .leading, spacing: 2) {
            Text(meeting.title)
            Text(meeting.startedAt, format: .dateTime.day().month().hour().minute())
                .font(.caption)
                .foregroundStyle(.secondary)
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

    private func commitTitle() {
        recorder.rename(meeting, to: titleDraft)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)

            Divider()

            switch tab {
            case .notes:
                if recorder.isEnhancing {
                    ProgressView("Writing up the meeting…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let enhanced = meeting.enhancedNotes {
                    ScrollView {
                        Text(LocalizedStringKey(enhanced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                } else {
                    ContentUnavailableView(
                        "No write-up",
                        systemImage: "doc.text",
                        description: Text("The transcript and your notes are still available in the other tabs.")
                    )
                }
            case .raw:
                ScrollView {
                    Text(meeting.notes.isEmpty ? "No notes were taken." : meeting.notes)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
            case .transcript:
                TranscriptView(chunks: transcript, autoScroll: false)
            }
        }
        .navigationTitle(meeting.title)
        .toolbar {
            ToolbarItem(placement: .principal) {
                // The generated title is a suggestion; the user's is the record.
                TextField("Meeting title", text: $titleDraft)
                    .textFieldStyle(.plain)
                    .font(.headline)
                    .frame(minWidth: 220)
                    .focused($titleFocused)
                    .onSubmit { commitTitle() }
                    .onChange(of: titleFocused) { _, focused in
                        if !focused { commitTitle() }
                    }
            }
            ToolbarItemGroup(placement: .primaryAction) {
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
            transcript = ((try? MeetingStore.shared.transcript(for: meeting.id)) ?? []).map(\.chunk)
        }
    }
}
