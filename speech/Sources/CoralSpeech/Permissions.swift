@preconcurrency import AVFoundation
@preconcurrency import Speech
#if os(macOS)
import AppKit
#endif

/// Microphone and speech recognition permission.
enum SpeechPermissions {
    /// Asks when not yet answered. Throws `SpeechError.micDenied` or `.speechDenied`.
    static func authorize() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw SpeechError.micDenied }
        default:
            throw SpeechError.micDenied
        }
        var speech = SFSpeechRecognizer.authorizationStatus()
        if speech == .notDetermined { speech = await requestSpeech() }
        guard speech == .authorized else { throw SpeechError.speechDenied }
    }

    private nonisolated static func requestSpeech() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    #if os(macOS)
    /// macOS asks on behalf of the *responsible* app. Launched from a shell, that's the terminal, and TCC kills the
    /// app outright if the terminal's Info.plist lacks a usage string (Warp has no speech one), so check first.
    static func responsibleAppMissingUsage() -> Bool {
        typealias Responsible = @convention(c) (pid_t) -> pid_t
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return false }
        let pid = unsafeBitCast(symbol, to: Responsible.self)(getpid())
        guard pid != getpid() else { return false }
        guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL ?? enclosingApp(of: pid),
              let info = Bundle(url: url)?.infoDictionary else { return true }
        return info["NSMicrophoneUsageDescription"] == nil || info["NSSpeechRecognitionUsageDescription"] == nil
    }

    private static func enclosingApp(of pid: pid_t) -> URL? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        var url = URL(fileURLWithPath: String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
        while url.path != "/" {
            if url.pathExtension == "app" { return url }
            url.deleteLastPathComponent()
        }
        return nil
    }
    #endif
}
