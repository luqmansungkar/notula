import AVFoundation
import CoreAudio
import Foundation
import OSLog

/// Captures system audio output — everything the far end of the meeting says —
/// using the Core Audio process-tap API (macOS 14.2+).
///
/// Chosen over ScreenCaptureKit deliberately: no screen-recording permission, no
/// menu-bar recording indicator, and far less overhead for an audio-only need.
///
/// Four things about this API are easy to get wrong and each fails *silently*:
///
/// 1. The app must have a real signing identity. Unsigned builds never trigger
///    the `NSAudioCaptureUsageDescription` TCC prompt and capture pure silence.
/// 2. `AVAudioEngine` cannot be retargeted onto a tap-backed aggregate device.
///    We drive the aggregate with `AudioDeviceCreateIOProcIDWithBlock` directly.
/// 3. Passing `nil` as the IOProc dispatch queue silently fails on macOS. The
///    queue below is required, not decorative.
/// 4. `CATapDescription.isExclusive` is directional rather than a lock: combined
///    with an empty process list it means "tap everything", which reads
///    backwards. We use the explicit exclude-list initialiser instead so the
///    intent is unambiguous.
final class ProcessTapRecorder: @unchecked Sendable {
    private let log = Logger(subsystem: "dev.luqman.Notula", category: "ProcessTap")
    private let ioQueue = DispatchQueue(label: "dev.luqman.Notula.processTap.io", qos: .userInitiated)

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var isRunning = false

    /// The tap's native format, known only after the tap is created.
    private(set) var tapFormat: AVAudioFormat?

    /// Called on `ioQueue` with normalised 16 kHz mono samples.
    ///
    /// Deliberately not an `AVAudioPCMBuffer`: the buffer handed to the IOProc
    /// wraps memory Core Audio owns for the duration of the callback only.
    /// Resampling happens inline here so nothing outlives that window — passing
    /// the buffer to another thread or actor would read freed memory.
    private var onSamples: (@Sendable ([Float]) -> Void)?
    private var resampler: AudioResampler?

    deinit { try? stop() }

    func start(onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        guard !isRunning else { return }
        self.onSamples = onSamples

        let outputDeviceID = try CoreAudioProperties.defaultOutputDeviceID()
        let outputUID = try CoreAudioProperties.deviceUID(outputDeviceID)

        try createTap(excludingOwnProcess: true)
        let format = try readTapFormat()
        tapFormat = format
        try createAggregateDevice(outputUID: outputUID)
        try startIOProc(format: format)

        isRunning = true
        log.info("Process tap running at \(format.sampleRate, privacy: .public) Hz, \(format.channelCount, privacy: .public) ch")
    }

    func stop() throws {
        guard isRunning || aggregateID != kAudioObjectUnknown || tapID != kAudioObjectUnknown else { return }
        isRunning = false

        if let ioProcID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            self.ioProcID = nil
        }
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
        onSamples = nil
        resampler = nil
    }

    // MARK: - Setup

    private func createTap(excludingOwnProcess: Bool) throws {
        // Exclude ourselves so any sound Notula itself makes cannot feed back
        // into the meeting transcript. Note these are audio process object IDs,
        // not PIDs — hence the translation step.
        var excluded: [AudioObjectID] = []
        if excludingOwnProcess {
            let pid = ProcessInfo.processInfo.processIdentifier
            if let ownObject = try? CoreAudioProperties.processObjectID(forPID: pid) {
                excluded.append(ownObject)
            } else {
                // Not fatal: worst case we capture our own output too, which is
                // silence in practice since the app plays nothing.
                log.warning("Could not resolve own audio process object; tap will not exclude self")
            }
        }

        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        description.name = "Notula System Audio"
        description.uuid = UUID()
        description.isPrivate = true
        // The user must keep hearing the meeting; we are observing, not intercepting.
        description.muteBehavior = CATapMuteBehavior.unmuted

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        try checkCoreAudio("AudioHardwareCreateProcessTap") {
            AudioHardwareCreateProcessTap(description, &newTapID)
        }
        tapID = newTapID
    }

    private func readTapFormat() throws -> AVAudioFormat {
        let asbd: AudioStreamBasicDescription = try CoreAudioProperties.value(
            of: tapID, selector: kAudioTapPropertyFormat, label: "tap stream format"
        )
        var mutable = asbd
        guard let format = AVAudioFormat(streamDescription: &mutable) else {
            throw CoreAudioError.tapFormatUnavailable
        }
        return format
    }

    private func createAggregateDevice(outputUID: String) throws {
        let aggregateUID = UUID().uuidString
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Notula Capture",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            // Private: does not appear in Sound preferences or other apps.
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            // The real output device must remain the main sub-device, otherwise
            // audio stops reaching the user's speakers.
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: try tapUID(),
                ]
            ],
            kAudioAggregateDeviceTapAutoStartKey: true,
        ]

        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        try checkCoreAudio("AudioHardwareCreateAggregateDevice") {
            AudioHardwareCreateAggregateDevice(description as CFDictionary, &newAggregateID)
        }
        aggregateID = newAggregateID
    }

    private func tapUID() throws -> String {
        try CoreAudioProperties.stringValue(
            of: tapID, selector: kAudioTapPropertyUID, label: "tap UID"
        )
    }

    private func startIOProc(format: AVAudioFormat) throws {
        var newProcID: AudioDeviceIOProcID?

        // A real queue is mandatory here — passing nil silently fails on macOS.
        try checkCoreAudio("AudioDeviceCreateIOProcIDWithBlock") {
            AudioDeviceCreateIOProcIDWithBlock(&newProcID, aggregateID, ioQueue) {
                [weak self] _, inInputData, _, _, _ in
                guard let self, let handler = self.onSamples else { return }
                guard let buffer = AVAudioPCMBuffer(
                    pcmFormat: format,
                    bufferListNoCopy: inInputData,
                    deallocator: nil
                ) else { return }

                // Convert here, on the audio thread, while the buffer is still
                // valid. Only the resulting value type leaves this scope.
                if self.resampler == nil {
                    self.resampler = AudioResampler(inputFormat: buffer.format)
                }
                guard let samples = try? self.resampler?.resample(buffer),
                      !samples.isEmpty else { return }
                handler(samples)
            }
        }
        guard let newProcID else {
            throw CoreAudioError.osStatus("AudioDeviceCreateIOProcIDWithBlock returned no proc ID", -1)
        }
        ioProcID = newProcID

        try checkCoreAudio("AudioDeviceStart") {
            AudioDeviceStart(aggregateID, newProcID)
        }
    }
}
