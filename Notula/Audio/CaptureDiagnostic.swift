import AVFoundation
import Foundation

/// Headless capture check: `Notula.app/Contents/MacOS/Notula --capture-test [seconds]`
///
/// Exists because the M1 gate — "is the process tap actually producing audio?"
/// — has a failure mode that looks exactly like success: a wrongly signed or
/// unpermitted tap returns a steady stream of perfectly valid, perfectly silent
/// buffers. Callback counts alone therefore prove nothing, so this reports
/// signal levels and writes WAVs you can listen to.
enum CaptureDiagnostic {
    static func run(seconds: Double) {
        // Fixed location so the caller can find the report when launched via
        // `open -a`, where stdout goes nowhere.
        let output = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".notula-capture-test")

        try? FileManager.default.removeItem(at: output)
        print("Notula capture diagnostic")
        print("  duration: \(Int(seconds))s")
        print("  output:   \(output.path)\n")

        let semaphore = DispatchSemaphore(value: 0)

        Task {
            let granted = await MicRecorder.requestAccess()
            print(granted
                ? "✓ microphone permission granted"
                : "✗ microphone permission DENIED — mic stream will be silent")

            let service = AudioCaptureService()
            let stats = Stats()

            do {
                let segments = try await service.start(options: .init(audioDirectory: output))
                print("✓ capture started — play audio in another app and talk\n")

                let collector = Task {
                    for await segment in segments {
                        await stats.record(segment)
                    }
                }

                try? await Task.sleep(for: .seconds(seconds))
                await service.stop()
                collector.cancel()

                await stats.report(directory: output)
            } catch {
                print("✗ capture failed: \(error.localizedDescription)")
                print("\nIf this mentions a signing or permission problem, the app")
                print("must be signed with a real identity — unsigned builds never")
                print("trigger the audio-capture prompt and record pure silence.")
            }
            semaphore.signal()
        }

        semaphore.wait()
        exit(0)
    }

    /// Per-source signal levels. Peak matters more than segment count here:
    /// a silent tap still emits buffers, it just emits zeros.
    private actor Stats {
        private var segments: [AudioSource: Int] = [:]
        private var peak: [AudioSource: Float] = [:]
        private var duration: [AudioSource: TimeInterval] = [:]

        func record(_ segment: SpeechSegment) {
            segments[segment.source, default: 0] += 1
            duration[segment.source, default: 0] += segment.duration
            let localPeak = segment.samples.reduce(Float(0)) { max($0, abs($1)) }
            peak[segment.source] = max(peak[segment.source] ?? 0, localPeak)
        }

        /// Peak of everything captured, VAD notwithstanding. Segment-only peaks
        /// cannot tell "the tap produced silence" from "the tap produced audio
        /// the segmenter rejected", and those need completely different fixes.
        func rawLevels(directory: URL) -> [AudioSource: (peak: Float, seconds: Double)] {
            var result: [AudioSource: (Float, Double)] = [:]
            for (source, name) in [(AudioSource.them, "system.wav"), (.me, "mic.wav")] {
                let url = directory.appending(path: name)
                guard let samples = TranscribeDiagnostic.loadWAV(url) else { continue }
                let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
                result[source] = (peak, Double(samples.count) / kTargetSampleRate)
            }
            return result
        }

        func report(directory: URL) {
            var lines: [String] = ["── results ──────────────────────────────"]
            let raw = rawLevels(directory: directory)

            for source in AudioSource.allCases {
                let label = source == .me ? "microphone (me)   " : "system audio (them)"
                let count = segments[source] ?? 0
                let speechSeconds = duration[source] ?? 0
                let captured = raw[source]
                let rawPeak = captured?.peak ?? 0
                let rawDB = rawPeak > 0 ? 20 * log10(rawPeak) : -Float.infinity

                lines.append(String(
                    format: "%@  captured %5.1fs  raw peak %6.1f dBFS  %2d segments  %4.1fs speech",
                    label, captured?.seconds ?? 0, rawDB, count, speechSeconds))

                if (captured?.seconds ?? 0) < 1 {
                    lines.append("    ✗ almost nothing captured — the recorder never started")
                } else if rawPeak == 0 {
                    lines.append("    ✗ CAPTURED PURE SILENCE — every sample is zero.")
                    if source == .them {
                        lines.append("      The tap is running but macOS is feeding it nothing.")
                        lines.append("      Almost always TCC: launch the .app through LaunchServices")
                        lines.append("      (open -a), not by exec'ing the binary — run directly from a")
                        lines.append("      shell, the prompt is attributed to the terminal instead.")
                        lines.append("      Then check Privacy & Security › Screen & System Audio Recording.")
                    } else {
                        lines.append("      Check Privacy & Security › Microphone.")
                    }
                } else if rawPeak < 0.001 {
                    lines.append("    ⚠︎ signal present but extremely quiet")
                } else if count == 0 {
                    lines.append("    ⚠︎ audio captured but no speech segments — VAD rejected it")
                } else {
                    lines.append("    ✓ healthy")
                }
            }
            for line in lines { print(line) }

            print("\nWAVs written to:")
            for name in ["system.wav", "mic.wav"] {
                let url = directory.appending(path: name)
                let size = (try? FileManager.default
                    .attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                print(String(format: "  %-11s %6.1f KB", (name as NSString).utf8String!, Double(size ?? 0) / 1024))
            }
            print("\nListen to both. system.wav must contain the other app's audio;")
            print("mic.wav must contain only your voice, with no bleed from it.")
            print("  open \(directory.path)")

            // Written to disk as well, because launching via `open -a` (which
            // is what makes the TCC prompt appear at all) detaches stdout.
            let report = (lines + ["", "WAVs in \(directory.path)"]).joined(separator: "\n")
            try? report.write(
                to: directory.appending(path: "report.txt"), atomically: true, encoding: .utf8)
            print("\nreport also written to \(directory.path)/report.txt")
        }
    }
}
