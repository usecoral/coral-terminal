import CryptoKit
import Darwin
import Foundation
import os
import Security
import TerminalKit

/// Lets a socket host's exec hand-off (L6) be trusted in Release (T8.2). The agent's host proves itself by launchd's
/// record (`ExecHandOff.isLaunchdJob`), but a socket host has no launchd job: any same-user process could start our
/// signed host binary with `--resume-fd` and a state of its own making (PTYs it also holds), and a restored window
/// would then type into them. So the image before the exec seals the state with a key from the login keychain that
/// only our signed host can read silently (the item's access list trusts the host's designated requirement), and the
/// new image takes the sessions only when the seal holds.
///
/// The key is read when a socket host starts, never at the exec: by then an update may have deleted the old bundle, and
/// macOS can no longer tell which program the old image is (found 2026-11-09: its code can't even be looked up).
enum ExecSeal {
    static let account = "exec-seal"
    static let keyBytes = 32
    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "pty-host")

    /// What a seal covers besides the state: what it is for, and the pid the exec keeps, so a seal made in one process
    /// is worth nothing in another.
    static func seal(_ payload: Data, pid: pid_t, key: SymmetricKey) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message(payload, pid: pid), using: key))
    }

    static func holds(_ seal: Data?, payload: Data, pid: pid_t, key: SymmetricKey) -> Bool {
        guard let seal, seal.count == SHA256.byteCount else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(seal, authenticating: message(payload, pid: pid), using: key)
    }

    private static func message(_ payload: Data, pid: pid_t) -> Data {
        var message = Data("coral-pty-host exec seal 1\0".utf8)
        withUnsafeBytes(of: pid.littleEndian) { message.append(contentsOf: $0) }
        message.append(payload)
        return message
    }

    /// The argument that makes a host print `fingerprint` of the key it reads for the service that follows, and exit.
    static let checkArgument = "--print-exec-seal-check"

    /// What proves two images read the same key without showing it: the seal of a fixed message no state can begin
    /// with, so asking a host for it never seals anything else.
    static func fingerprint(_ key: SymmetricKey) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: Data("coral-pty-host exec seal key check 1".utf8), using: key)
        return Data(code).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether the binary at `path` reads the same key from the keychain on its own (it runs for a moment and exits),
    /// so the image it becomes can take the sealed state back: one that can't (a prompt, a locked keychain, an access
    /// list that doesn't trust it) would end every session. Never waits more than `timeout` for it.
    static func newBinaryReadsKey(binary path: String, service: String, key: SymmetricKey,
                                  timeout: TimeInterval = 5) -> Bool {
        let pipe = Pipe()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = [checkArgument, service]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in done.signal() }
        do {
            try task.run()
        } catch {
            return false
        }
        guard done.wait(timeout: .now() + timeout) == .success else {
            task.terminate()
            log.error("The new binary didn't read the exec seal key in time")
            return false
        }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return task.terminationStatus == 0
            && output.trimmingCharacters(in: .whitespacesAndNewlines) == fingerprint(key)
    }

    /// The keychain item's service: the bundle's host agent label, so a dev build's item (trusting its own signature)
    /// is never the one the installed app's host reads.
    static func service(bundlePath: String) -> String {
        HostAgent(bundlePath: bundlePath)?.label ?? HostAgent.releaseLabel
    }

    /// The key from the login keychain; with `create`, made and stored the first time. Nil when the keychain can't be
    /// read (locked, no GUI session, the item's owner changed): then this host's sessions can't move in place.
    static func key(service: String, create: Bool) -> SymmetricKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, data.count == keyBytes {
            return SymmetricKey(data: data)
        }
        guard create, status == errSecItemNotFound else {
            log.error("No exec seal key from the keychain (\(status, privacy: .public))")
            return nil
        }
        var bytes = [UInt8](repeating: 0, count: keyBytes)
        guard SecRandomCopyBytes(kSecRandomDefault, keyBytes, &bytes) == errSecSuccess else { return nil }
        let data = Data(bytes)
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "Coral Terminal session host",
            kSecValueData as String: data,
        ]
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else {
            log.error("Couldn't store the exec seal key (\(added, privacy: .public))")
            return nil
        }
        return SymmetricKey(data: data)
    }
}
