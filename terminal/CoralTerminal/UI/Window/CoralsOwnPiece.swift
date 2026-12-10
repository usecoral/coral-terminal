import CoralKit
import CoralParts
import SwiftUI

/// The copies of one of Coral's own pieces drawn from a file (P4.6, docs/36 §20): Running servers' list and tabs on
/// top's strip, and the person's edited copy of each (`<id>-edited`, P4.6 c). Each window gets a copy of its own
/// (`<id>.b.<prefix><n>`), held while a view of that window shows it, and only that copy's presses are the piece's.
/// One gate for both pieces.
@MainActor
final class CoralsOwnPiece {
    let id: String
    /// What each window's copy is named after the id: `_servers_`, `_tabstrip_`.
    let prefix: String
    /// Coral's own file from the app's bundle; false for the person's edited copy in their `mods/` folder.
    let bundled: Bool

    init(id: String, prefix: String, bundled: Bool = true) {
        self.id = id
        self.prefix = prefix
        self.bundled = bundled
    }

    /// The file runs in this build: loaded from where this piece's file lives (the bundle, or the person's folder) and
    /// not stopped. `parts` is read first: it is what a view watches, so one that showed natively before the file
    /// loaded takes it once it does.
    func runs(_ manager: PartsManager = .shared) -> Bool {
        guard let shown = manager.parts[id] else { return false }
        return shown.problem == nil && manager.isBundled(id) == bundled
    }

    /// Whether this piece's file declares it reads the workspace (`reads: ["workspace"]`, docs/39 section 2): Coral's
    /// own do, and only an edited copy that keeps it is given the window's words; the card and the Mods line name it.
    func readsWorkspace(_ manager: PartsManager = .shared) -> Bool {
        manager.manifest(of: id)?.powers.reads.contains("workspace") == true
    }

    /// A word of the window for a piece's file, as a title is held for a view (`ModWorkspaceData`): secrets taken out,
    /// 200 characters at most.
    nonisolated static func clip(_ text: String) -> String { String(SecretScrub.cached(text).prefix(200)) }

    // MARK: The windows' copies

    /// Each window's serial, with the window it was given to: a new window at a freed address is not the old one.
    private var serials: [ObjectIdentifier: (ui: Weak, serial: Int)] = [:]
    private var nextSerial = 0
    /// How many views show each copy now: two do while one fades out as the other fades in (a layout switch).
    private var holds: [String: Int] = [:]
    /// The copies that show now, by name, with the window that holds each.
    private(set) var shown: [String: AnyHashable] = [:]

    private struct Weak { weak var ui: WorkspaceUI? }

    func place(for ui: WorkspaceUI) -> PartPlace {
        let key = ObjectIdentifier(ui)
        if let known = serials[key], known.ui.ui === ui { return place(known.serial) }
        // Windows that went leave nothing behind.
        serials = serials.filter { $0.value.ui.ui != nil }
        nextSerial += 1
        serials[key] = (Weak(ui: ui), nextSerial)
        return place(nextSerial)
    }

    private func place(_ serial: Int) -> PartPlace { PartPlace(id: id, block: "\(prefix)\(serial)") }

    /// A view of the window shows its copy, with this data: the first one holds and draws it.
    func show(_ place: PartPlace, window: AnyHashable, data: JSONValue, project: String?, manager: PartsManager = .shared) {
        holds[place.name, default: 0] += 1
        shown[place.name] = window
        manager.setData(data, at: place, project: project)
        guard holds[place.name] == 1 else { return }
        manager.holdBlocks([place: nil], for: holder(place))
        manager.appeared(place, window: window)
    }

    /// A view of it went: the last one ends the copy, with its data, and the window's serial with it.
    func hide(_ place: PartPlace, window: AnyHashable, manager: PartsManager = .shared) {
        guard let held = holds[place.name] else { return }
        guard held <= 1 else {
            holds[place.name] = held - 1
            return
        }
        holds[place.name] = nil
        shown[place.name] = nil
        manager.disappeared(place, window: window)
        manager.holdBlocks([:], for: holder(place))
        serials = serials.filter { self.place($0.value.serial).name != place.name }
    }

    /// Ends every copy that shows, whatever holds it: a test's tear-down, so nothing of one is left in the runner.
    func endAll(manager: PartsManager = .shared) {
        for name in holds.keys.sorted() {
            guard let window = shown[name], let block = name.components(separatedBy: ".b.").last else { continue }
            holds[name] = 1
            hide(PartPlace(id: id, block: block), window: window, manager: manager)
        }
    }

    private func holder(_ place: PartPlace) -> AnyHashable { AnyHashable("\(id).own.\(place.name)") }

    /// The window a press came from, when it is this piece's: its file from where this piece's lives (never the
    /// bundled id from a person's folder), from one of the windows' copies that shows now. Nil for anything else.
    func window(view: String, copy: String, manager: PartsManager = .shared) -> AnyHashable? {
        guard view == id, copy.hasPrefix("\(id).b.\(prefix)"), manager.isBundled(id) == bundled, manager.parts[id] != nil else { return nil }
        return shown[copy]
    }
}
