import CoralParts
import Foundation

/// What Coral started in one tab from the start card (T2.4), and how far that start got. A tab with one shows
/// its Terminal face only.
struct TabLaunch: Hashable, Sendable {
    enum State: Hashable, Sendable {
        /// The line is typed, or waits for the tab's terminal; Coral reads the status file.
        case starting
        case started
        /// The tab stays a Terminal; the banner (S5) says why and offers Try again.
        case failed(StartFailure)
        /// A Terminal tab started from the card, or a failure the user dismissed: nothing typed.
        case plain
        /// Restore agents? (T4.2) is asking about this agent: nothing runs in the tab until it is answered, then it
        /// resumes (`resumes`) or the tab closes into Recently closed.
        case awaitingRestore
    }

    /// What was asked for. The tab's own kind becomes `.shell` while the start has failed.
    var kind: AgentKind
    /// The tab's name while the agent runs ("Claude 2"), put back on Try again.
    var agentName: String
    /// The project's folder: the permissions key.
    var projectFolder: String
    /// Where the shell starts: the worktree's folder when one was made, else the project's.
    var workingFolder: String
    var task: String
    /// The model id; nil is Default.
    var model: String?
    /// Claude Code: the session id of the last start. Any agent that resumed: the session it resumed.
    var sessionID: String?
    /// The agent's own session this start opens again (Reopen, T4.3); nil starts a new one.
    var resumes: String? = nil
    /// Which run this is: a start again makes a new one (the key Chat follows a session under).
    var resumeKey: String? { scriptID ?? sessionID }
    var worktree: Worktree?
    /// Folders outside the project the agent may read (a hand off's history, T5.14).
    var readDirs: [String] = []
    /// The current start script's id.
    var scriptID: String?
    var state: State
    /// Debug sample only (`-SampleStartFailed`, `-SampleCloseWorktree`): nothing is written, run or removed.
    var isSample = false
    /// The user typed the agent in a Terminal tab (T0.15, `TypedAgents`): it goes when the agent exits.
    var typed = false
    /// P8.8: the tab's agent builds a mod from someone else's recipe, closed in this room. Such a tab never starts
    /// through the person's own permissions (`TabStarter.begin`), is never saved for Restore or Reopen, and its room
    /// goes when it closes.
    var room: RoomTab? = nil

    /// P8.8: the agent the room started is the one in this tab now (starting or running), so Coral holds it to the
    /// room: the only time the tab shows "Closed in". Not once it ended, failed, or an agent was typed here.
    var isClosedIn: Bool {
        guard let room, !typed, !room.leftOpen else { return false }
        return state == .starting || state == .started
    }

    var failure: StartFailure? {
        if case .failed(let failure) = state { return failure }
        return nil
    }
}

/// Why an agent didn't start, for the banner (S5).
enum StartFailure: Hashable, Sendable {
    /// The executable's name ("claude").
    case missing(executable: String)
    case noFolder
    /// The script couldn't read the task.
    case failed
    /// No status 20 s after the line was typed.
    case noAnswer
    /// The start files couldn't be written.
    case couldNotWrite
    /// F.8: the company's rules can't be read, so no agent starts until they're fixed.
    case companyRules
    /// P8.8: Coral couldn't close the agent in its build room, so it didn't start there, nor anywhere else.
    case notClosedIn

    /// The banner's second line in plain words. `folderShown`: the working folder, "~/code/app".
    func line(folderShown: String) -> String {
        let reason = switch self {
        case .missing(let executable): "\(executable) isn't on this Mac anymore."
        case .noFolder: "\(folderShown) is gone."
        case .failed: "Coral couldn't read the task."
        case .noAnswer: "The start line didn't reach the shell."
        case .couldNotWrite: "Coral couldn't write its start files."
        case .companyRules: "Coral can't read your company's settings, so agents don't start until they're fixed."
        case .notClosedIn: "Coral couldn't close it in its own folder, so it didn't start."
        }
        return reason + " This tab stays a Terminal."
    }
}

/// A tab closed in a build room (P8.8, `BuildRoom`): what the tab needs to start its agent there again, to say whose
/// recipe it is, and to take the room away when it closes.
struct RoomTab: Hashable, Sendable {
    /// The mods its agent builds: one, or a layout's missing ones built together (`BuildRoom.modIDs`).
    var modIDs: [String]
    /// The first of them, which names the room.
    var modID: String { modIDs[0] }
    /// What the mod's `"remixedFrom"` says.
    var credit: String
    /// The room and the folder beside it that holds the agent (`BuildRoom.url`, `guardFolder`).
    var url: URL
    var guardFolder: URL
    /// The room's lock (`BuildRoom.lockFD`), held for exactly the tab's life and let go by `discard()`, once.
    var lockFD: Int32
    /// The herdr mod's name, as the tab is titled; for several, the layout's.
    var title: String
    /// The recipe's author as GitHub names them; nil for a recipe from a folder on this Mac.
    var owner: String?
    /// An agent Coral didn't close in ran in this tab (typed in its shell after the room's agent ended): what the room
    /// holds is no longer only the closed-in agent's work, so Add to Coral is gone.
    var leftOpen = false
    /// The room's mods already added to Coral from this tab (Add to Coral's yes): never checked or offered again.
    var added: Set<String> = []

    /// The room's mods not added to Coral yet, in order.
    var notAdded: [String] { modIDs.filter { !added.contains($0) } }

    /// "@mira's recipe", "the recipe": the banner's words.
    var whose: String { owner.map { "@\($0)'s recipe" } ?? "the recipe" }

    /// Whether `path` is in one of Coral's build rooms: such a folder never gets a plain start, a Reopen or a Restore.
    static func isInRoom(_ path: String) -> Bool {
        #if MAKE_IT_YOURS
        guard let parent = BuildRoom.parent?.path, !path.isEmpty else { return false }
        let real = BuildGuard.realPath(path) ?? path
        return [path, real].contains { $0 == parent || $0.hasPrefix(parent + "/") }
        #else
        return false
        #endif
    }

    #if MAKE_IT_YOURS
    var buildRoom: BuildRoom { BuildRoom(modIDs: modIDs, credit: credit, url: url, guardFolder: guardFolder, lockFD: lockFD) }
    #endif

    /// Takes the room and what held its agent away, and lets its lock go: once, however many copies of this value ask
    /// (a second close of the lock's descriptor could close another file's that took its number).
    func discard() {
        #if MAKE_IT_YOURS
        guard Self.discarded.first(url.path) else { return }
        buildRoom.discard()
        #endif
    }

    private static let discarded = Once()

    /// Paths seen once, under a lock.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: Set<String> = []
        func first(_ path: String) -> Bool { lock.withLock { seen.insert(path).inserted } }
    }
}

#if MAKE_IT_YOURS
extension RoomTab {
    init(_ room: BuildRoom, title: String, owner: String?) {
        self.init(modIDs: room.modIDs, credit: room.credit, url: room.url, guardFolder: room.guardFolder, lockFD: room.lockFD,
                  title: title, owner: owner)
    }
}
#endif

extension RoomTab {
    /// One mod's tab, as P8.8 first made them.
    init(modID: String, credit: String, url: URL, guardFolder: URL, lockFD: Int32, title: String, owner: String?, leftOpen: Bool = false) {
        self.init(modIDs: [modID], credit: credit, url: url, guardFolder: guardFolder, lockFD: lockFD, title: title, owner: owner,
                  leftOpen: leftOpen, added: [])
    }
}
