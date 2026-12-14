import Foundation

/// herdr's modules, as Coral gives them to a herdr mod (P8.9 S1, docs/36 §17.8): `gpui-kit`, `gpui-base`,
/// `gpui-component` and `herdr`, by those bare names only (`PartRuntime.canonical`). Nothing here reaches anything:
/// the builders record what a mod's `render()` chains into plain elements, `herdr`'s reads answer from the data Coral
/// handed the call, and its acts are `coral/host` acts, which throw outside `onEvent` and which the app decides on.
/// What needs a power throws until S5 holds it to the card's list; what Coral never does throws with the reason.
enum HerdrModules {
    /// Coral's names for them. A mod imports the bare names; these are what the loader finds.
    static let kitName = "coral/herdr/gpui-kit"
    static let baseName = "coral/herdr/gpui-base"
    static let componentName = "coral/herdr/gpui-component"
    static let herdrName = "coral/herdr/herdr"
    /// What the entry imports first: localStorage as a draw may write it.
    static let storageName = "coral/herdr/storage"
    static let storage = #"""
    // herdr's mods write to localStorage while they draw (in init, in render). Coral's view only draws: such a write is
    // kept in memory for this copy, read back at once, never handed to the app. One made in a press is stored as usual.
    const store = globalThis.localStorage;
    const kept = new Map();
    const drawing = (e) => e instanceof TypeError && /view only draws/.test(String(e.message));
    try {
      globalThis.localStorage = {
        getItem(k) { k = String(k); return kept.has(k) ? kept.get(k) : store?.getItem(k) ?? null; },
        setItem(k, v) { k = String(k); try { store.setItem(k, String(v)); kept.delete(k); } catch (e) { if (!drawing(e)) throw e; kept.set(k, String(v)); } },
        removeItem(k) { k = String(k); try { store.removeItem(k); kept.delete(k); } catch (e) { if (!drawing(e)) throw e; kept.set(k, null); } },
        keys() { return store?.keys?.() ?? []; },
      };
    } catch {}
    export function forgetDrawn() { kept.clear(); }
    """#

    /// herdr's timers and tasks (S4): `cx.timer`, `cx.sleep`, `cx.spawn` as the entry gives them.
    static let clockName = "coral/herdr/clock"
    static let clock = #"""
    // herdr's timers and tasks (P8.9 S4, docs/36 §17.8). Nothing here runs on its own: the runner answers one call at a
    // time. After each call Coral asks when the next one is due (`next`) and, only while the copy shows, wakes it with
    // `herdr.wake` (no sooner than 50 ms after the last); what is due runs then (`wake`), inside that call's budget.
    // What Coral holds back is said in the mod's log, never thrown: a throw would start the copy over.
    export const LIMITS = { timers: 32, sleeps: 64, tasks: 16 };
    const timers = new Map();
    const starts = [];
    const told = new Set();
    let serial = 0, live = 0, drawing = false;
    const now = () => Date.now();
    const tell = (what) => { if (told.has(what)) return; told.add(what); console.log(what); };
    const said = (e) => String(e?.message ?? e).slice(0, 200);
    const dead = { cancel() {}, is_done() { return true; }, detach() {} };
    // herdr's ms; 0 for anything that isn't a positive number, a day at most.
    const delay = (ms) => { const n = Number(ms); return Number.isFinite(n) && n > 0 ? Math.min(n, 86400000) : 0; };
    function count(kind) { let n = 0; for (const t of timers.values()) if (t.kind === kind) n += 1; return n; }
    function add(kind, ms, every, run) {
      const id = ++serial;
      timers.set(id, { kind, at: now() + delay(ms), every, run });
      return { cancel() { timers.delete(id); }, is_done() { return !timers.has(id); }, detach() {} };
    }
    export function after(ms, fn, cx) {
      if (typeof fn !== "function") return dead;
      if (count("timer") >= LIMITS.timers) { tell("cx.timer: " + LIMITS.timers + " timers at once is Coral's most; the rest don't run"); return dead; }
      return add("timer", ms, 0, () => fn(cx));
    }
    // herdr measures the interval from the end of one call, so a slow handler delays the next instead of stacking.
    export function every(ms, fn, cx) {
      if (typeof fn !== "function") return dead;
      if (count("timer") >= LIMITS.timers) { tell("cx.timer: " + LIMITS.timers + " timers at once is Coral's most; the rest don't run"); return dead; }
      return add("timer", ms, Math.max(delay(ms), 1), () => fn(cx));
    }
    // Past the most, a sleep never ends, as a cancelled task's never does in herdr.
    export function sleep(ms) {
      return new Promise((resolve) => {
        if (count("sleep") >= LIMITS.sleeps) { tell("cx.sleep: " + LIMITS.sleeps + " waiting at once is Coral's most; the rest never end"); return; }
        add("sleep", ms, 0, () => resolve());
      });
    }
    // herdr calls the body at once and reports a rejection. One started while drawing starts at the next wake, right
    // after the draw: a command runs only from an event, never while drawing.
    export function spawn(body, cx) {
      if (typeof body !== "function") return dead;
      if (live >= LIMITS.tasks) { tell("cx.spawn: " + LIMITS.tasks + " tasks at once is Coral's most; the rest don't run"); return dead; }
      live += 1;
      let over = false, cancelled = false;
      const end = () => { if (!over) { over = true; live -= 1; } };
      // A cancelled task's sleeps never end, so its loop stops at the next one (herdr: its promise stays pending).
      const never = () => new Promise(() => {});
      const own = { ...cx, sleep: (ms) => (cancelled ? never() : sleep(ms).then(() => (cancelled ? never() : undefined))) };
      const start = () => {
        if (cancelled) return;
        let result;
        try { result = body(own); } catch (e) { end(); console.log("cx.spawn: " + said(e)); return; }
        Promise.resolve(result).then(end, (e) => { end(); console.log("cx.spawn: " + said(e)); });
      };
      if (drawing) starts.push(start); else start();
      return { cancel() { cancelled = true; end(); }, is_done() { return over; }, detach() {} };
    }
    export function setDrawing(on) { drawing = on === true; }
    // What is due, oldest first; a timer cancelled by an earlier one is passed over. A timer's throw is said, as herdr
    // reports it, and the rest still run.
    export function wake() {
      for (const start of starts.splice(0)) start();
      const t = now() + 2;
      const due = [...timers].filter(([, x]) => x.at <= t).sort((a, b) => a[1].at - b[1].at);
      for (const [id, x] of due) {
        if (!timers.has(id)) continue;
        if (x.every) x.at = Infinity; else timers.delete(id);
        try { x.run(); } catch (e) { console.log("cx.timer: " + said(e)); }
        if (x.every && timers.has(id)) x.at = now() + x.every;
      }
    }
    // Milliseconds to the next one due, 0 for now, null for none.
    export function next() {
      if (starts.length) return 0;
      let at = Infinity;
      for (const x of timers.values()) if (x.at < at) at = x.at;
      return at === Infinity ? null : Math.max(0, at - now());
    }
    """#

    /// The shared builder both `gpui-kit` and `gpui-base` re-export.
    static let elementsName = "coral/herdr/elements"

    /// The bare names herdr's mods import, and the module each one is here.
    static let bare: [String: String] = {
        var names = ["gpui-kit": kitName, "gpui-base": baseName, "gpui-component": componentName, "herdr": herdrName,
                     "gpui-fps": "coral/herdr/gpui-fps", "websocket": "coral/herdr/node/websocket"]
        // The standard modules herdr's runtime gives, by both of their names (`fs/promises`, `node:fs/promises`).
        for name in node.keys {
            names[name] = "coral/herdr/node/" + name.replacingOccurrences(of: "/", with: "-")
            names["node:" + name] = names[name]
        }
        return names
    }()

    static func module(_ name: String) -> String? {
        switch name {
        case elementsName: elements
        case kitName: kit
        case baseName: base
        case componentName: base
        case herdrName: herdr
        case storageName: storage
        case clockName: clock
        case "coral/herdr/gpui-fps": "import { div } from \"coral/herdr/elements\";\nexport const fps_monitor = () => div();\n"
        case "coral/herdr/node/websocket": "export class WebSocket { constructor() { throw new Error(\"WebSocket is not something Coral lets a mod do: no raw sockets\"); } }\n"
        default:
            node.first { "coral/herdr/node/" + $0.key.replacingOccurrences(of: "/", with: "-") == name }.map(\.value)
        }
    }

    /// The standard modules herdr's runtime gives that the gallery imports (measured 2026-11-24). What answers with no
    /// power is plain JavaScript here; reading and writing files needs a power (S5); a socket, a child process or
    /// a hash of the machine's own is never a mod's.
    static let node: [String: String] = [
        "fs/promises": files(["exists", "mkdir", "readFile", "readdir", "rmdir", "unlink", "writeFile", "stat", "rm", "rename", "access", "appendFile"]),
        "fs": files(["chmodSync", "copyFileSync", "existsSync", "mkdirSync", "mkdtempSync", "readFileSync", "renameSync", "rmSync",
                     "statSync", "unlinkSync", "utimesSync", "writeFileSync", "readdirSync"]),
        "path": #"""
        const clean = (p) => { const out = []; for (const part of String(p).split("/")) { if (part === "..") out.pop(); else if (part && part !== ".") out.push(part); } return out; };
        export const sep = "/";
        export function join(...parts) { const abs = String(parts[0] ?? "").startsWith("/"); return (abs ? "/" : "") + clean(parts.join("/")).join("/"); }
        export const resolve = join;
        export function dirname(p) { const s = String(p); const i = s.lastIndexOf("/"); return i <= 0 ? (i === 0 ? "/" : ".") : s.slice(0, i); }
        export function basename(p, ext) { const b = String(p).split("/").filter(Boolean).pop() ?? ""; return ext && b.endsWith(ext) ? b.slice(0, -ext.length) : b; }
        export function extname(p) { const b = basename(p); const i = b.lastIndexOf("."); return i > 0 ? b.slice(i) : ""; }
        export function relative(from, to) { return String(to); }
        export default { sep, join, resolve, dirname, basename, extname, relative };
        """#,
        "os": #"""
        export const platform = () => "darwin";
        export const EOL = String.fromCharCode(10);
        export function tmpdir() { throw new Error("tmpdir needs a power: Coral asks for it once, on the mod's card, before it runs"); }
        export function homedir() { return "/home"; }
        export default { platform, EOL, tmpdir, homedir };
        """#,
        "crypto": #"""
        const hex = (n) => Array.from({ length: n }, () => Math.floor(Math.random() * 256).toString(16).padStart(2, "0")).join("");
        export function randomUUID() { const h = hex(16); return h.slice(0, 8) + "-" + h.slice(8, 12) + "-4" + h.slice(13, 16) + "-a" + h.slice(17, 20) + "-" + h.slice(20, 32); }
        export function randomBytes(n) { return { toString: () => hex(Number(n) || 0) }; }
        export function createHash() { throw new Error("createHash is not in Coral yet"); }
        export default { randomUUID, randomBytes, createHash };
        """#,
        "buffer": #"""
        const B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        function bytes(text) { const out = []; for (const ch of String(text)) { let c = ch.codePointAt(0);
          if (c < 0x80) out.push(c); else if (c < 0x800) out.push(0xc0 | c >> 6, 0x80 | c & 63);
          else if (c < 0x10000) out.push(0xe0 | c >> 12, 0x80 | c >> 6 & 63, 0x80 | c & 63);
          else out.push(0xf0 | c >> 18, 0x80 | c >> 12 & 63, 0x80 | c >> 6 & 63, 0x80 | c & 63); } return out; }
        function base64(b) { let s = ""; for (let i = 0; i < b.length; i += 3) { const n = b[i] << 16 | (b[i + 1] ?? 0) << 8 | (b[i + 2] ?? 0);
          s += B64[n >> 18 & 63] + B64[n >> 12 & 63] + (i + 1 < b.length ? B64[n >> 6 & 63] : "=") + (i + 2 < b.length ? B64[n & 63] : "="); } return s; }
        export class Buffer {
          constructor(b) { this.b = b; }
          static from(value) { return new Buffer(typeof value === "string" ? bytes(value) : Array.from(value ?? [])); }
          toString(encoding) { if (encoding === "base64") return base64(this.b); let s = ""; for (const c of this.b) s += String.fromCharCode(c); return s; }
          get length() { return this.b.length; }
        }
        export default { Buffer };
        """#,
        "net": never(["connect", "createConnection", "Socket"], "no raw sockets"),
        "child_process": never(["execFile", "spawnSync", "spawn", "exec", "execSync"], "a mod runs a command only as Coral's card shows it, never a child process"),
        "url": #"""
        export function fileURLToPath(u) { return String(u).replace("file://", ""); }
        export default { fileURLToPath };
        """#,
        "test": "export function test() {}\nexport default test;\n",
        "assert/strict": "export default function assert() {}\n",
    ]

    private static func files(_ names: [String]) -> String {
        let body = names.map { "export function \($0)() { throw new Error(\"\($0) needs a power: Coral asks for it once, on the mod's card, before it runs\"); }" }
        return (body + ["export default { \(names.joined(separator: ", ")) };"]).joined(separator: "\n")
    }

    private static func never(_ names: [String], _ why: String) -> String {
        let body = names.map { "export function \($0)() { throw new Error(\"\($0) is not something Coral lets a mod do: \(why)\"); }" }
        return (body + ["export default { \(names.joined(separator: ", ")) };"]).joined(separator: "\n")
    }

    /// The element builder. An element records its kind, its style (every chained call by name: what Coral draws is
    /// read from it when the tree is made, the rest is kept and ignored), its hover and pressed styles, its children
    /// and its handlers. A chained call nobody knows returns the element itself, so herdr's long chains never throw for
    /// a style Coral doesn't draw yet.
    static let elements = #"""
    if (typeof globalThis.WeakRef === "undefined") globalThis.WeakRef = class WeakRef { constructor(v) { this.v = v; } deref() { return this.v; } };
    // The handlers of the last draw that ended, and of the one being made. An id is `h<draw>_<n>`: a press that comes
    // after another draw names a handler of a draw that is gone, and runs nothing.
    let handlers = new Map();
    let next = new Map();
    let draw = 0;
    let rendering = false;
    // The context handed to a mod's handlers (the entry sets it), and the event each press passes.
    let context = null;
    export function setContext(cx) { context = cx; }
    export function currentContext() { return context; }
    const PRESS = { button: "left", click_count: 1, modifiers: {} };
    export function beginRender() { next = new Map(); draw += 1; rendering = true; }
    export function endRender(ended) { rendering = false; if (ended) handlers = next; next = new Map(); }
    export function handler(name) { return handlers.get(String(name)) ?? null; }
    // A press is named by where its element is: the path of herdr ids (gpui gives every element that presses an id),
    // or places where one has none, so a draw in between with the same elements, or the same ids in another order,
    // still runs the closure of the element pressed. A path past Coral's 64 bytes, or one said twice, is named by this
    // draw's number instead: a press from an older draw then runs nothing.
    // A long path is named by its hash (a field deep in a tree still keeps its name from draw to draw, so typing
    // between two draws reaches it).
    const hash = (text) => { let h = 5381; for (let i = 0; i < text.length; i++) h = (h * 33 + text.charCodeAt(i)) >>> 0; return h.toString(36); };
    function keep(fn, path) {
      if (typeof fn !== "function") return null;
      let name = "h:" + path;
      if (name.length > 60) name = "h~" + hash(path) + "_" + path.length;
      if (next.has(name)) name = "h#" + draw + "_" + next.size;
      next.set(name, fn);
      return name;
    }

    // Every chained call herdr's gallery makes on an element (measured over 1,913 files of 25 repos, 2026-11-24):
    // each is kept in the element's style by name; what Coral draws is read from there when the tree is made. Coral's
    // engine has no Proxy, so the names are methods.
    const NAMES = "abandon abort about absolute absorb accept accessibility_label account act action actions active activity adopt advance after again agent agents alert alias aliases alive allows analyze analyzing ancestors anchor anchored android annotate announce answer answered answers api append applied approve arc_to arch args aria_active_descendant aria_selected arm arrive ask asking asks available avatar avatars back backend background badge band banner bar bars basename bases battery begin behind bg bind_keys blank block blocked board body bones boot border border_1 border_2 border_b border_b_1 border_b_2 border_color border_dashed border_l border_l_1 border_r border_r_1 border_t border_t_1 bottom bottom_0 bound box bring bucket build busy button cached canonical cap caps capture card cards cbrt cell change changed channel chart chattiness check checked checkout checks child children chip chips choose chooser chromiums claim clamp classify clean cleared cli clicked client close close_delay closed code collapsed color column columns com command commands comment commit compact compose composer compute computer conclude config confirm connect connected containers content content_focus_handle context control controls conversation convert copied copy cos counts credit crumb crypto ctx cubic_bezier_to current cursor_col_resize cursor_crosshair cursor_default cursor_grab cursor_grabbing cursor_pointer cursor_row_resize cursor_text cwd cycle danger dash_array data db debug decode decrement_button defaults deliver deref derive derived descendants description detail detect devices dialog digest digit directory dirname dirty disabled discard disconnect discover discussion dismiss does done dot down draft drag_paths drain draw drawing drawn drew drill drop dropdown dropped due dump dumps duplicate edge edit editor el ellipse elsewhere emit empty encode end enlarge enqueue enrich enter entry equal escape event events evict excerpt exchange exec_cmd execute existing exists exit exp expanduser expect explain explained explainer extras face facing facts fail failure fetch field figure file fileno files filler filters fingerprint finish finished fire fit fits fix flash flex flex_1 flex_col flex_grow flex_initial flex_none flex_shrink flex_shrink_0 flex_shrink_1 flex_wrap flight flush flying focus focus_handle focused fold foldered follow followed font_bold font_family font_light font_medium font_normal font_semibold footer for forget found frame frames freed fresh fsync gap gap_x gap_y getmtime getpid getsize gh ghost git glob glyph go going gone grid group grouped grow guess h h_full hand handle handoffs hang hbars hc head header heading headline heaviest held help hero hid hidden hide hint hints history hold home horizontal host hostname hover html hud hypot icon id identities idle image import imul inbox increment_button index init inset_0 install installed installs invalidate is is_done is_focused isdigit isdir isfile issues italic item items items_baseline items_center items_end items_start items_stretch jira job joint json justify_between justify_center justify_end justify_start keep kept key key_context kick kicked kids known label labels land landed lane late later latest launch layers leave left left_0 level lift lifted light lim limits line line_height line_through line_to linear lines link links list listed listen listing live load loading loads locale locate location log10 login look looks lookup loop m m_auto machine machines made mark markdown marked marks matches max_h max_h_full max_w max_w_4_5 max_w_full mb me measure memory mentions menu merge message messages meta migrate migrated min_h min_w min_w_full mine mirror miss mk mkdir ml ml_auto mode models modes mood more mount movable move move_to moved mr mt mt_auto multiline mutate mx my name names narrowed nav navigate near need nest new newest node nodes notch note notes notice notify nudge observe ok older on on_action on_change on_click on_drop on_hover on_item_click on_item_secondary_click on_key_down on_key_up on_link_click on_modifiers_changed on_mouse_down on_mouse_down_out on_mouse_move on_mouse_up on_open_change on_scroll_wheel on_size_change once opacity open open_delay open_url opener opening option options opts order ordered other outcome outside over overflow_hidden overflow_scroll overflow_x_scroll overflow_x_scrollbar overflow_y_scroll overflow_y_scrollbar overview owed owns p pad page paint paint_path pair pan panel panes parent part parts passes paste patch path pause pb peek peers pending people perform period periods pet pic pick picked picker picture pictures pills pin pinned pipeline pixels pl place plain plan platform play point poke poll popup popups post power pr preferences prefs prepare prepend prepended present presets press pressed prev preview probe problems program progress project projects promo promote props prove providers prune pt ptt publish pull put px py query questions quoted range range_style ranges rank reaction read read_from_clipboard readable readdir reading readline ready reap rebuild rebuilt recall receipt recent recheck reconcile reconnect record recover recovered recycle rediscover redraw refit refocus refresh refs refuse refused reindex rejects relative release reload remember remove removed rename render reorder repage repair replace_with_token replacing reply repo report req request reread reroute rerun reset reshape resized rest restart restorable restore resume resync retain retext retry reveal review revive rfind rhythm right right_0 ring rise role root roots rotate rounded rounded_b rounded_bl rounded_br rounded_full rounded_l rounded_r rounded_t rounded_tl rounded_tr row rows rstrip run runnable runner runs sample savable save saved say scale scan scene schedule schedules scope screen script scroll scroll_to_item scrollable section sections seed seek seen segment segments select selectable selected selection selector self_center self_start self_stretch send session set_auto_grow set_min set_position set_props set_selected_range set_value settings settle shadow_2xl shadow_lg shadow_md shadow_sm shadow_xl shared shell shells shipped shortcut shorten show shown shows shut sidebar sideways simple sin since single size size_full sized skeleton skills sleep slide slim slot small snap snapshot snooze solid soon sorted source space spaceless spaces spark spawn spend spied spin splitlines sql stack stacked stage stale star start stash stat state statements states status step stepper sticky still stop stop_propagation store streak stream strip stroke strptime subarray submit subscribe suggested suggestions summary swap sweep switch_ sync tab tab_index tabs tagged tail take takes tally tarball target targets tasks tell temporary text text_center text_color text_decoration_1 text_ellipsis_middle text_right text_size themes thread thumb thumbnail thumbnails tick tilde tile timestamp title toggle token tokens took tool toolbar tools tooltip top top_0 total totals touch trace track track_focus track_scroll trailing transition tree trigger truncate turn typed typing unbind uncache unchecked underline undo undrill unfolded unit unlink unmark unpack_from unpark unpick unpin unread unsettle until unwrap up update urgencies url use value vars verb verdict vertical view viewport_from_layout viewport_size visit voice w w_full waiting wake walk want wanted warm watch weekly well wheel when where whitespace_normal whitespace_nowrap who widen window_rule wire with within wizard woke woken word words working works workspace worktree write write_to_clipboard writer yank yes z".split(" ");
    // Every other chained call herdr's typings name (`gpui-kit.d.ts`, 2026-12-03, without the scale families below) and
    // the window's pointer handlers the gallery calls: kept by name like the rest, so a call herdr documents never throws.
    const TYPED = "absolute accessibility_label active anchor aria_active_descendant aria_level aria_selected aspect_square axis bg block border border_b border_color border_dashed border_l border_r border_t border_x border_y bottom bottom_auto bottom_full bottom_neg_full bottom_neg_px bottom_px caret_style cell_active_style cell_style checked child children close_delay close_panel col_end_auto col_span_full col_start_auto column_count content content_around content_between content_center content_end content_evenly content_focus_handle content_normal content_start content_stretch controls_right cursor_alias cursor_col_resize cursor_context_menu cursor_copy cursor_crosshair cursor_default cursor_e_resize cursor_ew_resize cursor_grab cursor_grabbing cursor_move cursor_n_resize cursor_nesw_resize cursor_no_drop cursor_not_allowed cursor_ns_resize cursor_nwse_resize cursor_pointer cursor_row_resize cursor_s_resize cursor_text cursor_vertical_text cursor_w_resize debug_blue debug_green debug_pink debug_red debug_yellow decrement_button default_open disabled drag_tab drop_tab fallback flex flex_auto flex_basis flex_col flex_col_reverse flex_grow flex_initial flex_none flex_nowrap flex_row flex_row_reverse flex_shrink flex_wrap flex_wrap_reverse focus font_black font_bold font_extrabold font_extralight font_family font_light font_medium font_normal font_semibold font_thin font_weight footer frame_budget frames gap gap_full gap_neg_full gap_neg_px gap_px gap_x gap_x_full gap_x_neg_full gap_x_neg_px gap_x_px gap_y gap_y_full gap_y_neg_full gap_y_neg_px gap_y_px grid h h_auto h_flex h_full h_neg_full h_neg_px h_px header hidden hover href id image increment_button indeterminate input inset inset_auto inset_full inset_neg_full inset_neg_px inset_px invisible italic items_baseline items_center items_end items_start items_stretch justify_around justify_between justify_center justify_end justify_evenly justify_start keep_mounted key_context left left_auto left_full left_neg_full left_neg_px left_px line_height line_through loop m m_auto m_full m_neg_full m_neg_px m_px map max_h max_h_auto max_h_full max_h_neg_full max_h_neg_px max_h_px max_size max_size_auto max_size_full max_size_neg_full max_size_neg_px max_size_px max_w max_w_auto max_w_full max_w_neg_full max_w_neg_px max_w_px mb mb_auto mb_full mb_neg_full mb_neg_px mb_px min_h min_h_auto min_h_full min_h_neg_full min_h_neg_px min_h_px min_size min_size_auto min_size_full min_size_neg_full min_size_neg_px min_size_px min_w min_w_auto min_w_full min_w_neg_full min_w_neg_px min_w_px ml ml_auto ml_full ml_neg_full ml_neg_px ml_px mode mouse_button mr mr_auto mr_full mr_neg_full mr_neg_px mr_px mt mt_auto mt_full mt_neg_full mt_neg_px mt_px mx mx_auto mx_full mx_neg_full mx_neg_px mx_px my my_auto my_full my_neg_full my_neg_px my_px not_italic on_action on_change on_click on_confirm on_dismiss on_drop on_hover on_item_click on_item_secondary_click on_key_down on_key_up on_modifiers_changed on_mouse_down on_mouse_down_out on_mouse_move on_mouse_up on_open_change on_resize on_scroll_wheel on_size_change on_step on_window_mouse_down on_window_mouse_move on_window_mouse_up opacity open open_delay overflow_hidden overflow_scroll overflow_scrollbar overflow_x_hidden overflow_x_scroll overflow_x_scrollbar overflow_y_hidden overflow_y_scroll overflow_y_scrollbar overlay_closable p p_full p_neg_full p_neg_px p_px panel pb pb_full pb_neg_full pb_neg_px pb_px pl pl_full pl_neg_full pl_neg_px pl_px pr pr_full pr_neg_full pr_neg_px pr_px pressed pt pt_full pt_neg_full pt_neg_px pt_px px px_full px_neg_full px_neg_px px_px py py_full py_neg_full py_neg_px py_px range_style relative resize_dock right right_auto right_full right_neg_full right_neg_px right_px role rounded rounded_b rounded_b_full rounded_b_lg rounded_b_md rounded_b_none rounded_b_sm rounded_b_xl rounded_b_xs rounded_bl rounded_bl_full rounded_bl_lg rounded_bl_md rounded_bl_none rounded_bl_sm rounded_bl_xl rounded_bl_xs rounded_br rounded_br_full rounded_br_lg rounded_br_md rounded_br_none rounded_br_sm rounded_br_xl rounded_br_xs rounded_full rounded_l rounded_l_full rounded_l_lg rounded_l_md rounded_l_none rounded_l_sm rounded_l_xl rounded_l_xs rounded_lg rounded_md rounded_none rounded_r rounded_r_full rounded_r_lg rounded_r_md rounded_r_none rounded_r_sm rounded_r_xl rounded_r_xs rounded_sm rounded_t rounded_t_full rounded_t_lg rounded_t_md rounded_t_none rounded_t_sm rounded_t_xl rounded_t_xs rounded_tl rounded_tl_full rounded_tl_lg rounded_tl_md rounded_tl_none rounded_tl_sm rounded_tl_xl rounded_tl_xs rounded_tr rounded_tr_full rounded_tr_lg rounded_tr_md rounded_tr_none rounded_tr_sm rounded_tr_xl rounded_tr_xs rounded_xl rounded_xs row_count row_end_auto row_span_full row_start_auto scroll_size select_tab selected self_baseline self_center self_end self_flex_end self_flex_start self_start self_stretch set_position shadow_lg shadow_md shadow_none shadow_sm shadow_xl shadow_xs size size_auto size_full size_neg_full size_neg_px size_px size_range spin spring start tab_index tab_stop text_base text_bg text_center text_color text_decoration_none text_decoration_solid text_decoration_wavy text_ellipsis text_ellipsis_middle text_ellipsis_start text_left text_lg text_right text_size text_sm text_xl text_xs toggle_dock toggle_zoom tooltip top top_auto top_full top_neg_full top_neg_px top_px track_focus track_scroll transition trigger truncate underline v_flex value viewport_from_layout visible w w_auto w_full w_neg_full w_neg_px w_px when whitespace_normal whitespace_nowrap with_item_to_measure_index".split(" ");
    // gpui's tailwind scale (S2): `w_4` is 16 points (a step is a quarter of 16), `0p5` half a step, `px` one point,
    // `full` and `1_2` shares of the parent, `neg_` the other way. Each is kept as the call it stands for (`w(16)`).
    const SCALED = { w: ["w"], h: ["h"], size: ["w", "h"], min_w: ["min_w"], max_w: ["max_w"], min_h: ["min_h"], max_h: ["max_h"],
      min_size: ["min_w", "min_h"], max_size: ["max_w", "max_h"], p: ["p"], px: ["px"], py: ["py"], pt: ["pt"], pr: ["pr"], pb: ["pb"],
      pl: ["pl"], m: ["m"], mx: ["mx"], my: ["my"], mt: ["mt"], mr: ["mr"], mb: ["mb"], ml: ["ml"], gap: ["gap"], gap_x: ["gap_x"],
      gap_y: ["gap_y"], top: ["top"], left: ["left"], right: ["right"], bottom: ["bottom"], inset: ["top", "left", "right", "bottom"] };
    const STEPS = [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4, 5, 6, 7, 8, 9, 10, 11, 12, 16, 20, 24, 32, 40, 48, 56, 64, 72, 80, 96, 112, 128];
    const SHARES = [[1, 2], [1, 3], [2, 3], [1, 4], [2, 4], [3, 4], [1, 5], [2, 5], [3, 5], [4, 5], [1, 6], [5, 6], [1, 12]];
    function scales() {
      const out = [];
      for (const [base, targets] of Object.entries(SCALED)) {
        const add = (suffix, value) => {
          out.push([base + "_" + suffix, targets, value]);
          if (typeof value === "number" || value?.fraction !== undefined) {
            const neg = typeof value === "number" ? -value : { fraction: -value.fraction };
            out.push([base + "_neg_" + suffix, targets, neg]);
          }
        };
        for (const n of STEPS) add(String(n).replace(".5", "p5"), n * 4);
        add("px", 1);
        add("full", { fraction: 1 });
        for (const [a, b] of SHARES) add(a + "_" + b, { fraction: a / b });
        add("auto", undefined);
      }
      return out;
    }
    export class Element {
      constructor(kind) {
        this._kind = kind; this._style = {}; this._seq = []; this._kids = []; this._on = {}; this._hover = null; this._active = null;
        this._id = null; this._label = null; this._tip = null; this._role = null;
      }
      child(c) { if (c !== null && c !== undefined && c !== false) this._kids.push(c); return this; }
      children(list) { for (const c of [list].flat(Infinity)) if (c !== null && c !== undefined && c !== false) this._kids.push(c); return this; }
      when(cond, yes, no) { const out = cond ? yes?.(this) : no?.(this); return out instanceof Element ? out : this; }
      when_some(value, yes, no) { const out = value !== null && value !== undefined ? yes?.(this, value) : no?.(this); return out instanceof Element ? out : this; }
      when_none(value, yes) { const out = value === null || value === undefined ? yes?.(this) : undefined; return out instanceof Element ? out : this; }
      map(fn) { const out = fn?.(this); return out instanceof Element ? out : this; }
      id(v) { this._id = v === null || v === undefined ? null : String(v); return this; }
      key(v) { return this.id(v); }
      on_click(fn) { if (typeof fn === "function") this._on.click = fn; return this; }
      on_mouse_down(button, fn) { const f = typeof button === "function" ? button : String(button) === "left" ? fn : null; if (typeof f === "function") this._on.down = f; return this; }
      on_mouse_up(button, fn) { const f = typeof button === "function" ? button : String(button) === "left" ? fn : null; if (typeof f === "function") this._on.up = f; return this; }
      hover(fn) { this._hover = styleOf(fn); return this; }
      active(fn) { this._active = styleOf(fn); return this; }
      tooltip(text) { this._tip = typeof text === "string" ? text : null; return this; }
      accessibility_label(text) { this._label = text == null ? null : String(text); return this; }
      role(r) { this._role = r == null ? null : String(r); return this; }
    }
    // What the tree is made from, callable whether or not the gallery used it when it was measured.
    const READ = ["flex", "flex_row", "flex_col", "gap", "gap_x", "gap_y", "p", "px", "py", "pt", "pr", "pb", "pl", "m", "mx", "my",
      "mt", "mr", "mb", "ml", "size", "size_full", "w", "h", "w_full", "h_full", "min_w", "min_h", "max_w", "max_h", "flex_1",
      "flex_grow", "flex_none", "flex_shrink_0", "items_center", "items_start", "items_end", "items_stretch", "items_baseline",
      "justify_center", "justify_start", "justify_end", "justify_between", "justify_around", "bg", "border", "border_1", "border_2",
      "border_w", "border_color", "rounded", "opacity", "overflow_hidden", "overflow_x_hidden", "overflow_y_hidden", "absolute",
      "relative", "inset_0", "top", "left", "right", "bottom", "top_0", "left_0", "right_0", "bottom_0", "text_color", "text_size",
      "font_weight", "font_family", "truncate", "whitespace_nowrap", "text_ellipsis",
      "text_xs", "text_sm", "text_base", "text_lg", "text_xl", "text_2xl", "text_3xl",
      "font_thin", "font_light", "font_normal", "font_medium", "font_semibold", "font_bold", "font_extrabold", "font_black",
      "rounded_none", "rounded_xs", "rounded_sm", "rounded_md", "rounded_lg", "rounded_xl", "rounded_2xl", "rounded_full",
      // S2: herdr's flexbox, edges, shadows, scrolling, words and motion.
      "flex_wrap", "flex_wrap_reverse", "flex_nowrap", "flex_basis", "flex_initial", "flex_auto", "flex_shrink", "flex_shrink_1",
      "self_center", "self_start", "self_end", "self_stretch", "self_baseline", "justify_evenly", "justify_around",
      "shadow_2xs", "shadow_xs", "shadow_sm", "shadow_md", "shadow_lg", "shadow_xl", "shadow_2xl", "shadow_none",
      "overflow_scroll", "overflow_x_scroll", "overflow_y_scroll", "overflow_scrollbar", "overflow_x_scrollbar", "overflow_y_scrollbar",
      "min_w_full", "max_w_full", "max_h_full", "min_h_full", "invisible", "visible", "text_left", "text_center", "text_right",
      "spring", "transition", "loop", "frames", "spin",
      ...["", "_t", "_b", "_l", "_r", "_x", "_y"].flatMap((side) => ["", "_0", "_1", "_2", "_3", "_4", "_8"].map((n) => "border" + side + n))];
    export { NAMES };
    for (const [name, targets, value] of scales()) {
      Element.prototype[name] = function () {
        for (const t of targets) { this._style[t] = value; this._seq.push([t, value]); }
        return this;
      };
    }
    for (const name of [...NAMES, ...READ, ...TYPED]) {
      if (name in Element.prototype || name === "then") continue;
      Element.prototype[name] = function (...args) {
        const value = args.length === 0 ? true : args.length === 1 ? args[0] : args;
        this._style[name] = value;
        this._seq.push([name, value]);
        return this;
      };
    }
    function styleOf(fn) {
      if (typeof fn !== "function") return null;
      const el = new Element("style");
      fn(el);
      return el._style;
    }
    function make(kind, base) {
      const el = new Element(kind);
      for (const [name, value] of Object.entries(base ?? {})) { el._style[name] = value; el._seq.push([name, value]); }
      return el;
    }
    export const div = () => make("div");
    export const h_flex = () => make("div", { flex: true, flex_row: true, items_center: true });
    export const v_flex = () => make("div", { flex: true, flex_col: true });
    export const span = (text) => make("div").child(text);
    export const px = (n) => Number(n);
    export const rems = (n) => Number(n) * 16;
    export const relative = (n) => ({ fraction: Number(n) });
    export const isElement = (v) => v instanceof Element;
    // A herdr picture path as Coral keeps it (Coral copies them when the mod is brought in): `mods/<a mod>/<file>` is the
    // mod's own `assets/<file>`, as is `mods/<a mod>/assets/<file>`; one up to three folders down, its own or a sibling mod's, is `assets/<mod>-<folders>-<file>`
    // (`mods/t3-tabs/icons/plus.svg` is `assets/t3-tabs-icons-plus.svg`). Anything else (herdr's own `icons/`, an
    // address, a hidden or `..` part) is no picture of the mod's and draws nothing.
    export function assetPath(path) {
      const m = /^mods\/([a-z0-9][a-z0-9_-]*)\/((?:[^/]+\/){0,3}[^/]+\.(?:svg|png|jpe?g|gif))$/i.exec(String(path ?? ""));
      if (!m) return null;
      const parts = m[2].split("/");
      if (parts.some((part) => part.startsWith("."))) return null;
      // A file in its own `assets/` is there already under its own name.
      if (parts.length === 2 && parts[0].toLowerCase() === "assets") return "assets/" + parts[1];
      return "assets/" + (parts.length === 1 ? parts[0] : m[1] + "-" + parts.join("-"));
    }
    export function picture(kind, path) { const el = make(kind); el._src = path == null ? "" : String(path); return el; }
    export { keep };

    // The element as Coral's `box` node (docs/36 §17.8): herdr's style read into plain values, text style passed down
    // to the words under it as herdr's text inherits, and each handler named by its place in this draw's table.
    const num = (v) => (typeof v === "number" && Number.isFinite(v) ? v : null);
    // A length: points, or gpui's `relative(n)` as a share of the parent (1 is "full").
    const len = (v) => (num(v) !== null ? v : v && typeof v === "object" && Number.isFinite(v.fraction) ? (v.fraction === 1 ? "full" : { fraction: v.fraction }) : null);
    const color = (v) => (typeof v === "string" && v.length <= 32 ? v : null);
    const SIZES = { text_xs: 11, text_sm: 12, text_base: 14, text_lg: 16, text_xl: 18, text_2xl: 22, text_3xl: 28 };
    const WEIGHTS = { font_thin: "regular", font_light: "regular", font_normal: "regular", font_medium: "medium", font_semibold: "semibold", font_bold: "bold", font_extrabold: "bold", font_black: "bold" };
    const RADII = { rounded_none: 0, rounded_xs: 2, rounded_sm: 4, rounded_md: 6, rounded_lg: 8, rounded_xl: 12, rounded_2xl: 16, rounded_3xl: 24, rounded_full: 999 };
    function textStyle(s, inherited) {
      const t = { ...inherited };
      if (color(s.text_color)) t.color = s.text_color;
      if (num(s.text_size)) t.size = s.text_size;
      for (const k in SIZES) if (s[k]) t.size = SIZES[k];
      if (s.font_weight !== undefined) { const w = Number(s.font_weight); t.weight = w >= 700 ? "bold" : w >= 600 ? "semibold" : w >= 500 ? "medium" : "regular"; }
      for (const k in WEIGHTS) if (s[k]) t.weight = WEIGHTS[k];
      // herdr's family by its exact name: Coral draws it when this Mac has it, else the system's, as herdr does.
      if (typeof s.font_family === "string") { t.family = s.font_family.slice(0, 64); delete t.font; }
      if (s.truncate || s.whitespace_nowrap || s.text_ellipsis) t.lines = 1;
      // gpui's lines are phi times the size unless `line_height` says (a bare number is times the size).
      if (t.lineHeight === undefined) t.lineHeight = 1.618;
      // A number up to 4 is times the size; more is points (gpui's px(20) is the number 20); relative(1.5) is times.
      if (typeof s.line_height === "number" && Number.isFinite(s.line_height) && s.line_height > 0) t.lineHeight = Math.min(s.line_height, 200);
      else if (s.line_height && Number.isFinite(s.line_height.fraction) && s.line_height.fraction > 0) t.lineHeight = Math.min(s.line_height.fraction, 4);
      else if (typeof s.line_height === "string") { const m = /^([\d.]+)(px|rem)$/.exec(s.line_height); if (m) t.lineHeight = Math.max(4.5, Math.min(200, Number(m[1]) * (m[2] === "rem" ? 16 : 1))); }
      if (s.text_center) t.align = "center"; else if (s.text_right) t.align = "end"; else if (s.text_left) t.align = "start";
      return t;
    }
    // The sides in the order they were said: `.pl(4).px(10)` is 10 on the left, as gpui's.
    function four(seq, all, x, y, t, r, b, l) {
      const v = [0, 0, 0, 0];
      let said = false;
      const sides = { [all]: [0, 1, 2, 3], [y]: [0, 2], [x]: [1, 3], [t]: [0], [r]: [1], [b]: [2], [l]: [3] };
      for (const [name, value] of seq) {
        const at = sides[name], n = num(value);
        if (!at || n === null) continue;
        for (const i of at) v[i] = n;
        said = true;
      }
      return said ? v : null;
    }
    // The last of a set of calls said, as gpui's: `h_flex().items_start()` is start.
    function last(seq, names, fallback) {
      let found = fallback;
      for (const [name, value] of seq) if (names[name] !== undefined && value !== false) found = names[name];
      return found;
    }
    const SHADOWS = { shadow_2xs: 1, shadow_xs: 1, shadow_sm: 1, shadow_md: 2, shadow_lg: 3, shadow_xl: 4, shadow_2xl: 5, shadow_none: 0 };
    const EASINGS = ["linear", "ease-in", "ease-out", "ease-in-out"];
    const MOTION = ["opacity", "width", "height", "left", "top"];
    // herdr's `transition(property, ms | { duration, delay, easing })` and `spring(property, { response })`, each property's
    // last call kept.
    function transitions(seq) {
      const out = {};
      for (const [name, value] of seq) {
        if (name !== "transition" && name !== "spring") continue;
        const [property, policy] = Array.isArray(value) ? value : [value, undefined];
        if (!MOTION.includes(property)) continue;
        const p = typeof policy === "number" ? { duration: policy } : policy && typeof policy === "object" ? policy : {};
        const duration = num(name === "spring" ? p.response ?? 300 : p.duration);
        if (duration === null) continue;
        out[property] = { duration, delay: num(p.delay) ?? 0, easing: name === "spring" ? "ease-out" : EASINGS.includes(p.easing) ? p.easing : "ease-out" };
      }
      return Object.keys(out).length ? out : null;
    }
    // herdr's `loop(property, { from, to, period, easing })`, one per property.
    function loops(seq) {
      const out = [];
      for (const [name, value] of seq) {
        if (name !== "loop" || !Array.isArray(value)) continue;
        const [property, p] = value;
        if (!MOTION.includes(property) || !p || num(p.from) === null || num(p.to) === null || out.some((l) => l.property === property)) continue;
        out.push({ property, from: p.from, to: p.to, period: num(p.period) ?? 1000, easing: EASINGS.includes(p.easing) ? p.easing : "ease-in-out" });
      }
      return out.length ? out : null;
    }
    // The four sides of the edge in the order they were said: `border_1().border_t_0()` has no top.
    function edges(seq) {
      const v = [0, 0, 0, 0];
      let said = false;
      const SIDES = { "": [0, 1, 2, 3], t: [0], r: [1], b: [2], l: [3], x: [1, 3], y: [0, 2] };
      for (const [name, value] of seq) {
        let width = null, sides = null;
        if (name === "border_w") { width = num(value); sides = SIDES[""]; }
        else {
          const m = /^border(?:_([trblxy]))?(?:_(\d+))?$/.exec(name);
          if (!m) continue;
          sides = SIDES[m[1] ?? ""];
          width = m[2] !== undefined ? Number(m[2]) : value === true ? 1 : num(value);
        }
        if (width === null || value === false) continue;
        for (const i of sides) v[i] = width;
        said = true;
      }
      return said ? v : null;
    }
    export function boxStyle(s, seq) {
      const o = {};
      seq = seq ?? Object.entries(s);
      o.dir = last(seq, { flex_col: "column", flex_row: "row" }, s.flex ? "row" : "column");
      if (s.flex_wrap || s.flex_wrap_reverse) o.wrap = true;
      if (num(s.gap) !== null) o.gap = s.gap;
      if (num(s.gap_x) !== null) o.gapX = s.gap_x;
      if (num(s.gap_y) !== null) o.gapY = s.gap_y;
      const pad = four(seq, "p", "px", "py", "pt", "pr", "pb", "pl"); if (pad) o.padding = pad;
      const margin = four(seq, "m", "mx", "my", "mt", "mr", "mb", "ml"); if (margin) o.margin = margin;
      // Sizes in the order they were said: `.w(10).size(20)` is 20 wide, as gpui's.
      const SIZES_SAID = { size: ["w", "h"], size_full: ["w", "h"], w: ["w"], h: ["h"], w_full: ["w"], h_full: ["h"], min_w: ["minW"],
        min_h: ["minH"], max_w: ["maxW"], max_h: ["maxH"] };
      for (const [name, value] of seq) {
        const to = SIZES_SAID[name];
        if (!to) continue;
        const v = name.endsWith("_full") ? (value === false ? null : "full") : value === undefined ? undefined : len(value);
        for (const n of to) { if (v === undefined) delete o[n]; else if (v !== null) o[n] = v; }
      }
      // A share of the parent as a least or most is the parent's whole only, as the gallery uses it.
      for (const n of ["minW", "minH", "maxW", "maxH"]) if (o[n] !== undefined && typeof o[n] !== "number") delete o[n];
      // gpui's flex_1 is grow 1, shrink 1, from nothing: the item is its share of what is left.
      for (const [name, value] of seq) {
        if (name === "flex_1") { o.grow = 1; o.shrink = 1; o.basis = 0; }
        else if (name === "flex_auto") { o.grow = 1; o.shrink = 1; delete o.basis; }
        else if (name === "flex_initial") { o.grow = 0; o.shrink = 1; delete o.basis; }
        else if (name === "flex_none") { o.grow = 0; o.shrink = 0; delete o.basis; }
        else if (name === "flex_grow") o.grow = num(value) ?? 1;
        else if (name === "flex_shrink") o.shrink = num(value) ?? 1;
        else if (name === "flex_shrink_0") o.shrink = 0;
        else if (name === "flex_shrink_1") o.shrink = 1;
        else if (name === "flex_basis" && len(value) !== null) o.basis = len(value);
      }
      o.items = last(seq, { items_center: "center", items_start: "start", items_end: "end", items_baseline: "start", items_stretch: "stretch" }, "stretch");
      const self = last(seq, { self_center: "center", self_start: "start", self_end: "end", self_baseline: "start", self_stretch: "stretch" }, null);
      if (self) o.self = self;
      o.justify = last(seq, { justify_center: "center", justify_start: "start", justify_end: "end", justify_between: "between", justify_around: "around", justify_evenly: "evenly" }, "start");
      if (color(s.bg)) o.bg = s.bg;
      const edge = edges(seq);
      if (edge && edge.some((w) => w > 0)) o.border = { width: edge.every((w) => w === edge[0]) ? edge[0] : edge, color: color(s.border_color) ?? "#80808040" };
      let radius = num(s.rounded); for (const k in RADII) if (s[k]) radius = RADII[k];
      if (radius !== null && radius !== undefined) o.radius = radius;
      if (num(s.opacity) !== null) o.opacity = Math.min(1, Math.max(0, s.opacity));
      if (s.invisible && !s.visible) o.opacity = 0;
      const shadow = last(seq, SHADOWS, 0); if (shadow) o.shadow = shadow;
      if (s.overflow_hidden || s.overflow_x_hidden || s.overflow_y_hidden) o.clip = true;
      const scroll = last(seq, { overflow_scroll: "both", overflow_scrollbar: "both", overflow_y_scroll: "y", overflow_y_scrollbar: "y", overflow_x_scroll: "x", overflow_x_scrollbar: "x" }, null);
      if (scroll) o.scroll = scroll;
      const side = (name) => (s[name + "_0"] ? 0 : num(s[name]));
      if (s.absolute) {
        const inset = s.inset_0 ? 0 : null;
        o.absolute = { top: side("top") ?? inset, left: side("left") ?? inset, right: side("right") ?? inset, bottom: side("bottom") ?? inset };
      } else if (["top", "left", "right", "bottom"].some((k) => (side(k) ?? 0) !== 0)) {
        // Relative (gpui's default): moved from its place, its room kept.
        o.offset = { top: side("top") ?? 0, left: side("left") ?? 0, right: side("right") ?? 0, bottom: side("bottom") ?? 0 };
      }
      const t = transitions(seq); if (t) o.transition = t;
      const l = loops(seq); if (l) o.loop = l;
      if (num(s.spin) !== null) o.spin = s.spin;
      return o;
    }
    const delta = (s) => {
      if (!s) return null;
      const o = {};
      if (color(s.bg)) o.bg = s.bg;
      if (color(s.text_color)) o.color = s.text_color;
      if (num(s.opacity) !== null) o.opacity = s.opacity;
      if (color(s.border_color)) o.borderColor = s.border_color;
      return Object.keys(o).length ? o : null;
    };
    export function toNode(v, inherited, path = "") {
      if (v === null || v === undefined || v === false || v === true) return null;
      if (typeof v === "string" || typeof v === "number") return { type: "text", props: { text: String(v), ...inherited }, children: [] };
      if (!isElement(v)) return null;
      const el = v;
      const text = textStyle(el._style, inherited ?? {});
      // herdr's Input and Textarea (S2): Coral's own field, unstyled as herdr's is, in a box that takes the element's
      // place. What is typed comes back to the state (its value, then its "change" listeners); Return is "submit".
      if (el._kind === "input") {
        const st = el._state;
        const said = st?._placeholder ?? "";
        const field = { type: "input", props: { value: st?._value ?? "", placeholder: said, label: el._label ?? (said || "Text field"), plain: true } };
        for (const k of ["size", "color", "family", "weight"]) if (text[k] !== undefined) field.props[k] = text[k];
        const change = keep((p) => st?.__emit("change", p?.value), path + "~change");
        const submit = keep((p) => st?.__emit("submit", p?.value), path + "~submit");
        if (change) field.props.onChange = change;
        if (submit) field.props.onSubmit = submit;
        const box = { type: "box", props: { style: boxStyle(el._style, el._seq) }, children: [{ ...field, children: [] }] };
        if (el._id) box.key = el._id;
        return box;
      }
      const props = { style: boxStyle(el._style, el._seq) };
      const hover = delta(el._hover), active = delta(el._active);
      if (hover) props.hover = hover;
      if (active) props.active = active;
      // A press is herdr's mouse-down, up and click, in that order, as one handler.
      const { down, up, click } = el._on;
      if (down || up || click) props.onPress = keep(() => { down?.(PRESS, context); up?.(PRESS, context); click?.(PRESS, context); }, path);
      if (el._label) props.label = el._label;
      if (el._tip) props.tooltip = el._tip;
      if (el._role) props.role = el._role;
      let kids = el._kids;
      // herdr's `frames(list, ms)`: the element's words are each of the list in turn, run by Coral.
      const said = Array.isArray(el._style.frames) ? el._style.frames : null;
      // `frames(list, ms)` keeps both; `frames(list)` the list alone.
      const [list, ms] = said && Array.isArray(said[0]) ? said : [said, undefined];
      if (Array.isArray(list) && list.length) {
        const words = list.slice(0, 64).map(String);
        kids = [{ __frames: words, interval: Math.max(16, num(ms) ?? 100) }, ...kids.filter((k) => typeof k !== "string" && typeof k !== "number")];
      }
      const children = kids.map((k, i) => (k && k.__frames
        ? { type: "text", props: { text: k.__frames[0], ...text, frames: k.__frames, interval: k.interval }, children: [] }
        : toNode(k, text, path + "/" + (k instanceof Element && k._id ? k._id : String(i))))).filter(Boolean);
      // herdr's `svg(path)` and `image(path)`: the mod's own picture filling the element. An svg is one color, the
      // words' around it unless it says its own.
      if (el._kind === "svg" || el._kind === "img") {
        const picture = { type: "image", props: { src: assetPath(el._src), fit: "contain" }, children: [] };
        if (el._kind === "svg") picture.props.tint = color(el._style.text_color) ?? text.color ?? "text";
        if (el._label) picture.props.alt = el._label; else picture.props.decorative = true;
        if (picture.props.src) children.unshift(picture);
      }
      const node = { type: "box", props, children };
      if (el._id) node.key = el._id;
      return node;
    }
    """#

    static let kit = #"""
    import { div, h_flex, v_flex, span, px, rems, relative, Element, picture } from "coral/herdr/elements";
    export { div, h_flex, v_flex, span, px, rems, relative };
    // herdr's base class: `class extends View`, `init(props, cx)` once, `render(cx)` each draw (AGENTS.md 1017).
    export class View {}
    // The mod's own pictures (S2): an svg drawn in one color, an image in its own.
    export const svg = (path) => picture("svg", path);
    export const img = (path) => picture("img", path);
    export const image = img;
    export const canvas = () => div();
    export const anchored = () => div();
    export const deferred = (e) => e;
    export const list = () => div();
    export const Background = {};
    // A drawn path (3 gallery mods): its calls kept, drawn as nothing until S2.
    export class PathBuilder {
      static fill() { return new PathBuilder(); }
      static stroke() { return new PathBuilder(); }
      move_to() { return this; } line_to() { return this; } curve_to() { return this; } cubic_bezier_to() { return this; }
      arc_to() { return this; } close() { return this; } build() { return this; }
    }
    // gpui's hsla(h, s, l, a), each 0 to 1, as #rrggbbaa: Coral draws hex.
    export function hsla(h, s, l, a) {
      const f = (n) => { const k = (n + h * 12) % 12; const c = l - s * Math.min(l, 1 - l) * Math.max(-1, Math.min(k - 3, 9 - k, 1)); return Math.round(Math.min(1, Math.max(0, c)) * 255); };
      const hex = (v) => v.toString(16).padStart(2, "0");
      return "#" + hex(f(0)) + hex(f(8)) + hex(f(4)) + hex(Math.round(Math.min(1, Math.max(0, a ?? 1)) * 255));
    }
    export const rgb = (n) => "#" + Number(n).toString(16).padStart(6, "0");
    export const rgba = (n) => "#" + Number(n).toString(16).padStart(8, "0");
    """#

    /// gpui-base: herdr's flex helpers and its controls. Controls Coral draws as its own come in S2; here a control
    /// is a plain element so a mod that uses one still draws.
    static let base = #"""
    import { div, h_flex, v_flex, span, px, rems, NAMES, Element, currentContext } from "coral/herdr/elements";
    export { div, h_flex, v_flex, span, px, rems };
    // A control: called (`Button("Save")`), made (`new Input(state)`) or built (`Button.new(id)`), it is an element here;
    // Coral's own controls take their place in S2.
    const control = (name) => {
      function Control(...args) {
        // herdr's Button lays out what it holds in a row, as its own interior does (S2: kanso's menu rows, side by side).
        const el = name === "Button" ? h_flex() : div();
        if (name === "Button" && (typeof args[0] === "string" || typeof args[0] === "number")) el.id(args[0]);
        const label = args.find((a) => typeof a === "string");
        // Only the controls whose words are their first argument; a Button's or an Icon's is its id or its icon.
        if (label !== undefined && (name === "Label" || name === "Kbd" || name === "TextView")) el.child(label);
        return el;
      }
      Control.new = (...args) => Control(...args);
      return Control;
    };
    // A control's state: what a mod reads back keeps what it set.
    class State {
      constructor() { this._value = ""; this._offset = { x: 0, y: 0 }; this._placeholder = ""; this._on = {}; }
      // herdr's own way to make one: `InputState.new({ value, placeholder })`.
      static new(o) {
        const state = new this();
        if (typeof o === "string") state._value = o;
        else if (o) { if (o.value != null) state._value = String(o.value); if (o.placeholder != null) state._placeholder = String(o.placeholder).slice(0, 200); }
        return state;
      }
      // herdr's listeners: "change", "submit", "focus", "blur". Coral's field says change and submit.
      on(event, fn) { if (typeof fn !== "function") return false; (this._on[String(event)] ??= []).push(fn); return true; }
      __emit(event, value) {
        if (typeof value === "string") this._value = value.slice(0, 10000);
        for (const fn of this._on[event] ?? []) fn({ value: this._value }, currentContext());
      }
      set_placeholder(p) { this._placeholder = String(p ?? "").slice(0, 200); return this; }
      value() { return this._value; } text() { return this._value; } set_value(v) { this._value = String(v ?? ""); return this; }
      set_text(v) { return this.set_value(v); } placeholder() { return this; } default_value(v) { return this.set_value(v); }
      focus() { return this; } is_focused() { return false; } offset() { return this._offset; } set_offset(o) { this._offset = o; return this; }
      scroll_to_item() { return this; } scroll_to_bottom() { return this; } scroll_to_top() { return this; } multi_line() { return this; }
      rows() { return this; } auto_grow() { return this; } cursor() { return 0; } selected_text() { return ""; }
    }
    // Any other call on a state (`.on("change", fn)`, `.set_auto_grow(true)`) is kept and does nothing until S2 draws
    // Coral's own fields.
    for (const name of [...NAMES, "on", "off", "subscribe", "set_auto_grow", "set_placeholder", "set_masked", "set_disabled"]) {
      if (!(name in State.prototype) && name !== "then") State.prototype[name] = function () { return this; };
    }
    export class InputState extends State {}
    export class TextareaState extends State {}
    export class EditorState extends State {}
    export class SliderState extends State {}
    export class ScrollHandle extends State {}
    export class VirtualListScrollHandle extends State {}
    export const Button = control("Button");
    export const Label = control("Label");
    export const Icon = control("Icon");
    export const Divider = () => div();
    export const Popup = control("Popup");
    export const Popover = control("Popover");
    export const HoverCard = control("HoverCard");
    export const TextView = control("TextView");
    export const Kbd = control("Kbd");
    // A field over a state (S2): `Input.new(state)`, `Textarea.new(state)`.
    const field = (multi) => {
      function Field(state) { const el = new Element("input"); el._state = state instanceof State ? state : null; el._multi = multi; return el; }
      Field.new = Field;
      return Field;
    };
    export const Input = field(false);
    export const NumberInput = field(false);
    export const Textarea = field(true);
    export const Editor = control("Editor");
    export const Select = control("Select");
    export const Checkbox = control("Checkbox");
    export const Switch = control("Switch");
    export const Toggle = control("Toggle");
    export const Slider = control("Slider");
    export const SliderTrack = control("SliderTrack");
    export const SliderThumb = control("SliderThumb");
    export const SliderIndicator = control("SliderIndicator");
    // A bar placed by the mod for a scroll area of the same id (S2): Coral's scroll areas draw the system's own bar, so
    // this one takes no room and draws nothing.
    export const Scrollbar = Object.assign(control("Scrollbar"), { vertical: () => div(), horizontal: () => div() });
    export const v_virtual_list = (...args) => v_flex();
    """#

    /// `herdr`: reads from the data of the call, acts as `coral/host` acts, powers refused until S5, what Coral never
    /// does refused always (map §1.3).
    static let herdr = #"""
    import { effect } from "coral/host-native";
    import { run as hostRun, shared as hostShared, setShared as hostSetShared, notify as hostNotify, copy as hostCopy,
             playSound as hostPlaySound, setBadge as hostSetBadge } from "coral/host";
    let data = {};
    export function __setData(d) { data = d ?? {}; }
    const LIGHT = { background: "#ffffff", foreground: "#1a1a1f", muted: "#6b6b73", dim: "#9a9aa2", border: "#e3e3e8",
      accent: "#ff7061", accent_foreground: "#ffffff", surface: "#f7f7f9", raised: "#ffffff", popover: "#ffffff",
      canvas: "#ececf0", hover: "#0000000a", selected: "#00000012", input: "#e3e3e8", ring: "#ff7061",
      done: "#1f8547", working: "#2f6fd6", blocked: "#c72924", idle: "#6b6b73", unknown: "#9a9aa2",
      solid: "#1a1a1f", solid_foreground: "#ffffff", terminal_foreground: "#1a1a1f" };
    const DARK = { background: "#26262b", foreground: "#e3e3e8", muted: "#8c8c94", dim: "#64646c", border: "#3a3a40",
      accent: "#ff7061", accent_foreground: "#ffffff", surface: "#1f1f24", raised: "#2e2e34", popover: "#2e2e34",
      canvas: "#18181c", hover: "#ffffff0d", selected: "#ffffff17", input: "#3a3a40", ring: "#ff7061",
      done: "#4dc773", working: "#6aa1ff", blocked: "#ff6b62", idle: "#8c8c94", unknown: "#64646c",
      solid: "#e3e3e8", solid_foreground: "#18181c", terminal_foreground: "#e3e3e8" };
    export function theme() { const t = data.theme === "dark" ? DARK : LIGHT; return { ...t, chrome: t.surface, selection: t.selected, dark: data.theme === "dark" }; }
    export function themes() { return []; }
    export function props() { return data.props ?? {}; }
    export function placement() { return data.placement ?? null; }
    export function checking() { return false; }

    // Live data (S3, map §1.3): herdr's shapes made from what Coral hands the call. `workspace` (every project and its
    // tabs) comes only with the person's yes to "Sees your projects and tabs" (reads: workspace); without it a space
    // list is empty and agents() is the shown project's, from the data every view has. `focus` and `app` are the
    // window's. A space is a project, a tab is a tab, and a tab is its one pane. Nothing here is more than Coral gave.
    const STATUS = { needsYou: "blocked", working: "working", done: "done", idle: "idle" };
    const status = (s) => (typeof s === "string" ? STATUS[s] ?? null : null);
    const ms = (iso) => { if (typeof iso !== "string") return null; const t = Date.parse(iso); return Number.isFinite(t) ? t : null; };
    const list = (v) => (Array.isArray(v) ? v : []);
    const text = (v) => (v == null ? "" : String(v));
    const projects = () => list(data.workspace?.projects);
    const kinds = () => list(data.app?.agents);
    const openTab = () => (data.focus?.tab == null ? null : String(data.focus.tab));
    // How a terminal shows (herdr's Program): an agent by Coral's name for its kind, any other tab a Terminal.
    function program(agent, kind) {
      if (!agent) return { key: "shell", name: "Terminal", icon: null, tint: false, tile: null, color: null, shell: true, agent: false };
      const known = kinds().find((k) => k.kind === kind);
      return { key: text(kind), name: text(known?.name ?? kind), icon: null, tint: false, tile: null, color: null, shell: false, agent: true };
    }
    const isAgent = (t) => t.kind === "agent";
    const tabName = (t) => text(t.title) || text(t.name) || "Terminal";
    function tabInfo(t, i) {
      const s = isAgent(t) ? status(t.status) : null;
      return { id: text(t.id), index: i + 1, name: tabName(t), named: Boolean(t.title), active: t.open === true, status: s,
        panes: 1, zoomed: t.pair?.zoomed === true, settled: t.settled === true, settled_at: ms(t.settledAt),
        changed_at: ms(t.since), working_since: s === "working" ? ms(t.since) : null };
    }
    export function spaces() {
      return projects().map((p, i) => ({
        id: text(p.id), index: i + 1, name: text(p.name), named: true, folder: text(p.path), machine: null,
        branch: p.branch == null ? null : text(p.branch), active: p.open === true, status: status(p.status),
        tabs: list(p.tabs).map(tabInfo),
      }));
    }
    export function agents() {
      const open = openTab();
      if (data.workspace) {
        const out = [];
        for (const p of projects()) list(p.tabs).forEach((t, i) => {
          if (!isAgent(t)) return;
          out.push({ address: text(t.id), pane: text(t.id), space: text(p.id), space_name: text(p.name), tab: text(t.id),
            tab_index: i + 1, tab_name: tabName(t), status: status(t.status) ?? "idle", app: text(t.agent) || null,
            program: program(true, t.agent), title: text(t.title), seq: ms(t.since) ?? 0, pinned: t.pinned === true,
            focused: text(t.id) === open });
        });
        return out;
      }
      // The shown project's agents, which every view has.
      return list(data.agents).map((a, i) => ({ address: text(a.id), pane: text(a.id), space: "", space_name: text(data.project?.name),
        tab: text(a.id), tab_index: i + 1, tab_name: text(a.title) || text(a.name), status: status(a.status) ?? "idle",
        app: text(a.agent) || null, program: program(true, a.agent), title: text(a.title), seq: 0, pinned: false, focused: text(a.id) === open }));
    }
    export function panes() {
      const out = [];
      for (const p of projects()) for (const t of list(p.tabs)) {
        out.push({ pane: text(t.id), terminal: text(t.id), tab: text(t.id), title: tabName(t), cwd: t.folder == null ? null : text(t.folder),
          branch: text(t.branch) || null, status: isAgent(t) ? status(t.status) : null, app: isAgent(t) ? text(t.agent) || null : null,
          program: program(isAgent(t), t.agent), focused: t.open === true, zoomed: t.pair?.zoomed === true, movable: false });
      }
      return out;
    }
    export function terminals() {
      return panes().map((p) => ({ address: p.terminal, name: p.title, status: p.status, report: p.app, program: p.program,
        labels: {}, cwd: p.cwd, branch: p.branch }));
    }
    export function focused() {
      const f = data.focus;
      if (!f || f.project == null) return null;
      const tab = openTab();
      const pane = tab == null ? null : panes().find((p) => p.pane === tab);
      return { space: text(f.project), tab, pane: tab, terminal: tab, shown: null, agent: f.agent == null ? null : text(f.agent), cwd: pane?.cwd ?? null };
    }
    export function window() {
      const w = data.focus?.window ?? {};
      return { platform: "macos", titlebar: "none", buttons: false, maximized: false, fullscreen: w.fullScreen === true,
        active: w.active !== false, visible: true };
    }
    // This Mac only (K12a): herdr's null names this computer.
    export function machines() { return [{ name: null, layout: "ready" }]; }
    export function layout() { return null; }
    // A layout's `options` are set aside when it comes in (HerdrLayout), so none are declared here: herdr's answer for
    // a layout that declares none, and each mod takes its own default.
    export function layoutOptions() { return {}; }
    export function layouts() { return list(data.app?.layouts).map(text); }
    // Coral's actions a view may run, in herdr's shape: their names are Coral's, and run() takes them as they are.
    export function commands() {
      return list(data.app?.commands).map((c) => ({ name: text(c.name), about: text(c.title),
        args: list(c.args).map((a) => ({ name: text(a).replace(/\?$/, ""), required: !text(a).endsWith("?") })) }));
    }
    export function keys() { return []; }
    export function settings() { return { zoom: 1 }; }
    export function fonts() { return []; }
    // The agents Coral starts, as herdr's start menu reads them: `run` is what tab.new's argv takes.
    export function knownAgents() {
      return Promise.resolve(kinds().map((k) => ({ ...program(true, k.kind), run: [text(k.kind)], installed: k.installed === true })));
    }
    export function home() { return "/home"; }
    export function appHome() { return "/herdr"; }
    // A shared value set while drawing stays with this copy (Coral's view only draws); one set in a press is Coral's.
    const keptShared = new Map();
    export function shared(key) { const k = String(key); return keptShared.has(k) ? keptShared.get(k) : hostShared(k); }
    export function __forgetDrawn() { keptShared.clear(); }
    export function setShared(key, value) {
      const k = String(key);
      try { hostSetShared(k, value); keptShared.delete(k); }
      catch (e) { if (!(e instanceof TypeError && /view only draws/.test(String(e.message)))) throw e; keptShared.set(k, value ?? null); }
    }
    // herdr's run(): its names as Coral's actions (S3, map §1.3), its 1-based places as Coral's ids. What comes out is an
    // ordinary run(), which the app holds to every rule a mod's run has; nothing here decides what may run. A name Coral
    // doesn't run goes in the mod's log, never a throw: one would start the copy over and undo the rest of the press.
    const active = () => spaces().find((s) => s.active) ?? null;
    const tabOf = (a) => (a.id != null ? text(a.id) : openTab());
    const at = (items, index) => { const n = Number(index); return Number.isInteger(n) && n >= 1 ? items[n - 1] ?? null : null; };
    const has = (o, key) => o[key] !== undefined && o[key] !== null;
    function spaceStep(by) {
      const all = spaces(), i = all.findIndex((s) => s.active);
      if (all.length === 0) return null;
      // None shown: next is the first, previous the last.
      const to = i < 0 ? (by > 0 ? 0 : all.length - 1) : (i + by + all.length) % all.length;
      return ["project.switch", { project: all[to].id }];
    }
    // Coral's ⌃ places count the projects Projects lists: Home isn't one.
    function spaceMove(a) {
      const all = projects(), target = at(all, a.index);
      if (!has(a, "id") || !target || target.home === true) return "a place among the listed projects";
      const listed = all.filter((p) => p.home !== true);
      return ["project.move", { project: text(a.id), index: listed.findIndex((p) => p.id === target.id) }];
    }
    // tab.new { argv } is one of Coral's agents by its own word: no flags, no other program.
    function tabNew(a) {
      if (has(a, "mod")) return "a tab of a mod: not in Coral yet";
      const project = has(a, "space") ? { project: text(a.space) } : {};
      if (!has(a, "argv")) return ["tab.new", project];
      const argv = list(a.argv).map(text);
      const kind = kinds().find((k) => argv.length === 1 && k.kind === argv[0]);
      if (!kind) return "starts a program Coral doesn't start: only one of its agents, by name, with nothing after it";
      return ["agent.start", { kind: kind.kind, ...project, ...(has(a, "task") ? { task: text(a.task) } : {}) }];
    }
    const NEVER = {
      "terminal.paste": "a mod never types into a program", "terminal.copy": "a mod never reads a terminal",
      "terminal.select": "a mod never reads a terminal", "terminal.right_click": "a mod never presses inside a program",
      "terminal.kill": "a tab closes as Coral closes it", "terminal.keep": "not in Coral", "terminal.park": "not in Coral",
      "terminal.show": "not in Coral", "app.update": "the app's updates are the person's", "app.quit": "quitting is the person's",
      "app.reset": "the person's own", "mod.clone": "it writes files", "layout.clone": "it writes files", "layout.reset": "the person's own",
    };
    const TABLE = {
      "space.select": (a) => { const s = has(a, "id") ? { id: text(a.id) } : at(spaces(), a.index); return s ? ["project.switch", { project: s.id }] : "no such space"; },
      "space.next": () => spaceStep(1) ?? "no spaces", "space.prev": () => spaceStep(-1) ?? "no spaces",
      "space.new": (a) => (has(a, "folder") ? ["project.add", { folder: text(a.folder) }] : "a space without a folder: in Coral a project is a folder"),
      "space.close": (a) => { const id = has(a, "id") ? text(a.id) : active()?.id; return id ? ["project.remove", { project: id }] : "no space"; },
      "space.rename": (a) => { const id = has(a, "id") ? text(a.id) : active()?.id;
        return id ? ["project.rename", { project: id, ...(has(a, "name") ? { name: text(a.name) } : {}) }] : "no space"; },
      "space.move": spaceMove,
      "tab.select": (a) => { const id = has(a, "id") ? text(a.id) : at(active()?.tabs ?? [], a.index)?.id; return id ? ["tab.focus", { tab: id }] : "no such tab"; },
      "tab.next": () => ["tab.next", {}], "tab.prev": () => ["tab.previous", {}],
      "tab.new": tabNew,
      "tab.close": (a) => { const id = tabOf(a); return id ? ["tab.close", { tab: id }] : "no tab"; },
      "tab.rename": (a) => { const id = tabOf(a); return id ? ["tab.rename", { tab: id, ...(has(a, "name") ? { name: text(a.name) } : {}) }] : "no tab"; },
      "tab.move": (a) => { const n = Number(a.index); return has(a, "id") && Number.isInteger(n) && n >= 1 ? ["tab.move", { tab: text(a.id), index: n - 1 }] : "takes { id, index }"; },
      "tab.settle": (a) => ["tab.settle", has(a, "id") ? { tab: text(a.id) } : {}],
      "tab.unsettle": (a) => (has(a, "id") ? ["tab.unsettle", { tab: text(a.id) }] : "takes { id }"),
      "pane.focus": (a) => { const id = has(a, "terminal") ? a.terminal : a.pane; return id != null ? ["tab.focus", { tab: text(id) }] : "takes { pane } or { terminal }"; },
      "pane.zoom": (a) => ["split.zoom", has(a, "pane") ? { tab: text(a.pane) } : {}],
      "pane.split": (a) => (has(a, "mod") ? "a pane of a mod: not in Coral yet" : ["split.new", has(a, "pane") ? { tab: text(a.pane) } : {}]),
      "pane.close": (a) => { const id = has(a, "pane") ? text(a.pane) : openTab(); return id ? ["tab.close", { tab: id }] : "no pane"; },
      "pane.go": (a) => (a.direction === "left" ? ["split.focus.left", {}] : a.direction === "right" ? ["split.focus.right", {}] : "Coral's panes sit side by side: left or right"),
      "terminal.open": (a) => (has(a, "argv") ? tabNew(a) : ["tab.new", {}]),
      "terminal.peek": (a) => (has(a, "terminal") ? ["tab.peek", { tab: text(a.terminal) }] : "takes { terminal }"),
      "terminal.pin": (a) => { const id = has(a, "terminal") ? text(a.terminal) : openTab(); return id ? ["tab.pin", { tab: id }] : "no terminal"; },
      "terminal.scroll": (a) => (a.to === "top" || a.to === "bottom" ? ["terminal.scroll", { to: a.to }]
        : Number.isFinite(Number(a.pages)) && Math.round(Number(a.pages)) !== 0 ? ["terminal.scroll", { pages: Math.round(Number(a.pages)) }]
        : "Coral scrolls by pages or to the top or bottom"),
      "agent.next": () => ["agent.next", {}], "agent.prev": () => ["agent.previous", {}],
      "agent.focus": (a) => (has(a, "terminal") ? ["agent.focus", { tab: text(a.terminal) }] : "takes { terminal }"),
      "layout.switch": (a) => { if (has(a, "name")) return ["layout.use", { layout: text(a.name) }];
        const all = layouts(), i = all.indexOf(text(data.app?.layout)); return all.length ? ["layout.use", { layout: all[(i + 1) % all.length] }] : "no layouts"; },
      "mod.open": (a) => (has(a, "name") ? ["yours.open", { view: text(a.name), as: "floating" }] : "takes { name }"),
      "app.theme": (a) => (has(a, "name") ? ["look.theme", { theme: text(a.name) }] : "takes { name }"),
      "app.settings": () => ["settings.open", {}], "app.palette": () => ["search.open", {}],
      "window.maximize": () => ["window.zoom", {}],
    };
    // herdr's names that are Coral's too, with the same arguments (the layout's five are herdr's own in Coral).
    const SAME = new Set(["layout.show", "layout.hide", "layout.toggle", "layout.select", "layout.resize", "layout.set",
      "overlay.close", "app.help", "app.zoom_in", "app.zoom_out", "app.zoom_reset", "window.minimize", "window.close"]);
    // What it would run, or why it doesn't: [name, args] or a reason.
    export function __translate(name, args) {
      const n = text(name), a = args && typeof args === "object" && !Array.isArray(args) ? args : {};
      if (Object.prototype.hasOwnProperty.call(NEVER, n)) return n + " is not something Coral lets a mod do: " + NEVER[n];
      if (Object.prototype.hasOwnProperty.call(TABLE, n)) return TABLE[n](a);
      if (SAME.has(n)) return [n, a];
      // commands() lists Coral's own names: those run as they are, and the app says whether they may.
      if (list(data.app?.commands).some((c) => c.name === n)) return [n, a];
      return n + " is not in Coral yet";
    }
    export function run(name, args) {
      const out = __translate(name, args);
      if (typeof out === "string") { console.log("run(" + JSON.stringify(text(name)).slice(0, 60) + "): " + out); return null; }
      try { hostRun(out[0], out[1]); }
      catch (e) {
        // herdr's mods run while drawing (to restore a panel, say); Coral's view only draws. Said, not thrown.
        if (!(e instanceof TypeError && /view only draws/.test(String(e.message)))) throw e;
        console.log("run(" + JSON.stringify(text(name)).slice(0, 60) + "): only from a press in Coral, not while drawing");
      }
      return null;
    }
    export function notify(n) { return hostNotify(n); }
    export function playSound(name) { return hostPlaySound(name); }
    export function setBadge(text) { return hostSetBadge(text); }
    export function openOverlay() { throw new Error("openOverlay is not in Coral yet"); }
    export function closeOverlay() {}
    // herdr's agents list calls this while it draws, where Coral runs nothing: the latest order goes as `agents.order`
    // with the mod's next press (`__takeOrder`), and only when it changed. Every act of Coral's needs a person's.
    let agentOrder = null, agentOrderSent = null;
    export function setAgentOrder(addresses) {
      const said = JSON.stringify(Array.from(addresses ?? [], text).slice(0, 500));
      agentOrder = said === agentOrderSent ? null : said;
    }
    export function __takeOrder() {
      if (agentOrder === null) return null;
      agentOrderSent = agentOrder;
      agentOrder = null;
      return JSON.parse(agentOrderSent);
    }
    // A key of the mod's (a `keys` entry of Coral's mod.json) comes as onEvent("command", { name }): it ends every
    // nextCommand() waiting (S4). At most 8 wait; past that one never ends.
    const awaiting = [];
    export function nextCommand() {
      return new Promise((resolve) => {
        if (awaiting.length >= 8) { console.log("nextCommand: 8 waiting at once is Coral's most; the rest never end"); return; }
        awaiting.push(resolve);
      });
    }
    export function __command(payload) {
      const name = payload?.name;
      if (typeof name !== "string" || awaiting.length === 0) return false;
      for (const resolve of awaiting.splice(0)) resolve(name);
      return true;
    }
    const notYet = (name) => () => { throw new Error(name + " needs a power: Coral asks for it once, on the mod's card, before it runs"); };
    // A command's promise waits here for the event its answer comes back as (`__settle`). The names are this load's own:
    // an answer to an earlier load's command settles nothing of this one's.
    const waits = new Map();
    const load = "r" + Math.floor(Math.random() * 0x7fffffff).toString(36) + ":";
    let asked = 0;
    export function __settle(name, payload) {
      const wait = waits.get(name);
      if (!wait) return false;
      waits.delete(name);
      if (payload != null && typeof payload.code === "number") {
        wait.resolve({ code: payload.code, stdout: String(payload.stdout ?? ""), stderr: String(payload.stderr ?? ""), truncated: payload.truncated === true });
      } else {
        wait.reject(new Error(wait.what + ": " + String(payload?.error ?? "Coral didn't run it")));
      }
      return true;
    }
    export function exec(command, args, options) {
      return new Promise((resolve, reject) => {
        // Past this many, the oldest was never answered (the copy went to another project): it fails.
        if (waits.size >= 32) { const [old, wait] = waits.entries().next().value; waits.delete(old); wait.reject(new Error(wait.what + ": it was never answered")); }
        const name = load + (asked += 1).toString(36);
        // Throws while drawing (the promise fails): a command runs from a press.
        effect("herdr.exec", { argv: [String(command), ...Array.from(args ?? [], String)], options: { ...(options ?? {}) }, onResult: name });
        waits.set(name, { resolve, reject, what: String(command) });
      });
    }
    export const hc = notYet("hc");
    export const readTextFile = notYet("readTextFile");
    export const writeTextFile = notYet("writeTextFile");
    export const watchFolder = notYet("watchFolder");
    export const pickFolder = notYet("pickFolder");
    export const pickFiles = notYet("pickFiles");
    const never = (name, why) => () => { throw new Error(name + " is not something Coral lets a mod do: " + why); };
    export const setWindowTitle = never("setWindowTitle", "the window's title is Coral's");
    // Reading herdr's update state is harmless, and herdr's own sidebar footer reads it on every draw: Coral answers
    // "nothing waiting" (its own updates are Coral's, never a mod's to see or start). `app.update` stays refused.
    export function updates() {
      return { app: { version: "", ready: null, updates: false }, notes: [],
               core: { version: null, managed: null, ready: null, updating: false, error: null },
               checked: null, checks: false, checking: false };
    }
    export const telemetry = never("telemetry", "the person's own");
    export const copy = (text) => hostCopy(text);
    """#
}
