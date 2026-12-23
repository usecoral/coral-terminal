import Foundation

/// Which microphone to listen with. Saved by each app as a setting.
public enum InputChoice: Codable, Equatable, Hashable, Sendable {
    /// The system's input, unless it is Bluetooth and the Mac has a built-in microphone: then the built-in one.
    /// Keeps Bluetooth headphones in their high-quality mode: listening through their microphone switches them to
    /// the call profile, and everything else the person hears drops to call quality while they talk.
    case automatic
    /// Whatever macOS uses for input, Bluetooth or not.
    case systemDefault
    /// One device by its CoreAudio UID, when connected; else the default.
    case device(uid: String)
}

/// How an input device is connected.
public enum InputTransport: String, Codable, Equatable, Sendable {
    case builtIn, bluetooth, usb, other
}

/// A microphone the Mac can listen with.
public struct InputDevice: Equatable, Identifiable, Sendable {
    /// CoreAudio's `AudioDeviceID`: only valid while the device stays connected.
    public let deviceID: UInt32
    /// Stable across reconnects; what `InputChoice.device` saves.
    public let uid: String
    public let name: String
    public let transport: InputTransport
    public var id: String { uid }

    public init(deviceID: UInt32, uid: String, name: String, transport: InputTransport) {
        self.deviceID = deviceID
        self.uid = uid
        self.name = name
        self.transport = transport
    }

    /// The device `choice` picks among `devices`, given the system default. Nil only when there is none at all.
    /// Pure.
    public static func resolve(_ choice: InputChoice, devices: [InputDevice], systemDefault: InputDevice?)
        -> InputDevice? {
        switch choice {
        case .automatic:
            if let systemDefault, systemDefault.transport != .bluetooth { return systemDefault }
            return devices.first { $0.transport == .builtIn } ?? systemDefault ?? devices.first
        case .systemDefault:
            return systemDefault ?? devices.first
        case .device(let uid):
            return devices.first { $0.uid == uid } ?? systemDefault ?? devices.first
        }
    }
}

#if os(macOS)
import CoreAudio

/// The Mac's microphones, read from CoreAudio.
public enum InputDevices {
    /// Every device with at least one input channel.
    public static func all() -> [InputDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids.compactMap(device(_:))
    }

    /// The system's default input, when there is one.
    public static func systemDefault() -> InputDevice? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != 0 else { return nil }
        return device(id)
    }

    /// The device `choice` picks right now.
    public static func resolve(_ choice: InputChoice) -> InputDevice? {
        InputDevice.resolve(choice, devices: all(), systemDefault: systemDefault())
    }

    static func device(_ id: AudioDeviceID) -> InputDevice? {
        guard inputChannels(id) > 0, let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        let name = string(id, kAudioObjectPropertyName) ?? "Microphone"
        return InputDevice(deviceID: id, uid: uid, name: name, transport: transport(id))
    }

    private static func inputChannels(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func transport(_ id: AudioDeviceID) -> InputTransport {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return .other }
        switch value {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeUSB: return .usb
        default: return .other
        }
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// Calls `changed` on the main queue whenever a device is connected or disconnected, or the default input
    /// changes. Keep the returned token; `stop()` it (or drop it) to stop watching.
    public static func watch(_ changed: @escaping @Sendable @MainActor () -> Void) -> Watch {
        Watch(changed)
    }

    public final class Watch: @unchecked Sendable {
        private let block: AudioObjectPropertyListenerBlock
        private var addresses: [AudioObjectPropertyAddress]
        private var stopped = false
        private let lock = NSLock()

        init(_ changed: @escaping @Sendable @MainActor () -> Void) {
            block = { _, _ in Task { @MainActor in changed() } }
            addresses = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice].map {
                AudioObjectPropertyAddress(mSelector: $0, mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
            }
            for i in addresses.indices {
                AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addresses[i], .main, block)
            }
        }

        public func stop() {
            lock.lock()
            defer { lock.unlock() }
            guard !stopped else { return }
            stopped = true
            for i in addresses.indices {
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addresses[i], .main, block)
            }
        }

        deinit { stop() }
    }
}
#endif
