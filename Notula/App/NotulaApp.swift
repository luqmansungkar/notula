import SwiftUI

@main
struct NotulaApp: App {
    @State private var recorder = RecordingCoordinator()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(recorder: recorder)
        } label: {
            Image(systemName: recorder.isRecording ? "record.circle.fill" : "waveform")
        }
        .menuBarExtraStyle(.window)

        Window("Notula", id: "main") {
            MeetingListView(recorder: recorder)
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(after: .newItem) {
                Button(recorder.isRecording ? "Stop Recording" : "Start Recording") {
                    Task {
                        recorder.isRecording ? await recorder.stop() : await recorder.start()
                    }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button("What did I miss?") {
                    recorder.session?.chat.catchUp()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(recorder.session?.supportsLiveQA != true)
            }
        }

        Settings {
            SettingsView()
        }
    }
}
