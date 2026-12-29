import CoreAudio
import Foundation

struct MicrophoneDevice: Equatable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum MicrophoneDevices {
    static func inputDevices() -> [MicrophoneDevice] {
        CoreAudioProperty.objectIDs(kAudioHardwarePropertyDevices).compactMap { deviceID in
            guard CoreAudioProperty.dataSize(
                kAudioDevicePropertyStreams,
                of: deviceID,
                scope: kAudioDevicePropertyScopeInput
            ) > 0,
                let uid = CoreAudioProperty.string(kAudioDevicePropertyDeviceUID, of: deviceID),
                let name = CoreAudioProperty.string(kAudioObjectPropertyName, of: deviceID)
            else {
                return nil
            }
            return MicrophoneDevice(id: deviceID, uid: uid, name: name)
        }
    }

    static func defaultInputDeviceID() -> AudioDeviceID? {
        CoreAudioProperty.integer(
            AudioDeviceID.self,
            kAudioHardwarePropertyDefaultInputDevice,
            of: CoreAudioProperty.systemObject
        )
    }
}

enum MicrophoneDeviceMatcher {
    static func device(named name: String, in devices: [MicrophoneDevice]) -> MicrophoneDevice? {
        devices.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
            ?? devices.first { $0.name.localizedCaseInsensitiveContains(name) }
            ?? devices.first { name.localizedCaseInsensitiveContains($0.name) }
    }
}

enum ChromeMicrophoneLabel {
    private static let defaultPrefixes = ["Default - ", "Communications - "]

    static func deviceName(from label: String) -> String {
        var name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if let prefix = self.defaultPrefixes.first(where: { name.hasPrefix($0) }) {
            name.removeFirst(prefix.count)
        }
        let deviceKindSuffix = /\s+\((?:Built-in|Bluetooth|Virtual|Aggregate|[0-9a-fA-F]{4}:[0-9a-fA-F]{4})\)$/
        return name.replacing(deviceKindSuffix, with: "")
    }
}
