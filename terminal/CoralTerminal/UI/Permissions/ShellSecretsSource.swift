import Foundation
import Observation

/// Where the secret pages (I2, Figma C2d to C2g) find, change, remove and put back a secret: the user's terminal
/// settings (`ShellSecrets`), or the sample's (`SampleShellSecrets`), which never touches a file. Nonisolated and
/// async, so the file work runs off the main actor.
protocol ShellSecretsSource: Sendable {
    /// Where `name` is set, and whether Coral can change it there.
    func locate(_ name: String) async -> ShellSecretState
    /// Writes `value` in place of the line's old value. The value is never kept.
    func replace(_ line: ShellSecretLine, with value: String) async throws
    /// Takes the line out, keeping a copy to put back.
    func remove(_ line: ShellSecretLine) async throws -> RemovedSecret
    /// Every removed line that can be put back, newest first.
    func removed() async -> [RemovedSecret]
    /// Puts a removed line back.
    func putBack(_ removed: RemovedSecret) async throws
    /// Deletes a removed line's copy; it can't be put back after this.
    func forget(_ removed: RemovedSecret) async
}

extension ShellSecrets: ShellSecretsSource {}

/// What the secret pages and the Connections list know about the secrets Coral can change: each name's place in
/// the terminal settings as last looked up, and the removed ones. Every change goes through here, so C1 and C2
/// see it at once. One for this Mac and one for the sample, picked like `PermissionsStore`. The source works off
/// the main actor; what it finds is published here, on it.
@MainActor
@Observable
final class ShellSecretsCenter {
    @ObservationIgnored let source: any ShellSecretsSource
    /// Each name's state, as `refresh` last found it.
    private var states: [String: ShellSecretState] = [:]
    /// The removed secrets, newest first.
    private(set) var removed: [RemovedSecret] = []
    /// Bumped by each look-up, so an older one that ends late never overwrites a newer one's answer.
    @ObservationIgnored private var lookups: [String: Int] = [:]
    @ObservationIgnored private var listings = 0

    init(source: any ShellSecretsSource) {
        self.source = source
        Task { await reloadRemoved() }
    }

    /// The user's terminal settings.
    static let app = ShellSecretsCenter(source: ShellSecrets())
    /// The sample's, in memory only. Picked whenever the sample connections show.
    static let sample = ShellSecretsCenter(source: SampleShellSecrets.shared)

    static func center(sample: Bool) -> ShellSecretsCenter { sample ? .sample : .app }

    /// The newest removed copy of `name`, if any.
    func removed(_ name: String) -> RemovedSecret? {
        removed.first { $0.name == name }
    }

    /// `name`'s state as last looked up; nil before the first `refresh`.
    func state(_ name: String) -> ShellSecretState? { states[name] }

    /// Looks `name` up again, and the removed list with it.
    func refresh(_ name: String) async {
        let lookup = lookups[name, default: 0] + 1
        lookups[name] = lookup
        let source = source
        let state = await Self.off { await source.locate(name) }
        if lookups[name] == lookup, states[name] != state { states[name] = state }
        await reloadRemoved()
    }

    /// Reads the removed list again.
    func reloadRemoved() async {
        listings += 1
        let listing = listings
        let source = source
        let list = await Self.off { await source.removed() }
        if listings == listing, removed != list { removed = list }
    }

    func replace(_ line: ShellSecretLine, with value: String) async throws {
        let source = source
        do {
            try await Self.offThrowing { try await source.replace(line, with: value) }
        } catch {
            await refresh(line.name)
            throw error
        }
        await refresh(line.name)
    }

    @discardableResult
    func remove(_ line: ShellSecretLine) async throws -> RemovedSecret {
        let source = source
        let removed: RemovedSecret
        do {
            removed = try await Self.offThrowing { try await source.remove(line) }
        } catch {
            await refresh(line.name)
            throw error
        }
        await refresh(line.name)
        return removed
    }

    func putBack(_ removed: RemovedSecret) async throws {
        let source = source
        do {
            try await Self.offThrowing { try await source.putBack(removed) }
        } catch {
            await refresh(removed.name)
            throw error
        }
        await refresh(removed.name)
    }

    func forget(_ removed: RemovedSecret) async {
        let source = source
        await Self.off { await source.forget(removed) }
        await refresh(removed.name)
    }

    /// Runs `body` in a detached task, never on the main actor: a source whose methods are synchronous (the real
    /// file work) is called through an async requirement without leaving the caller's executor otherwise.
    private nonisolated static func off<T: Sendable>(_ body: @escaping @Sendable () async -> T) async -> T {
        await Task.detached(operation: body).value
    }

    private nonisolated static func offThrowing<T: Sendable>(_ body: @escaping @Sendable () async throws -> T)
        async throws -> T {
        try await Task.detached(operation: body).value
    }
}
