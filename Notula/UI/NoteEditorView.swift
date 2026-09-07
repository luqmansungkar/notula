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

    private var statusItem: some ToolbarContent {
        ToolbarItem(placement: .status) {
            HStack(spacing: 10) {
                if session.isRunning {
                    RecordingIndicator()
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
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        // macOS 26 puts a glass capsule behind every toolbar item, sized with
        // no horizontal inset at all for a plain view: the record dot sat on
        // the capsule's left border and the last letter of "Recording" hung
        // over its right. None of that is wanted here anyway — this is a
        // status indicator, and the capsule made it read as a broken button.
        if #available(macOS 26.0, *) {
            statusItem.sharedBackgroundVisibility(.hidden)
        } else {
            statusItem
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

/// "● Recording" in the toolbar.
///
/// Drawn rather than assembled from a `Label`: macOS puts a glass capsule
/// behind a toolbar item and sizes it to the text, and `record.circle.fill` at
/// body size overhung that capsule on the left, so the dot sat on top of its
/// own border and read as a rendering glitch. A plain circle at the cap height
/// of the label sits inside the background the way the other toolbar items do.
private struct RecordingIndicator: View {
    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(.red)
                .frame(width: 8, height: 8)
            Text("Recording")
                .foregroundStyle(.red)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Recording")
    }
}
