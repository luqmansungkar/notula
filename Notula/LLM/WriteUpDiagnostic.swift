import Foundation

/// Re-runs the write-up for a saved meeting and prints the Markdown:
/// `open -a Notula.app --args --write-up-test [<meeting-id-prefix>] [--template "General Meeting"]`
///
/// With no id it takes the most recent meeting. Nothing is saved — this reads
/// the meeting and its transcript, runs the enhancement prompt exactly as the
/// "Write Up Again" button does, and prints the result.
///
/// The prompt is the part of this app with the least feedback: a change to it
/// compiles, passes every test, and is only visibly wrong after the next real
/// meeting. This makes a wording change checkable against real transcripts in
/// seconds instead.
enum WriteUpDiagnostic {
    static func run(meetingPrefix: String?, templateName: String?) {
        Task { @MainActor in
            let store = MeetingStore.shared
            guard let meetings = try? store.allMeetings(), !meetings.isEmpty else {
                print("✗ no meetings in the database")
                exit(1)
            }

            let meeting: Meeting
            if let prefix = meetingPrefix?.lowercased() {
                guard let match = meetings.first(where: {
                    $0.id.uuidString.lowercased().hasPrefix(prefix)
                }) else {
                    print("✗ no meeting whose id starts with \(prefix). Available:")
                    for candidate in meetings.prefix(10) {
                        print("  \(candidate.id.uuidString)  \(candidate.title)")
                    }
                    exit(1)
                }
                meeting = match
            } else {
                meeting = meetings[0]
            }

            let transcript = ((try? store.transcript(for: meeting.id)) ?? []).map(\.chunk)
            guard !transcript.isEmpty else {
                print("✗ \(meeting.title) has no transcript rows to write up")
                exit(1)
            }

            let settings = AppSettings.shared
            let templates = (try? store.templates()) ?? NoteTemplate.builtIns
            let template = templateName.flatMap { name in
                templates.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            }
                ?? templates.first { $0.id == meeting.templateID }
                ?? templates.first { $0.name == NoteTemplate.notulenRapat.name }
                ?? NoteTemplate.notulenRapat

            print("Write-up over a saved meeting")
            print("  meeting:  \(meeting.title)  [\(meeting.id.uuidString.prefix(8))]")
            print("  chunks:   \(transcript.count)")
            print("  notes:    \(meeting.notes.isEmpty ? "(none)" : "\(meeting.notes.count) characters")")
            print("  template: \(template.name)")
            print("  model:    \(settings.enhancementEndpoint.model)")
            print("")

            let input = Enhancer.Input(
                notes: meeting.notes,
                transcript: transcript,
                template: template,
                language: meeting.language,
                glossary: (try? store.glossary()) ?? Glossary(),
                meetingTitle: meeting.title,
                durationSeconds: meeting.duration
            )
            let apiKey = settings.enhancementEndpoint.keychainAccount
                .flatMap { KeychainStore.get($0) }

            // The write-up below is streamed straight to the file descriptor,
            // so the buffered `print` header has to be flushed first or it
            // lands underneath the thing it describes.
            fflush(stdout)

            let started = Date()
            var output = ""
            do {
                let stream = await Enhancer(client: LLMClient()).enhance(
                    input, endpoint: settings.enhancementEndpoint, apiKey: apiKey)
                for try await delta in stream {
                    output += delta
                    FileHandle.standardOutput.write(Data(delta.utf8))
                }
            } catch {
                print("\n✗ write-up failed: \(error.localizedDescription)")
                exit(1)
            }

            // The shape is the point of the change, so report it: a write-up
            // that came back as three paragraphs under two headings has not
            // done what the prompt asked, however good the prose is.
            let blocks = MarkdownBlock.parse(output)
            var headings = 0, points = 0, subPoints = 0, paragraphs = 0, longest = 0
            for block in blocks {
                switch block {
                case .heading: headings += 1
                case let .list(items):
                    points += items.filter { $0.depth == 0 }.count
                    subPoints += items.filter { $0.depth > 0 }.count
                case let .paragraph(text):
                    paragraphs += 1
                    longest = max(longest, text.count)
                default: break
                }
            }

            print(String(format: "\n\n--- %.1fs, %d characters", Date().timeIntervalSince(started), output.count))
            print("  headings:   \(headings)")
            print("  points:     \(points) top-level, \(subPoints) nested")
            print("  paragraphs: \(paragraphs)\(longest > 0 ? " (longest \(longest) characters)" : "")")
            exit(0)
        }

        // Not a semaphore, unlike the other diagnostics: this one reads
        // `AppSettings`, which is `@MainActor`, so blocking the main thread
        // would starve the very task being waited on. Running the run loop
        // keeps the main queue draining until the task calls `exit`.
        RunLoop.main.run()
    }
}
