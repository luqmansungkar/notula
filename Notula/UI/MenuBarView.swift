import SwiftUI

struct MenuBarView: View {
    let recorder: RecordingCoordinator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Notula").font(.headline)
                Spacer()
                if recorder.isRecording {
                    Label(recorder.elapsedDescription, systemImage: "record.circle.fill")
                        .foregroundStyle(.red)
                        .monospacedDigit()
                }
            }

            Button {
                Task {
                    recorder.isRecording ? await recorder.stop() : await recorder.start()
                    if recorder.isRecording { openWindow(id: "main") }
                }
            } label: {
                Label(
                    recorder.isRecording ? "Stop Recording" : "Start Recording",
                    systemImage: recorder.isRecording ? "stop.fill" : "record.circle"
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])

            if recorder.isRecording, let session = recorder.session, session.supportsLiveQA {
                Button {
                    openWindow(id: "main")
                    session.chat.catchUp()
                } label: {
                    Label("What did I miss?", systemImage: "clock.arrow.circlepath")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            }

            if let error = recorder.startupError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Button("Open Notula") { openWindow(id: "main") }
            SettingsLink { Text("Settings…") }
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .padding(14)
        .frame(width: 280)
    }
}
