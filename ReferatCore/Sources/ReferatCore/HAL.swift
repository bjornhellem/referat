import CoreAudio
import Foundation

public enum HAL {
    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func check(_ status: OSStatus, _ what: String) throws {
        guard status != noErr else { return }
        let code = withUnsafeBytes(of: status.bigEndian) { b in
            b.allSatisfy { $0 >= 32 && $0 < 127 } ? "'\(String(decoding: b, as: UTF8.self))'" : "\(status)"
        }
        throw ReferatError("\(what) feilet (\(code))")
    }

    static func get<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> T {
        var a = address(selector, scope), value = initial, size = UInt32(MemoryLayout<T>.size)
        try withUnsafeMutablePointer(to: &value) {
            try check(AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0), "Lesing av lydegenskap")
        }
        return value
    }

    static func ids(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> [AudioObjectID] {
        var a = address(selector, scope), size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size), "Lesing av lydobjekter")
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard !list.isEmpty else { return [] }
        try check(AudioObjectGetPropertyData(id, &a, 0, nil, &size, &list), "Lesing av lydobjekter")
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        guard let s = try? get(id, selector, nil as Unmanaged<CFString>?) else { return nil }
        return s.takeRetainedValue() as String
    }

    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func defaultInput() -> AudioDeviceID? {
        let d = (try? get(system, kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0))) ?? 0
        return d == kAudioObjectUnknown ? nil : d
    }

    static func name(_ device: AudioObjectID) -> String { string(device, kAudioObjectPropertyName) ?? "ukjent enhet" }

    public static func nowNs() -> UInt64 { AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()) }
}

final class PropertyListener {
    private let id: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock

    init(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, queue: DispatchQueue, _ action: @escaping () -> Void) {
        self.id = id; self.queue = queue
        address = HAL.address(selector)
        block = { _, _ in action() }
        AudioObjectAddPropertyListenerBlock(id, &address, queue, block)
    }

    deinit { AudioObjectRemovePropertyListenerBlock(id, &address, queue, block) }
}
