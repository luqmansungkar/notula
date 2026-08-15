import Foundation

/// Writes mono 16 kHz Float32 samples to a 16-bit PCM WAV file.
///
/// Primarily the M1 verification gate — being able to open the two captured
/// streams in any audio player and listen to them is the only trustworthy way to
/// confirm the tap is healthy and that system audio is not bleeding into the
/// microphone. It doubles as the meeting's archived audio.
final class WAVWriter {
    private let handle: FileHandle
    private var samplesWritten: Int = 0
    private let sampleRate: Int

    init(url: URL, sampleRate: Int = Int(kTargetSampleRate)) throws {
        self.sampleRate = sampleRate
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        // Placeholder header; sizes are patched in `close()` once known.
        try handle.write(contentsOf: Self.header(sampleRate: sampleRate, sampleCount: 0))
    }

    func append(_ samples: [Float]) throws {
        var pcm = [UInt8]()
        pcm.reserveCapacity(samples.count * 2)
        for sample in samples {
            let clamped = max(-1, min(1, sample))
            let value = Int16(clamped * 32767)
            pcm.append(UInt8(truncatingIfNeeded: value))
            pcm.append(UInt8(truncatingIfNeeded: value >> 8))
        }
        try handle.write(contentsOf: pcm)
        samplesWritten += samples.count
    }

    func close() throws {
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Self.header(sampleRate: sampleRate, sampleCount: samplesWritten))
        try handle.close()
    }

    private static func header(sampleRate: Int, sampleCount: Int) -> Data {
        let dataBytes = sampleCount * 2
        var data = Data()
        func appendString(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
        func appendUInt32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func appendUInt16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }

        appendString("RIFF")
        appendUInt32(UInt32(36 + dataBytes))
        appendString("WAVE")
        appendString("fmt ")
        appendUInt32(16)                                  // PCM chunk size
        appendUInt16(1)                                   // PCM
        appendUInt16(1)                                   // mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate * 2))              // byte rate
        appendUInt16(2)                                   // block align
        appendUInt16(16)                                  // bits per sample
        appendString("data")
        appendUInt32(UInt32(dataBytes))
        return data
    }
}
