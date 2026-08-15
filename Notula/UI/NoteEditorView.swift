import SwiftUI

/// The live meeting view: notepad on the left, transcript and chat on the right.
///
/// The notepad is the primary surface — Granola's insight is that you keep
/// taking your own sparse notes and the machine fills in the rest, rather than
/// watching a transcript scroll past.
struct NoteEditorView: View {
    @Bindable var session: MeetingSession
    @State private var rightPane: RightPane = .transcript

    enum RightPane: String, CaseIterable, Identifiable {
        case transcript = "Transcript"
        case ask = "Ask"
        var id: String { rawValue }
    }

    var body: some View {
        HSplitView {
            notepad
                .frame(minWidth: 360, idealWidth: 560)

            VStack(spacing: 0) {
                Picker("", selection: $rightPane) {
                    ForEach(RightPane.allCases) { pane in
                        Text(pane.rawValue).tag(pane)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(8)

                Divider()

                switch rightPane {
                case .transcript:
                    TranscriptView(chunks: session.transcript)
                case .ask:
                    ChatPanelView(session: session)
                }
            }
            .frame(minWidth: 320, idealWidth: 420)
        }
        .toolbar { toolbarContent }
    }

    private var notepad: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextEditor(text: $session.notes)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(12)
                .overlay(alignment: .topLeading) {
                    if session.notes.isEmpty {
                        Text("Type your notes here — Notula fills in the rest afterwards.")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 17)
                            .padding(.vertical, 20)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .status) {
            HStack(spacing: 10) {
                if session.isRunning {
                    Label("Recording", systemImage: "record.circle.fill")
                        .foregroundStyle(.red)
                        .labelStyle(.titleAndIcon)
                }
                // Cost is shown continuously whenever a paid engine is active,
                // so a cloud engine can never run up a bill unnoticed.
                if session.isUsingCloudEngine, session.accruedCostUSD > 0 {
                    Text(session.accruedCostUSD, format: .currency(code: "USD"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help("Estimated transcription cost so far")
                }
            }
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                session.chat.catchUp()
            } label: {
                Label("What did I miss?", systemImage: "clock.arrow.circlepath")
            }
            .disabled(!session.supportsLiveQA || session.chat.isAnswering)
            .keyboardShortcut("m", modifiers: [.command, .shift])
        }
    }
}
