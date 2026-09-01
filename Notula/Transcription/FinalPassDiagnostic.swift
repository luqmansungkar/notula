import Foundation

/// Runs the final pass over a meeting's saved audio, exactly as a retry does:
/// `Notula.app/Contents/MacOS/Notula --final-pass-test <audio-dir> [--engine elevenLabs]`
///
/// This path had no harness, and it needed one. `supportsFinalPass` lived only
/// in a protocol extension while engines were held as `any TranscriptionEngine`,
/// so every call dispatched statically to the default `false` and the entire
/// second pass silently did nothing — with the setting switched on, the log
/// line printed, and a transcript that was simply the live one. Nothing about
/// the app's behaviour said so.
enum FinalPassDiagnostic {
    static func run(directory: String, engine choice: EngineChoice) {
        let url = URL(filePath: directory)
        let files = FinalPassRunner.audioFiles(in: url)
        guard !files.isEmpty else {
            print("✗ no system.wav or mic.wav in \(url.path)")
            exit(1)
        }

        print("Final pass over saved audio")
        print("  directory: \(url.lastPathComponent)")
        print("  engine:    \(choice.displayName)")
        for file in files {
            let size = (try? FileManager.default.attributesOfItem(atPath: file.url.path)[.size] as? Int) ?? 0
            print(String(format: "  %@: %@ (%.1f MB)",
                         file.source == .me ? "mic   " : "system",
                         file.url.lastPathComponent,
                         Double(size ?? 0) / 1_048_576))
        }
        print("")

        let semaphore = DispatchSemaphore(value: 0)

        Task {
            defer { semaphore.signal() }
            do {
                let engine = try EngineFactory.make(choice)
                // The check that was silently false for the entire life of the
                // feature. Print it rather than only acting on it.
                print("  supportsFinalPass (through `any TranscriptionEngine`): \(engine.supportsFinalPass)")
                guard engine.supportsFinalPass else {
                    print("✗ engine reports it cannot run a final pass — dispatch is broken again")
                    exit(1)
                }

                let started = Date()
                let chunks = try await FinalPassRunner.run(
                    engine: engine,
                    audioDirectory: url,
                    config: TranscriptionConfig(language: .indonesian),
                    glossary: (try? MeetingStore.shared.glossary()) ?? Glossary()
                )
                let elapsed = Date().timeIntervalSince(started)

                print(String(format: "\n✓ %d chunks in %.1fs\n", chunks.count, elapsed))
                for chunk in chunks.prefix(40) {
                    let who = chunk.speaker ?? (chunk.source == .me ? "Me" : "Them")
                    print(String(format: "  [%6.1f] %@: %@", chunk.startTime, who, chunk.text))
                }
                if chunks.count > 40 { print("  … \(chunks.count - 40) more") }
            } catch {
                print("✗ final pass failed: \(error.localizedDescription)")
                exit(1)
            }
        }

        semaphore.wait()
        exit(0)
    }
}
