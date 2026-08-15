import SwiftUI

/// Mid-meeting Q&A. The "What did I miss?" button is the point of this panel.
struct ChatPanelView: View {
    let session: MeetingSession
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if session.supportsLiveQA {
                conversation
                Divider()
                composer
            } else {
                unavailable
            }
        }
    }

    private var header: some View {
        HStack {
            Label("Ask", systemImage: "bubble.left.and.text.bubble.right")
                .font(.headline)
            Spacer()
            Button {
                session.chat.catchUp()
            } label: {
                Label("What did I miss?", systemImage: "clock.arrow.circlepath")
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(!session.supportsLiveQA || session.chat.isAnswering)
            .help("Summarise only what was said since you last looked (⇧⌘M)")
        }
        .padding(10)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(session.chat.messages) { message in
                        messageRow(message).id(message.id)
                    }
                    if let error = session.chat.lastError {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
                .padding(12)
            }
            .onChange(of: session.chat.messages.last?.text) {
                guard let last = session.chat.messages.last else { return }
                withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private func messageRow(_ message: ChatMessage) -> some View {
        switch message.kind {
        case .question:
            HStack {
                Spacer(minLength: 40)
                Text(message.text)
                    .padding(8)
                    .background(.tint.opacity(0.15), in: .rect(cornerRadius: 10))
            }
        case .answer:
            Text(LocalizedStringKey(message.text))
                .textSelection(.enabled)
        case .catchUp:
            VStack(alignment: .leading, spacing: 6) {
                Label("While you were away", systemImage: "clock.arrow.circlepath")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(LocalizedStringKey(message.text))
                    .textSelection(.enabled)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
        }
    }

    private var composer: some View {
        HStack(spacing: 8) {
            TextField("Ask about this meeting…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .focused($inputFocused)
                .onSubmit(send)

            if session.chat.isAnswering {
                Button("Stop", systemImage: "stop.circle") { session.chat.cancel() }
                    .labelStyle(.iconOnly)
            } else {
                Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                    .labelStyle(.iconOnly)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(10)
    }

    private func send() {
        let question = draft
        draft = ""
        session.chat.ask(question)
    }

    /// Shown for batch engines, which have no transcript until recording stops.
    private var unavailable: some View {
        ContentUnavailableView {
            Label("Live Q&A unavailable", systemImage: "bubble.left.slash")
        } description: {
            Text("""
                The selected transcription engine only returns text after the \
                recording stops, so there is nothing to ask about yet. Switch to \
                WhisperKit, ElevenLabs, or Deepgram to ask questions during the \
                meeting.
                """)
        } actions: {
            SettingsLink { Text("Open Settings") }
        }
        .frame(maxHeight: .infinity)
    }
}
