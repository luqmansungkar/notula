import CoreAudio
import Foundation

enum CoreAudioError: LocalizedError {
    case osStatus(String, OSStatus)
    case noDefaultOutputDevice
    case tapFormatUnavailable

    var errorDescription: String? {
        switch self {
        case let .osStatus(what, status):
            "\(what) failed with OSStatus \(status) (\(Self.fourCC(status)))"
        case .noDefaultOutputDevice:
            "No default audio output device is available."
        case .tapFormatUnavailable:
            "The process tap did not report a stream format."
        }
    }

    /// Core Audio error codes are usually packed four-character codes, which are
    /// far easier to look up than the signed integer.
    private static func fourCC(_ status: OSStatus) -> String {
        let value = UInt32(bitPattern: status)
        let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
        guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return "—" }
        return String(bytes: bytes, encoding: .ascii) ?? "—"
    }
}

@discardableResult
func checkCoreAudio(_ what: String, _ body: () -> OSStatus) throws -> OSStatus {
    let status = body()
    guard status == noErr else { throw CoreAudioError.osStatus(what, status) }
    return status
}

enum CoreAudioProperties {
    /// Read a fixed-size property value from a Core Audio object.
    static func value<T>(
        of objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        as type: T.Type = T.self,
        label: String
    ) throws -> T {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: element
        )
        var size = UInt32(MemoryLayout<T>.size)
        let result = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { result.deallocate() }

        try checkCoreAudio("Reading \(label)") {
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, result)
        }
        return result.pointee
    }

    /// Read a CFString-backed property (device UIDs, names) as a Swift String.
    static func stringValue(
        of objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        label: String
    ) throws -> String {
        let cfString: CFString = try value(
            of: objectID, selector: selector, scope: scope, as: CFString.self, label: label
        )
        return cfString as String
    }

    /// The device the user is currently listening through. The tap must be
    /// anchored to this device, and the aggregate must carry it as the main
    /// sub-device so audio still reaches the speakers.
    static func defaultOutputDeviceID() throws -> AudioObjectID {
        let deviceID: AudioObjectID = try value(
            of: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            label: "default output device"
        )
        guard deviceID != kAudioObjectUnknown else {
            throw CoreAudioError.noDefaultOutputDevice
        }
        return deviceID
    }

    static func deviceUID(_ deviceID: AudioObjectID) throws -> String {
        try stringValue(
            of: deviceID, selector: kAudioDevicePropertyDeviceUID, label: "device UID"
        )
    }
}

extension CoreAudioProperties {
    /// Translate a Unix process ID into the `AudioObjectID` Core Audio uses to
    /// identify that process.
    ///
    /// Easy to miss: `CATapDescription`'s exclude/include lists take *audio
    /// process object IDs*, not PIDs. Passing a raw PID compiles once bridged
    /// through NSNumber and then silently excludes the wrong process — or
    /// nothing at all — leaving the app's own output in the meeting transcript.
    static func processObjectID(forPID pid: pid_t) throws -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var inputPID = pid
        var objectID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)

        try checkCoreAudio("Translating PID \(pid) to an audio process object") {
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<pid_t>.size),
                &inputPID,
                &size,
                &objectID
            )
        }
        return objectID
    }
}
