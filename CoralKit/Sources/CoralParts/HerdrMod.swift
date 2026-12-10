import CoralKit
import Foundation

/// A herdr mod as a Coral mod (P8.9 S1, docs/36 §17.8): the author's files as they are, herdr's `mod.json` kept as
/// `herdr.json`, and two files Coral writes, its own `mod.json` and the entry `view.js`, which runs the author's
/// `main.js` (`class extends View`) through herdr's modules as Coral gives them (`coral-parts`' `HerdrModules`).
public enum HerdrMod {
    /// The author's own file that herdr loads.
    public static let main = "main.js"
    /// Where herdr's `mod.json` is kept in Coral's copy.
    public static let herdrManifest = "herdr.json"

    /// The bare module names Coral's runner gives every mod for herdr's (`coral-parts`' `HerdrModules.bare`; the two
    /// lists change together): herdr's own four and the standard modules Coral stands in for. The check
    /// reads them as Coral's modules, never as a block's name (`fs/promises` has a block name's shape).
    public static let bareModules: Set<String> = {
        let node = ["fs/promises", "fs", "path", "os", "crypto", "buffer", "url", "net", "child_process", "assert/strict", "test"]
        return Set(["gpui-kit", "gpui-base", "gpui-component", "herdr", "gpui-fps", "websocket"] + node + node.map { "node:" + $0 })
    }()

    /// Whether a folder's files are a herdr mod: a `main.js` and a `mod.json` that is herdr's (no `api`, no `kind`).
    public static func isHerdrMod(_ files: [String: Data]) -> Bool {
        guard files[main] != nil, let json = files["mod.json"],
              case .object(let manifest)? = try? JSONDecoder().decode(JSONValue.self, from: json) else { return false }
        return manifest["api"] == nil && manifest["kind"] == nil
    }

    /// Coral's `mod.json` for a herdr mod called `id`: its title as the name (`name`, when the caller has one already
    /// held to Coral's rules), the place herdr gives it as Coral's slot where there is one, and as its powers only the
    /// commands the card asks for (`runs`, as `HerdrPowers` read them). A command on a timer may run in every project
    /// with a yes (`scope: "granted"`, which the manifest check lets go only with `every`); any other runs where the
    /// mod shows.
    public static func manifest(herdr: Data, id: String, author: String?, name: String? = nil, runs: [PartPowers.Run] = [],
                                reads: [String] = []) -> Data? {
        guard case .object(let said)? = try? JSONDecoder().decode(JSONValue.self, from: herdr) else { return nil }
        let title = name ?? said["title"]?.string.map { PartFinding.plain($0, limit: 60) }.flatMap { $0.isEmpty ? nil : $0 } ?? id
        var manifest: [String: JSONValue] = [
            "id": .string(id), "name": .string(title), "kind": .string("mod"), "version": .string("1.0.0"), "api": .number(1),
        ]
        if said["place"]?.string == "sidebar" { manifest["slots"] = .array([.string("sidebar")]) }
        if let author { manifest["remixedFrom"] = .string(author) }
        var powers: [String: JSONValue] = [:]
        if !runs.isEmpty {
            let scoped = runs.map { run in
                var run = run
                run.scope = run.every == nil ? "here" : "granted"
                return run
            }
            guard let json = try? JSONEncoder().encode(scoped), let value = try? JSONDecoder().decode(JSONValue.self, from: json) else { return nil }
            powers["runs"] = value
        }
        // Only what herdr's data reads need (S3): its projects and tabs, the card's "Sees your projects and tabs".
        let reads = Array(Set(reads).intersection(Self.readable)).sorted()
        if !reads.isEmpty { powers["reads"] = .array(reads.map(JSONValue.string)) }
        if !powers.isEmpty { manifest["powers"] = .object(powers) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try? encoder.encode(JSONValue.object(manifest))
    }

    /// What a herdr mod's reads may be: `workspace` (spaces(), agents() of every project, panes(), terminals()).
    public static let readable: Set<String> = ["workspace"]

    /// How every entry Coral ever wrote begins: the first line of `entry`.
    public static let entryMark = "// Written by Coral Terminal for a herdr mod (docs/36 §17.8)."

    /// A herdr mod's entry as this build writes it, when `view` is one an earlier Coral wrote: the author's `main.js`
    /// is there and the entry says it is Coral's. Nil for any other view, and for one that is this build's already.
    /// Only Coral's own text ever takes its place, so a mod gains nothing by claiming the line.
    public static func refreshed(view: String, files: some Collection<String>, hasHerdrManifest: Bool) -> String? {
        guard hasHerdrManifest, files.contains(main), view != entry, view.hasPrefix(entryMark) else { return nil }
        return entry
    }

    /// The entry Coral writes as the mod's `view.js`. One instance of the author's class for the copy, made on the first
    /// draw (`init(props, cx)` once); each draw calls `render(cx)` and hands Coral the tree of `box` nodes; a press runs
    /// the author's own closure by its id in the last draw. Its acts are `coral/host` acts, so they run only here, in
    /// `onEvent`, and the app decides on each.
    public static let entry = #"""
    // Written by Coral Terminal for a herdr mod (docs/36 §17.8). The author's code is main.js and the files beside it.
    // First, so the author's modules find localStorage as a draw may write it (coral/herdr/storage).
    import "coral/herdr/storage";
    import Mod from "./main.js";
    import { beginRender, endRender, handler, setContext, toNode } from "coral/herdr/elements";
    import { __setData, __settle, __command, __takeOrder, __forgetDrawn as forgetShared } from "coral/herdr/herdr";
    import { forgetDrawn } from "coral/herdr/storage";
    import { after, every, next, setDrawing, sleep, spawn, wake } from "coral/herdr/clock";
    import { copy, run } from "coral/host";

    // herdr's live data (spaces(), agents(), focused(), …), redrawn when it changes. Coral fills `workspace` only for a
    // mod whose card said "Sees your projects and tabs"; `focus` and `app` are the window's.
    export const data = { workspace: { subscribe: "workspace" }, focus: { subscribe: "focus" }, app: { subscribe: "app" } };

    let keysSaid = false;
    const cx = {
      notify() {}, refresh() {}, stop_propagation() {}, propagate() {}, prevent_default() {},
      focus_handle() { return { focus() {}, is_focused() { return false; }, contains_focused() { return false; } }; },
      // Tasks and timers (S4): Coral wakes the copy while it shows; each event draws it again, so notify() has no more to do.
      spawn(body) { return spawn(body, cx); }, sleep(ms) { return sleep(ms); },
      timer: { every(ms, fn) { return every(ms, fn, cx); }, after(ms, fn) { return after(ms, fn, cx); } },
      open_url(url) { run("url.open", { url: String(url) }); },
      write_to_clipboard(text) { copy(String(text)); },
      read_from_clipboard() { throw new Error("reading the clipboard is not something Coral lets a mod do"); },
      // Coral binds no key from a mod's code (its card says so): the mod goes on without them, and its log says it once.
      bind_keys() { if (!keysSaid) { keysSaid = true; console.log("cx.bind_keys: a mod's keys are in its mod.json in Coral, never bound from code"); } },
      new(Kind, props) { const view = new Kind(); view.init?.(props ?? {}, cx); return view; },
    };
    setContext(cx);
    let instance = null;
    function ready(data) {
      __setData(data);
      if (instance === null) {
        const made = new Mod();
        made.init?.(data?.props ?? {}, cx);
        // Kept only once init ended: one that threw is tried again on the next draw.
        instance = made;
      }
      return instance;
    }

    export function view(data) {
      // A task started while drawing starts at the next wake (coral/herdr/clock).
      setDrawing(true);
      let ended = false;
      try {
        // Made here only when Coral's start didn't come first (the runner started over): its writes stay in memory.
        const mod = ready(data);
        beginRender();
        const tree = toNode(mod.render(cx), {}) ?? { type: "box", props: { style: {} }, children: [] };
        ended = true;
        return tree;
      } finally {
        setDrawing(false);
        // A draw that threw leaves the presses of the last one that ended.
        endRender(ended);
      }
    }

    // When the next timer is due, in ms, for Coral's clock: null for none.
    export function __wake() { return next(); }

    export function onEvent(name, payload, state, data) {
      // Coral's own, before the first draw: herdr's init, with real writes and its commands as a timer's (S4).
      if (name === "herdr.start") {
        if (instance === null) ready(data ?? {});
        return state;
      }
      // Nothing of the author's runs for any other event before the copy was made: its init would take the event's press.
      if (instance === null) return state;
      __setData(data ?? {});
      // What a draw kept in memory is the stored value's again from here: the press writes for real.
      forgetDrawn();
      forgetShared();
      // Coral's clock: what is due runs, with no press.
      if (name === "herdr.wake") { wake(); return state; }
      // A command's answer: what waited for it goes on, in the jobs that end this call.
      if (__settle(name, payload)) return state;
      // One of the mod's keys: what waits in nextCommand() goes on.
      if (name === "command" && __command(payload)) return state;
      const fn = handler(name);
      if (fn) {
        // A press passes nothing; a field passes what it holds ({ value }), for herdr's InputState (S2).
        fn(payload);
        // The agents' order herdr set while drawing goes with the press (setAgentOrder).
        const order = __takeOrder();
        if (order !== null) run("agents.order", { tabs: order });
      }
      return state;
    }
    """#
}
