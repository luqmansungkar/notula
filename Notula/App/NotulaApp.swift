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

        if let index = arguments.firstIndex(of: "--final-pass-test"), arguments.count > index + 1 {
            var choice = EngineChoice.whisperKit
            if let flag = arguments.firstIndex(of: "--engine"), arguments.count > flag + 1 {
                choice = EngineChoice(rawValue: arguments[flag + 1]) ?? .whisperKit
            }
            FinalPassDiagnostic.run(directory: arguments[index + 1], engine: choice)
        }
        NotulaApp.main()
    }
}

struct NotulaApp: App {
    @State private var recorder = RecordingCoordinator()
    @Environment(\.openWindow) private var openWindow

    private func openWindowOnFirstRun() {
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(recorder: recorder)
        } label: {
            Image(systemName: recorder.isRecording ? "record.circle.fill" : "waveform")
        }
        // .window renders each control as a full-width bordered button, which
        // looks nothing like a system menu. .menu gives native rows with proper
        // hover highlighting and right-aligned shortcuts.
        .menuBarExtraStyle(.menu)

        Window("Notula", id: "main") {
            MeetingListView(recorder: recorder)
                .task {
                    // A menu-bar-only app with no window and no Dock icon is
                    // invisible on first run, especially on a Mac whose menu bar
                    // is full enough that macOS hides the overflow.
                    if recorder.meetings.isEmpty { openWindowOnFirstRun() }
                }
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
