import CoreAudio
import Foundation

enum CoreAudioProperty {
    static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    static func integer<Value: FixedWidthInteger>(
        _ type: Value.Type,
        _ selector: AudioObjectPropertySelector,
        of objectID: AudioObjectID,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> Value? {
        var address = self.address(selector, scope: scope)
        var size = UInt32(MemoryLayout<Value>.size)
        var value = Value.zero
        let status = withUnsafeMutableBytes(of: &value) { buffer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, buffer.baseAddress!)
        }
        return status == noErr ? value : nil
    }

    static func string(
        _ selector: AudioObjectPropertySelector,
        of objectID: AudioObjectID,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> String? {
        var address = self.address(selector, scope: scope)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutableBytes(of: &value) { buffer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func objectIDs(
        _ selector: AudioObjectPropertySelector,
        of objectID: AudioObjectID = Self.systemObject
    ) -> [AudioObjectID] {
        var address = self.address(selector)
        var size = self.dataSize(selector, of: objectID)
        guard size > 0 else { return [] }

        let stride = MemoryLayout<AudioObjectID>.size
        var objectIDs = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &objectIDs) == noErr else {
            return []
        }
        return Array(objectIDs.prefix(Int(size) / stride))
    }

    static func dataSize(
        _ selector: AudioObjectPropertySelector,
        of objectID: AudioObjectID,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32 {
        var address = self.address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &address, 0, nil, &size) == noErr else { return 0 }
        return size
    }

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}
