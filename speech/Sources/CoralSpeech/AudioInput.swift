@preconcurrency import AVFoundation
#if os(macOS)
import AudioToolbox
#endif

/// Where captured audio goes: called on the audio thread with each buffer, in the input's own format.
public typealias AudioSink = @Sendable (AVAudioPCMBuffer) -> Void

/// The microphone: an `AVAudioEngine` input tap, pinned to one device on the Mac. Reports loudness about 20 times a
/// second and tells its owner when the input changed under it (a device unplugged, the default switched, a
/// headset's profile changed), since the engine stops itself then.
@MainActor
final class AudioInput {
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    /// The device the tap is on, when known.
    private(set) var device: InputDevice?
    private(set) var format: AVAudioFormat?

    /// Starts listening on `device` (nil: the system default). Throws `SpeechError`.
    func start(device: InputDevice?, sink: @escaping AudioSink,
               level: @escaping @Sendable @MainActor (Float) -> Void,
               changed: @escaping @MainActor () -> Void) throws -> AVAudioFormat {
        stop()
        let engine = AVAudioEngine()
        #if os(macOS)
        // Before the first read of the input's format: it follows the device.
        var pinned = device
        if let device, let unit = engine.inputNode.audioUnit {
            var id = AudioDeviceID(device.deviceID)
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                              &id, UInt32(MemoryLayout<AudioDeviceID>.size))
            if status != noErr {
                NSLog("CoralSpeech: couldn't pick input %@ (%d); using the default", device.name, status)
                pinned = InputDevices.systemDefault()
            }
        }
        #else
        let pinned = device
        #endif
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw SpeechError.noMicrophone }

        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.makeTap(sink: sink, level: level))
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.engine === engine, self.inputGone else { return }
                changed()
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            throw SpeechError.audio(error.localizedDescription)
        }
        self.engine = engine
        self.device = pinned
        self.format = format
        return format
    }

    /// Whether a configuration change really took the input away. Pinning a device makes the engine post one
    /// change right after it starts while it keeps running (seen on macOS 27 with a USB microphone), and output
    /// changes post too: restarting on each of those loops forever. Only an engine that stopped, an input whose
    /// format changed, or a pinned device that is gone needs a restart.
    private var inputGone: Bool {
        guard let engine, let format else { return false }
        if !engine.isRunning { return true }
        if engine.inputNode.outputFormat(forBus: 0) != format { return true }
        #if os(macOS)
        if let device, !InputDevices.all().contains(where: { $0.uid == device.uid }) { return true }
        #endif
        return false
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
        format = nil
    }

    /// Built outside the main actor: the tap runs on the realtime audio thread, and a closure written inside this
    /// main-actor class would be main-actor isolated, which Swift 6 checks at run time (a crash on the first buffer).
    private nonisolated static func makeTap(sink: @escaping AudioSink,
                                            level: @escaping @Sendable @MainActor (Float) -> Void) -> AVAudioNodeTapBlock {
        let meter = LevelThrottle()
        return { buffer, _ in
            sink(buffer)
            guard meter.due(), let data = buffer.floatChannelData?[0] else { return }
            let value = Loudness.level(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
            Task { @MainActor in level(value) }
        }
    }

    /// True at most every 50 ms; shared with the audio thread.
    private final class LevelThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var last: UInt64 = 0

        func due() -> Bool {
            let now = DispatchTime.now().uptimeNanoseconds
            lock.lock()
            defer { lock.unlock() }
            guard now &- last >= 50_000_000 else { return false }
            last = now
            return true
        }
    }
}
