import CryptoKit
import Foundation

/// The key a session's shell signs its reports with: an HMAC of the session id under a secret this user's hosts share
/// (`shell-key` in the guard folder, 0600), so a host after an update or a hand-over (T0.13) knows the key of a shell
/// it didn't start. The threat is bytes a program prints, which can't read files; a program that runs as the user
/// could read the secret, but could as well write the user's history file.
enum ShellKey {
    /// The variable the shell reads its key from, then unsets.
    static let environmentKey = "CORAL_TERMINAL_SHELL_KEY"
    static let fileName = "shell-key"

    /// The shared secret, made on first use; nil when the guard folder can't hold it (no suggestions then).
    @MainActor static let secret: SymmetricKey? = {
        #if DEBUG
        // The tests' hosts keep it in their scratch folder, never in the person's own guard folder.
        let environment = ProcessInfo.processInfo.environment
        if let folder = environment[testFolderKey] { return load(folder: folder) }
        // A host the tests started (it inherits their environment) without one has no key.
        if environment["XCTestConfigurationFilePath"] != nil { return nil }
        #endif
        guard let folder = Session.hooksFolder else { return nil }
        return load(folder: folder)
    }()

    /// Debug: the folder a test's host keeps the secret in.
    static let testFolderKey = "CORAL_TERMINAL_TEST_SHELL_KEY_FOLDER"

    static func load(folder: String) -> SymmetricKey? {
        let path = folder + "/" + fileName
        if let data = readSecret(path), data.count == 32 { return SymmetricKey(data: data) }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        // O_EXCL: two hosts starting at once agree on whichever wrote first.
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd >= 0 {
            let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            close(fd)
            if written != bytes.count { unlink(path) }
        }
        guard let data = readSecret(path), data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    /// Reads the file only when it is a plain file this user owns that nobody else can read.
    private static func readSecret(_ path: String) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_size == 32 else { return nil }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard Darwin.read(fd, &bytes, 32) == 32 else { return nil }
        return Data(bytes)
    }

    /// The session's key: 32 hex characters.
    static func token(for session: UUID, secret: SymmetricKey) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(session.uuidString.utf8), using: secret)
        return mac.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor static func token(for session: UUID) -> String? {
        secret.map { token(for: session, secret: $0) }
    }
}
