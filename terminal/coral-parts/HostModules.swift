import CoralParts
import Foundation

/// The modules Coral gives every Part (docs/36 §8.2, §9.1): `coral/primitives`, and one module per Coral block
/// (`coral/list` exports `List`). Each call returns a plain node, `{ type, key?, props, children }`, the JSON form of
/// CoralParts' `PartNode`, so what `view()` returns is the tree as it is.
enum HostModules {
    static let primitivesName = "coral/primitives"
    /// What a `.tsx` mod imports its elements from: `import { Stack, Text } from "coral/jsx"` (plan P3.9).
    static let jsxName = "coral/jsx"
    /// What the transform's output imports `jsx` and `jsxs` from (Sucrase's automatic runtime with the import
    /// source `coral`); a mod never names it.
    static let jsxRuntimeName = "coral/jsx-runtime"
    /// What a mod acts through (docs/39 section 1.1): `import { run, localStorage } from "coral/host"`.
    static let hostName = "coral/host"

    /// One of Coral's modules by name, or nil when there is none.
    static func module(_ name: String) -> String? {
        switch name {
        case primitivesName: primitives
        case jsxName: jsx
        case jsxRuntimeName: jsxRuntime
        case hostName: host
        // herdr's modules for a herdr mod (P8.9, `HerdrModules`): reached only from their bare names.
        default: HerdrModules.module(name) ?? block(name)
        }
    }

    /// `coral/jsx`: one element per primitive, each building the node its primitive builds, so
    /// `<Stack gap={8}><Text>Hi</Text></Stack>` is `stack({ gap: 8 }, text("Hi"))`. A container is its primitive
    /// itself (it takes its children from `children`); words inside a leading one (`<Text>`, `<Button>`, `<Chip>`)
    /// are its value; a leaf takes no children.
    static let jsx: String = """
    import * as p from "coral/primitives";
    const words = (children) => [children].flat(Infinity).filter((c) => c !== null && c !== undefined && c !== false && c !== true).join("");
    const elements = (children) => [children].flat(Infinity).some((c) => c !== null && typeof c === "object");
    const leading = (make, first, name) => (props) => {
      const { children, ...rest } = props ?? {};
      if (elements(children)) throw new TypeError("<" + name + "> takes words, not elements");
      return make(first in rest ? rest[first] : words(children), rest);
    };
    const leaf = (make, name) => (props) => {
      const { children, ...rest } = props ?? {};
      if (words(children) !== "" || elements(children)) {
        throw new TypeError("<" + name + "> takes no children");
      }
      return make(rest);
    };

    """ + PartPrimitive.allCases.map { primitive in
        let name = primitive.rawValue, element = PartGuide.elementName(primitive)
        return switch primitive.spec.form {
        case .container: "export const \(element) = p.\(name);\n"
        case .leaf: "export const \(element) = leaf(p.\(name), \"\(element)\");\n"
        case .leading(let first): "export const \(element) = leading(p.\(name), \"\(first)\", \"\(element)\");\n"
        }
    }.joined()

    /// What JSX turns into. `jsx(type, props, key)` calls the element, a block or the mod's own function component
    /// with its props (the key among them), as React does; a fragment is its children, which a parent flattens.
    /// A lowercase tag is a string and draws nothing: it is refused with what to write in its place.
    static let jsxRuntime = """
    export function jsx(type, props, key) {
      if (typeof type !== "function") {
        throw new TypeError("<" + String(type) + "> is not something Coral draws: import its element, as { Stack } from 'coral/jsx'");
      }
      return type(key === undefined ? (props ?? {}) : { ...props, key });
    }
    export const jsxs = jsx;
    export function Fragment(props) { return props?.children ?? null; }
    // What Sucrase's automatic runtime falls back to when a key comes after a spread (`<Row {...r} key={id} />`):
    // the classic call, imported from bare "coral", which the runner names this module.
    export function createElement(type, props, ...children) {
      const all = { ...props };
      if (children.length === 1) all.children = children[0];
      else if (children.length > 1) all.children = children;
      return jsx(type, all);
    }
    """

    /// `coral/host` (docs/39 section 1.1): each call queues an act, `{ kind, args }` (`HostActs.kinds`), handed back with
    /// the event's reply for the app to decide on; nothing here does anything itself. Outside `onEvent` every act
    /// throws (in `view()`, "view only draws"). `shared(key)` and `localStorage.getItem` read what Coral handed the
    /// call (`shared`, `stored`). Its two natives come from `coral/host-native`, a module the engine makes itself;
    /// nothing of it sits on the global object.
    static let host = #"""
    import { effect, read } from "coral/host-native";
    const plain = (value) => (value === undefined ? null : value);
    const name = (o, key) => (o != null && o[key] != null ? String(o[key]) : null);
    let watches = 0;
    export function run(action, args, options) {
      effect("run", { name: String(action), args: args ?? {}, onResult: name(options, "onResult") });
    }
    export const localStorage = globalThis.localStorage;
    export function shared(key) { return read("shared", String(key)); }
    export function setShared(key, value) { effect("shared.set", { key: String(key), value: plain(value) }); }
    export function publish(channel, value) { effect("channel.publish", { channel: String(channel), value: plain(value) }); }
    export function readFile(path, o) {
      effect("file.read", { path: String(path), in: name(o, "in") ?? "project", parse: name(o, "parse") ?? "text", onResult: name(o, "onResult"),
                            on: plain(o?.on) });
    }
    export function writeFile(path, text, o) {
      effect("file.write", { path: String(path), text: String(text), in: name(o, "in") ?? "project",
                             expected: o?.expected == null ? null : String(o.expected), onResult: name(o, "onResult"),
                             on: plain(o?.on) });
    }
    export function watchFolder(path, o) {
      const id = "w" + (watches + 1);
      effect("file.watch", { id, path: String(path), in: name(o, "in") ?? "project", onChange: name(o, "onChange"), on: plain(o?.on) });
      watches += 1;
      return id;
    }
    export function unwatch(id) { effect("file.unwatch", { id: String(id) }); }
    export function pickFolder(o) { effect("folder.pick", { prompt: name(o, "prompt"), onResult: name(o, "onResult") }); }
    export function copy(text) { effect("copy", { text: String(text) }); }
    export function fetch(url, o) {
      const h = o?.headers != null && typeof o.headers === "object" && !Array.isArray(o.headers) ? o.headers : {};
      const headers = {};
      for (const k of Object.keys(h)) headers[String(k)] = String(h[k]);
      effect("net.fetch", { url: String(url), method: name(o, "method") ?? "GET", headers,
                            body: o?.body == null ? null : String(o.body), parse: name(o, "parse") ?? "text", onResult: name(o, "onResult") });
    }
    const count = (o) => (typeof o?.limit === "number" && Number.isFinite(o.limit) ? o.limit : null);
    export function listSessions(o) { effect("sessions.list", { limit: count(o), onResult: name(o, "onResult") }); }
    export function readSession(id, o) {
      effect("sessions.messages", { session: String(id), before: name(o, "before"), limit: count(o), onResult: name(o, "onResult") });
    }
    export function searchSessions(text, o) { effect("sessions.search", { text: String(text), limit: count(o), onResult: name(o, "onResult") }); }
    export function ask(prompt, o) {
      effect("ai.ask", { prompt: String(prompt), system: o?.system == null ? null : String(o.system), parse: name(o, "parse") ?? "text",
                         onResult: name(o, "onResult") });
    }
    let notices = 0;
    export function notify(n) {
      const o = n ?? {};
      const a = o.action != null && typeof o.action === "object" ? o.action : null;
      const args = a != null && a.args != null && typeof a.args === "object" && !Array.isArray(a.args) ? a.args : {};
      const id = "n" + (notices + 1);
      effect("notify", { id, title: String(o.title ?? ""), body: o.body == null ? null : String(o.body), level: name(o, "level"),
                         timeout: typeof o.timeout === "number" && Number.isFinite(o.timeout) ? o.timeout : null,
                         onClick: name(o, "onClick"), action: a == null ? null : { name: String(a.name ?? ""), args } });
      notices += 1;
      return id;
    }
    export function playSound(sound) { effect("sound", { name: String(sound) }); return null; }
    export function setBadge(text) { effect("badge", { text: text == null ? null : String(text) }); return null; }
    export function setWindowTitle(title) { effect("title", { text: title == null ? null : String(title) }); return null; }
    """#

    /// The primitives. A container takes `(props?, ...children)`; children may be nested arrays, and null, undefined
    /// and false are dropped, so `cond && text(…)` works. `key` in the props becomes the node's key.
    static let primitives: String = prelude + PartPrimitive.allCases.map { primitive in
        let name = primitive.rawValue
        // How each one is called is `PartPrimitive.spec`'s to say; the guide and coral.d.ts are made from the same.
        return switch primitive.spec.form {
        case .container: "export const \(name) = container(\"\(name)\");\n"
        case .leaf: "export const \(name) = leaf(\"\(name)\");\n"
        // `text("Hello", { style })`, and `text({ text: "Hello", style })` for whoever writes it as the others: only
        // an object given alone that names the value itself, so `text(someObject)` is still that object as words.
        case .leading(let first):
            "export const \(name) = (value, props) => (props === undefined && isProps(value) && \"\(first)\" in value ? node(\"\(name)\", { ...value, \(first): String(value.\(first) ?? \"\") }, []) : node(\"\(name)\", { ...props, \(first): String(value ?? \"\") }, []));\n"
        }
    }.joined()

    private static let prelude = #"""
    const made = new WeakSet();
    const flat = (list) => list.flat(Infinity).filter((c) => c !== null && c !== undefined && c !== false && c !== true);
    function node(type, props, children) {
      const { key, ...rest } = props ?? {};
      const n = { type };
      if (key !== undefined && key !== null) n.key = String(key);
      n.props = rest;
      n.children = flat(children);
      made.add(n);
      return n;
    }
    export const isNode = (v) => v !== null && typeof v === "object" && made.has(v);
    const isProps = (v) => v !== null && typeof v === "object" && !Array.isArray(v) && !made.has(v);
    // Children come after the props or, as JSX gives them, under `children` (plan P3.9). Words among them are text.
    const words = (list) => flat(list).map((c) => (typeof c === "string" || typeof c === "number" ? node("text", { text: String(c) }, []) : c));
    const container = (type) => (first, ...rest) => {
      if (!isProps(first)) return node(type, {}, words([first, ...rest]));
      if (!("children" in first)) return node(type, first, words(rest));
      const { children, ...props } = first;
      return node(type, props, words([children, ...rest]));
    };
    const leaf = (type) => (props) => node(type, props, []);
    /// A block by name: `block("you/pr-card")({ title })`, or with children.
    export const block = container;


    """#

    /// The module for one of Coral's blocks: `coral/list-row` exports `ListRow` (and the same as its default).
    /// Nil when `name` is not `coral/<name>` in plain lowercase words.
    static func block(_ name: String) -> String? {
        guard let export = CoralBlocks.exportName(name) else { return nil }
        return """
        import { block } from "coral/primitives";
        export const \(export) = block("\(name)");
        export default \(export);
        """
    }

    /// A module name the loader will even look up: two to four plain segments. No dots in front, so no `..`.
    static func isModuleName(_ name: String) -> Bool {
        let segments = name.split(separator: "/", omittingEmptySubsequences: false)
        guard (2...4).contains(segments.count), name.utf8.count <= 200 else { return false }
        return segments.allSatisfy { segment in
            guard let first = segment.first, first.isASCII, first.isLowercase || first.isNumber else { return false }
            return segment.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
        }
    }
}
