import SwiftUI

/// Contents of the menu-bar menu.
///
/// Written for `.menuBarExtraStyle(.menu)`, so these are plain Buttons and
/// Dividers that AppKit renders as native menu items — compact rows with hover
/// highlighting and right-aligned shortcuts, rather than a stack of bordered
/// buttons in a floating panel.
struct MenuBarView: View {
    let recorder: RecordingCoordinator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // A plain Text renders as a disabled item, which is the conventional way
        // to show status at the top of a menu.
        if recorder.isRecording {
            Text("Recording — \(recorder.elapsedDescription)")
        }

        Button(recorder.isRecording ? "Stop Recording" : "Start Recording") {
            Task {
                if recorder.isRecording {
                    await recorder.stop()
                } else {
                    await recorder.start()
                    openWindow(id: "main")
                }
            }
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])

        if recorder.isRecording, recorder.session?.supportsLiveQA == true {
            Button("What Did I Miss?") {
                openWindow(id: "main")
                recorder.session?.chat.catchUp()
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
        }

        Divider()

        Button("Open Notula") { openWindow(id: "main") }
        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",", modifiers: .command)

        Divider()

        Button("Quit Notula") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }
}
