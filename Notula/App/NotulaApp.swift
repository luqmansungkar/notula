import SwiftUI

/// Entry point.
///
/// Intercepts `--capture-test` before SwiftUI starts so the audio pipeline can
/// be verified headlessly, using the same signed bundle — and therefore the same
/// TCC identity — as the real app.
@main
enum NotulaMain {
    static func main() {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--capture-test") {
            let seconds = arguments.count > index + 1 ? Double(arguments[index + 1]) ?? 20 : 20
            CaptureDiagnostic.run(seconds: seconds)
        }

        if let index = arguments.firstIndex(of: "--transcribe-test"), arguments.count > index + 1 {
            var language = TranscriptionLanguage.indonesian
            if let flag = arguments.firstIndex(of: "--language"), arguments.count > flag + 1 {
                language = TranscriptionLanguage(rawValue: arguments[flag + 1]) ?? .indonesian
            }
            TranscribeDiagnostic.run(path: arguments[index + 1], language: language)
        }
        NotulaApp.main()
    }
}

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
