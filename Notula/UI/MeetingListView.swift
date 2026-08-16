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
                        row(meeting).tag(meeting.id)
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

    private var filteredMeetings: [Meeting] {
        guard !search.isEmpty else { return recorder.meetings }
        let needle = search.lowercased()
        return recorder.meetings.filter {
            $0.title.lowercased().contains(needle)
                || $0.notes.lowercased().contains(needle)
                || ($0.enhancedNotes?.lowercased().contains(needle) ?? false)
        }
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

    enum Tab: String, CaseIterable, Identifiable {
        case notes = "Notes"
        case raw = "My notes"
        case transcript = "Transcript"
        var id: String { rawValue }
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
        .task(id: meeting.id) {
            transcript = ((try? MeetingStore.shared.transcript(for: meeting.id)) ?? []).map(\.chunk)
        }
    }
}
