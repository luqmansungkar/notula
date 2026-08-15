import AVFoundation
import Foundation

/// Converts arbitrary capture formats to the mono 16 kHz Float32 that every
/// transcription engine we target expects.
///
/// The tap delivers whatever the output device runs at (typically 48 kHz
/// stereo) and the microphone delivers its own rate; both are normalised here so
/// nothing downstream has to care about the source format.
final class AudioResampler {
    private let converter: AVAudioConverter
    let outputFormat: AVAudioFormat

    init?(inputFormat: AVAudioFormat) {
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: kTargetSampleRate,
            channels: 1,
            interleaved: false
        ) else { return nil }
        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            return nil
        }
        // Mixing rather than truncating to channel 0: a participant panned hard
        // right would otherwise vanish from the transcript entirely.
        converter.downmix = true
        self.converter = converter
        self.outputFormat = outputFormat
    }

    /// Convert one buffer, returning mono 16 kHz samples in [-1, 1].
    ///
    /// Returns an empty array when the converter needs more input before it can
    /// produce output, which is normal and not an error.
    func resample(_ input: AVAudioPCMBuffer) throws -> [Float] {
        let ratio = outputFormat.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 64
        guard capacity > 0,
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity)
        else { return [] }

        var conversionError: NSError?

        // AVAudioConverter's input block is typed @Sendable but is in fact
        // invoked synchronously on this thread before `convert` returns. The box
        // carries the buffer across that annotation without pretending the
        // buffer itself is Sendable, and doubles as the "already supplied" flag.
        let pending = PendingInput(input)
        let status = converter.convert(to: output, error: &conversionError) { _, statusPtr in
            guard let buffer = pending.take() else {
                statusPtr.pointee = .noDataNow
                return nil
            }
            statusPtr.pointee = .haveData
            return buffer
        }

        if let conversionError { throw conversionError }
        guard status != .error, output.frameLength > 0,
              let channel = output.floatChannelData?[0]
        else { return [] }

        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}

/// Hands a single buffer to `AVAudioConverter`'s `@Sendable` input block.
///
/// Unchecked rather than genuinely concurrent: the block runs synchronously
/// inside `convert(to:error:withInputFrom:)`, so there is never a second thread
/// to race with.
private final class PendingInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    /// Returns the buffer once, then nil forever after.
    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}
