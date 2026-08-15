import AVFoundation
import Foundation
import OSLog

/// Captures the local user's voice.
///
/// Unlike the system-audio path this is an ordinary `AVAudioEngine` input tap —
/// the process-tap restrictions do not apply to microphone input.
final class MicRecorder: @unchecked Sendable {
    private let log = Logger(subsystem: "dev.luqman.Notula", category: "Mic")
    private let engine = AVAudioEngine()
    private var isRunning = false

    deinit { stop() }

    /// Ask for microphone access. Throws if the user has denied it.
    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    /// Emits normalised 16 kHz mono samples.
    ///
    /// Converted inline for the same reason as the process tap: the tap buffer
    /// is only guaranteed valid inside the callback.
    func start(onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        guard !isRunning else { return }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            throw CoreAudioError.osStatus("Microphone reported a zero sample rate", -1)
        }

        let resampler = AudioResampler(inputFormat: format)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            guard let samples = try? resampler?.resample(buffer), !samples.isEmpty else { return }
            onSamples(samples)
        }

        engine.prepare()
        try engine.start()
        isRunning = true
        log.info("Microphone running at \(format.sampleRate, privacy: .public) Hz")
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
    }
}
