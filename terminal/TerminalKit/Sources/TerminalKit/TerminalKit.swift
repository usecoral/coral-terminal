/// The app ↔ coral-pty-host protocol. Bumped on any wire change; version 1 is the first wire format (T0.4), version 2
/// adds `watch` and `inputMode` (T0.8), version 3 adds `list` and `scrollback` (T1.1), version 4 adds `ring` (T0.12,
/// the output in shared memory), version 5 adds `agentSession`, `agentType` and `agentTyped` (the Chat face: each
/// tab's agent session id, and typing a message into the agent), version 6 adds the stop notice and the session
/// hand-over between hosts (T0.13, `HandOver.swift`), and `resumeAt` and `outputStart` on open, version 7 adds `signal`,
/// `detach`, `announce` and `announced` (T1.1; `announce` retired with coral-attach in T4.1, its number kept), version 8
/// adds `agentForeground` (T0.15), version 9 adds `agentSince` (R.5: when each agent state began), version 10 adds `shellEvent` and `shellPick` (T1.9: the line
/// at a shell prompt and its Tab list, for command suggestions), version 11 adds `command` on a create (P2.4: a
/// mod's command tab, `commandVersion`), version 12 adds `strict` on `agentType` (I3: a mod's send, typed with the
/// hidden characters taken out too, `strictTypingVersion`), version 13 adds `agentBackground` (what an agent left
/// running after its turn ended), version 14 adds `shareAsk` and `shareReply` (P8.2: an agent outside Coral asks to
/// share, and the person's answer), version 15 adds `HookAgent.antigravity` (Google's Antigravity CLI; an older client gets
/// `.other`, `Message.forVersion`), version 16 adds `faceAct`, `faceActReply`, `faceActRelay`, `faceActAnswer` and
/// `faceConfig` (AS1: agents start agents through the face, the host proving which tab calls), version 17 adds
/// `HookAgent.pi` (the pi agent, pi.dev; an older client gets `.other`). A client greets
/// with the lowest version it needs; the host serves any version from `minimumVersion` to its own, answers with its
/// own, and never sends a client a frame newer than its greeting.
/// So after an app update a running older host keeps serving the new app's windows, and only what needs a newer host
/// (the watch, a list) is refused, at hello, with the versions in the message.
public enum TerminalKit {
    public static let protocolVersion = 17
    /// The version `HookAgent.antigravity` needs (`Message.forVersion`).
    public static let antigravityVersion = 15
    /// The version `HookAgent.pi` needs (`Message.forVersion`).
    public static let piVersion = 17
    /// The version a create with a `command` needs: an older host would ignore the field and start a login shell.
    public static let commandVersion = 11
    /// The version an `agentType` with `strict` needs: an older host reads the flag's bit as an unknown agent and closes
    /// the connection, so the app never sends it to one.
    public static let strictTypingVersion = 12
    /// The oldest client version a host still serves.
    public static let minimumVersion = 1

    /// The message a client gets when the host doesn't serve its version, and the error a client raises when the host
    /// is older than the version it needs.
    public static func versionMismatchMessage(host: Int, client: Int) -> String {
        "Coral Terminal's session host is version \(host), this client is \(client)"
    }
}
