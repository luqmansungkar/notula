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

        if let index = arguments.firstIndex(of: "--write-up-test") {
            // The meeting id is optional here, unlike the flags above: with no
            // argument it takes the most recent meeting, which is what you want
            // when checking a prompt change against what you just recorded.
            let next = index + 1
            let identifier = arguments.count > next && !arguments[next].hasPrefix("--")
                ? arguments[next] : nil
            var template: String?
            if let flag = arguments.firstIndex(of: "--template"), arguments.count > flag + 1 {
                template = arguments[flag + 1]
            }
            WriteUpDiagnostic.run(meetingPrefix: identifier, templateName: template)
        }
        NotulaApp.main()
    }
}

struct NotulaApp: App {
    @State private var recorder = RecordingCoordinator()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // Declared before the MenuBarExtra deliberately. SwiftUI treats the
        // first scene as the app's primary one, and with the menu bar item
        // first the app launched to no window at all — just an icon in a menu
        // bar that macOS hides once it runs out of room.
        Window("Notula", id: "main") {
            MeetingListView(recorder: recorder)
                .task { NSApplication.shared.activate(ignoringOtherApps: true) }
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

        MenuBarExtra {
            MenuBarView(recorder: recorder)
        } label: {
            Image(systemName: recorder.isRecording ? "record.circle.fill" : "waveform")
        }
        // .window renders each control as a full-width bordered button, which
        // looks nothing like a system menu. .menu gives native rows with proper
        // hover highlighting and right-aligned shortcuts.
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(recorder: recorder)
        }
    }
}

/// Window behaviour AppKit owns and SwiftUI does not express.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Clicking the Dock icon after closing the window should bring the app
    /// back. Without this the app is running, recording even, with no way to
    /// reach it except the menu bar.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows else { return true }
        sender.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        return true
    }

    /// Closing the window keeps the app alive on purpose: it may be recording,
    /// and quitting mid-meeting would lose the audio.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
