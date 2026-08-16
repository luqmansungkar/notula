import Foundation

/// Side-by-side transcription comparison:
/// `Notula.app/Contents/MacOS/Notula --transcribe-test <file.wav> [--language id]`
///
/// This is the measurement that should decide the default engine and model, in
/// preference to any published WER figure. Benchmarks are read speech; meetings
/// are overlapping, accented, code-switched and recorded through a laptop mic.
/// The published gap between large-v3 and large-v3-turbo on Indonesian may not
/// survive contact with real audio in either direction — so run it and look.
enum TranscribeDiagnostic {
    static func run(path: String, language: TranscriptionLanguage) {
        let url = URL(filePath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            print("✗ no such file: \(path)")
            exit(1)
        }

        print("Transcription comparison")
        print("  file:     \(url.lastPathComponent)")
        print("  language: \(language.displayName)\n")

        let semaphore = DispatchSemaphore(value: 0)

        Task {
            guard let samples = loadWAV(url) else {
                print("✗ could not read \(url.lastPathComponent) — expected 16-bit PCM WAV")
                semaphore.signal()
                return
            }
            let seconds = Double(samples.count) / kTargetSampleRate
            print(String(format: "  loaded %.1fs of audio\n", seconds))

            // Whisper models first: they are the ones the default rides on.
            for model in WhisperModels.available.prefix(2) {
                await transcribe(
                    label: WhisperModels.displayName(model),
                    samples: samples,
                    engine: WhisperKitEngine(),
                    config: TranscriptionConfig(language: language, model: model)
                )
            }

            // Cloud engines only when a key is present, so the harness stays
            // useful offline instead of failing.
            if let key = KeychainStore.get("elevenlabs"), !key.isEmpty {
                await transcribe(
                    label: "ElevenLabs Scribe v2",
                    samples: samples,
                    engine: ElevenLabsEngine(apiKey: key),
                    config: TranscriptionConfig(language: language)
                )
            } else {
                print("── ElevenLabs Scribe v2 ── skipped (no API key in Keychain)\n")
            }

            if let key = KeychainStore.get("deepgram"), !key.isEmpty {
                await transcribe(
                    label: "Deepgram Nova-3",
                    samples: samples,
                    engine: DeepgramEngine(apiKey: key),
                    config: TranscriptionConfig(language: language)
                )
            } else {
                print("── Deepgram Nova-3 ── skipped (no API key in Keychain)\n")
            }

            print("Read these side by side. What matters for Indonesian meetings:")
            print("  · are English technical terms kept, or wrongly translated?")
            print("  · are names and product names spelled consistently?")
            print("  · does any engine hallucinate text over silence?")
            semaphore.signal()
        }

        semaphore.wait()
        exit(0)
    }

    private static func transcribe(
        label: String,
        samples: [Float],
        engine: any TranscriptionEngine,
        config: TranscriptionConfig
    ) async {
        print("── \(label) ──")
        let started = Date()

        // Segment exactly as live capture does. Feeding the whole file as one
        // blob measures something the app never actually does: it leaves silence
        // in (which is what Whisper hallucinates over) and denies the engine the
        // utterance boundaries it gets in production.
        let (stream, continuation) = AsyncStream<SpeechSegment>.makeStream()
        var segmenter = VoiceActivitySegmenter(source: .them)
        var segments: [SpeechSegment] = []
        for start in stride(from: 0, to: samples.count, by: 1600) {
            let slice = Array(samples[start..<min(start + 1600, samples.count)])
            segments += segmenter.append(slice)
        }
        if let tail = segmenter.finish() { segments.append(tail) }

        let speechSeconds = segments.reduce(0.0) { $0 + $1.duration }
        let total = Double(samples.count) / kTargetSampleRate
        print(String(format: "%d segments, %.0fs speech of %.0fs (%.0f%% silence removed)",
                     segments.count, speechSeconds, total, 100 * (1 - speechSeconds / total)))

        for segment in segments { continuation.yield(segment) }
        continuation.finish()

        var text = ""
        do {
            for try await chunk in engine.transcribe(segments: stream, config: config)
            where chunk.isFinal {
                text += chunk.text + " "
            }
        } catch {
            print("✗ \(error.localizedDescription)\n")
            return
        }

        let elapsed = Date().timeIntervalSince(started)
        let audioSeconds = Double(samples.count) / kTargetSampleRate
        print(String(format: "%.1fs to transcribe (%.1fx realtime)", elapsed, audioSeconds / max(elapsed, 0.001)))
        print(text.trimmingCharacters(in: .whitespacesAndNewlines))
        print("")
    }

    /// Minimal 16-bit PCM WAV reader, enough for the files this app writes.
    static func loadWAV(_ url: URL) -> [Float]? {
        guard let data = try? Data(contentsOf: url), data.count > 44 else { return nil }

        // Walk the chunk list rather than assuming a 44-byte header — some
        // writers insert LIST/INFO chunks before `data`.
        var offset = 12
        var dataRange: Range<Int>?
        while offset + 8 <= data.count {
            let id = String(bytes: data[offset..<offset + 4], encoding: .ascii) ?? ""
            let size = data[(offset + 4)..<(offset + 8)].withUnsafeBytes {
                Int($0.loadUnaligned(as: UInt32.self).littleEndian)
            }
            let body = offset + 8
            if id == "data" {
                dataRange = body..<min(body + size, data.count)
                break
            }
            offset = body + size + (size % 2)
        }

        guard let range = dataRange else { return nil }
        return stride(from: range.lowerBound, to: range.upperBound - 1, by: 2).map { i in
            let value = data[i..<i + 2].withUnsafeBytes {
                $0.loadUnaligned(as: Int16.self).littleEndian
            }
            return Float(value) / 32768
        }
    }
}
