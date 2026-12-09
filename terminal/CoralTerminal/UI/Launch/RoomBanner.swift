import AppKit
import SwiftUI

/// P8.8 (Figma D17.3b): over a closed-in tab's terminal, what holds its agent, whose recipe it builds, the folder, and
/// Add to Coral once the agent has written the mod's manifest. With Codex, whose sandbox can't reach Coral's runner,
/// Add to Coral is the check: Coral copies what was made and checks it before its card asks.
struct RoomBanner: View {
    let room: RoomTab
    let tab: String
    let ui: WorkspaceUI
    /// The room's own agent is the one here now (`TabLaunch.isClosedIn`); else the banner says the tab isn't held.
    var closedIn = true
    var close: () -> Void = {}

    @State private var made = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let title = "This tab changes only its own folder."

    var body: some View {
        BannerBlock(tint: closedIn ? Theme.done : Theme.needs, title: closedIn ? Self.title : Self.notTitle(room),
                    line: closedIn ? "From \(room.whose)." : Self.notLine(room)) {
            CTButton("Show folder") {
                // One mod: its folder. A set: mods/, where each of them is.
                let shown = room.modIDs.count == 1 ? "mods/\(room.modID)" : "mods"
                NSWorkspace.shared.activateFileViewerSelecting([room.url.appendingPathComponent(shown, isDirectory: true)])
            }
            .accessibilityLabel("Show the tab's folder")
            if !closedIn {
                CTButton("Close tab", action: close)
                    .accessibilityLabel("Close this tab and its folder")
            }
            // Gone once every mod of the room is in Coral: nothing is added twice.
            if made, !room.leftOpen, !room.notAdded.isEmpty {
                CTButton("Add to Coral", style: .coral) { ui.addFromRoom(tab: tab) }
                    .accessibilityLabel(room.modIDs.count == 1 ? "Add \(room.title) to Coral" : "Add the mods made here to Coral")
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 6)))
            }
        }
        .animation(.easeOut(duration: 0.15), value: made)
        .task(id: room) {
            // The mod's manifest, looked for every 2 s while the banner shows: one file's kind, never its bytes.
            while !Task.isCancelled {
                let there = Self.hasManifest(room)
                if there != made {
                    made = there
                    if there { ui.announce(room.modIDs.count == 1 ? "\(room.title) is ready to add to Coral" : "Mods made here can be added to Coral") }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    static func notTitle(_ room: RoomTab) -> String {
        room.leftOpen ? "Not closed in: an agent here isn't held to this folder." : "Not closed in: the agent here ended."
    }

    static func notLine(_ room: RoomTab) -> String {
        room.leftOpen ? "Close the tab to take its folder away." : "From \(room.whose). Closing the tab takes its folder away."
    }

    static func hasManifest(_ room: RoomTab) -> Bool {
        #if MAKE_IT_YOURS
        RoomInstall.hasManifest(room)
        #else
        false
        #endif
    }
}

/// The green "Closed in" chip by a closed-in tab's name (D17.3b).
struct ClosedInChip: View {
    var body: some View {
        Text("Closed in")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.doneText)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Theme.done.opacity(0.14), in: .capsule)
            .help("Its agent works only in its own new folder: no files outside it, no home folder, no internet.")
            .accessibilityLabel("Closed in: its agent works only in its own folder")
    }
}
