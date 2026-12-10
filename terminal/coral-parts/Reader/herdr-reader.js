// Coral's reader of a herdr mod's code (P8.9 S5, docs/36 §17.8): which calls it makes to what needs a power, as text.
// Runs only in the coral-parts sandbox, in a runtime of its own; the mod's source is a string here and none of it runs.
// It says what it found and decides nothing: every rule is HerdrPowers' (Swift), and the run-time match is the guard.
// Something missed or misread is refused when the mod asks for it, never run.
import { Parser } from "./acorn.js";

// acorn makes a RegExp of each literal, and the engine's compile of one never looks at the clock (a 450 KB pattern
// would hold it for minutes): here a literal's value is nothing, which is all the reader asks of it.
class Plain extends Parser {
  readRegexp() {
    const kept = globalThis.RegExp;
    globalThis.RegExp = function () { throw new Error("not read"); };
    try { return super.readRegexp(); } finally { globalThis.RegExp = kept; }
  }
  // acorn's own check of a pattern: not needed to find calls, and slow on a hostile one.
  validateRegExpFlags() {}
  validateRegExpPattern() {}
}

const APIS = new Set(["exec", "hc", "fetch", "readTextFile", "writeTextFile", "watchFolder", "pickFolder", "pickFiles"]);
// herdr's live data that is every project's and its tabs' (S3): the card's "Sees your projects and tabs".
const WORKSPACE = new Set(["spaces", "agents", "panes", "terminals"]);
const FS = new Set(["readFile", "writeFile", "readdir", "mkdir", "unlink", "rmdir", "rm", "exists", "stat", "appendFile", "rename",
                    "copyFile", "readFileSync", "writeFileSync", "existsSync", "readdirSync"]);
const MAX_STEPS = 400000, MAX_ALTS = 16, MAX_CALLS = 400, DEPTH = 24, HOPS = 3, MAX_WORD = 8192, MAX_ITEMS = 256;

const C = (v) => ({ t: "c", v });
const D = (n, k) => ({ t: "d", n: n ?? "value", k: k ?? null });
const alts = (v) => (v.t === "u" ? v.alts : [v]);
const union = (list) => {
  const out = [], seen = new Set();
  for (const v of list.flatMap(alts)) {
    const key = v.t === "c" ? "c" + typeof v.v + v.v : null;
    if (key !== null) { if (seen.has(key)) continue; seen.add(key); }
    out.push(v);
  }
  if (out.length > MAX_ALTS) return D("value");
  return out.length === 1 ? out[0] : { t: "u", alts: out };
};
// Every pick of one alternative a position, or null when there are too many.
const product = (lists) => {
  let out = [[]];
  for (const list of lists) {
    out = out.flatMap((head) => list.map((v) => [...head, v]));
    if (out.length > MAX_ALTS) return null;
  }
  return out;
};

export function read(files, entry) {
  let steps = 0;
  const spend = () => { if (++steps > MAX_STEPS) throw new Error("too much to read"); };
  const modules = new Map(), unread = [], nodes = [];

  // ---- The files main.js reaches.
  const join = (from, rel) => {
    const parts = from.split("/").slice(0, -1);
    for (const s of rel.split("/")) { if (s === "." || s === "") continue; if (s === "..") parts.pop(); else parts.push(s); }
    return parts.join("/");
  };
  const own = (o, k) => Object.prototype.hasOwnProperty.call(o, k);
  const find = (name) => [name, name + ".js", name + "/index.js"].find((n) => own(files, n)) ?? null;
  function load(name) {
    if (modules.has(name)) return;
    const m = { name, ast: null, imports: new Map(), exports: new Map(), stars: [], vars: new Map(), top: null };
    modules.set(name, m);
    try {
      m.ast = Plain.parse(files[name], { ecmaVersion: "latest", sourceType: "module", allowHashBang: true });
    } catch (e) { if (unread.length < 64) unread.push({ file: name, why: String(e.message).slice(0, 120) }); return; }
    for (const s of m.ast.body) {
      const from = s.source?.value;
      if (typeof from === "string" && from.startsWith(".")) {
        const to = find(join(name, from));
        if (to) load(to); else if (unread.length < 64) unread.push({ file: name, why: "imports a file outside the mod" });
      }
    }
  }
  load(entry);
  const unreadable = (file, why) => { if (unread.length < 64) unread.push({ file, why }); };

  // ---- Scopes: what each name stands for.
  const refs = new Map(), parents = new Map(), home = new Map();
  const kids = (n) => {
    const out = [];
    for (const k in n) {
      if (k === "type" || k === "start" || k === "end") continue;
      const v = n[k];
      if (Array.isArray(v)) { for (const x of v) if (x && typeof x.type === "string") out.push(x); }
      else if (v && typeof v.type === "string") out.push(v);
    }
    return out;
  };
  const isFn = (n) => n.type === "FunctionDeclaration" || n.type === "FunctionExpression" || n.type === "ArrowFunctionExpression";
  const declare = (scope, name, info) => {
    const had = scope.names.get(name);
    if (had && had.kind !== "param") { had.writes += 1; return had; }
    const v = { name, kind: "var", init: null, path: [], writes: 0, mutated: false, ...info };
    scope.names.set(name, v);
    return v;
  };
  // A pattern's names, with the path each takes from the value it is taken from.
  function pattern(scope, p, info, path = []) {
    if (!p) return;
    switch (p.type) {
    case "Identifier": refs.set(p, declare(scope, p.name, { ...info, path })); break;
    case "AssignmentPattern": pattern(scope, p.left, { ...info, fallback: p.right }, path); break;
    case "ObjectPattern":
      for (const x of p.properties) {
        if (x.type === "RestElement") pattern(scope, x.argument, { ...info, init: null, kind: "rest" }, path);
        else pattern(scope, x.value, info, [...path, x.computed ? null : x.key.name ?? x.key.value]);
      }
      break;
    case "ArrayPattern": p.elements.forEach((x, i) => { if (x) pattern(scope, x, info, [...path, i]); }); break;
    case "RestElement": pattern(scope, p.argument, { ...info, rest: true }, path); break;
    }
  }
  const newScope = (up, fn) => ({ up, fn, names: new Map() });
  const fnScope = (s) => { while (s.up && !s.fn) s = s.up; return s; };
  const later = [], assigned = [];
  function scan(n, scope, m, parent) {
    spend();
    parents.set(n, parent);
    home.set(n, m);
    if (n.type === "CallExpression" || n.type === "NewExpression") nodes.push(n);
    let inner = scope;
    if (isFn(n)) {
      if (n.type === "FunctionDeclaration" && n.id) declare(scope, n.id.name, { kind: "fn", init: n, m });
      inner = newScope(scope, true);
      if (n.type === "FunctionExpression" && n.id) declare(inner, n.id.name, { kind: "fn", init: n, m });
      n.params.forEach((p, i) => pattern(inner, p, { kind: "param", fn: n, index: i, m }));
    } else if (n.type === "ClassDeclaration" && n.id) {
      declare(scope, n.id.name, { kind: "class", init: n, m });
    } else if (n.type === "BlockStatement" && !(parent && isFn(parent)) || n.type === "ForStatement" || n.type === "ForOfStatement"
               || n.type === "ForInStatement" || n.type === "SwitchStatement") {
      inner = newScope(scope, false);
    } else if (n.type === "CatchClause") {
      inner = newScope(scope, false);
      pattern(inner, n.param, { kind: "other", m });
    } else if (n.type === "VariableDeclaration") {
      const to = n.kind === "var" ? fnScope(scope) : scope;
      const loop = parent && (parent.type === "ForOfStatement" || parent.type === "ForInStatement") && parent.left === n;
      for (const d of n.declarations) {
        pattern(to, d.id, loop ? { kind: "each", init: parent.type === "ForOfStatement" ? parent.right : null, m }
          : { kind: n.kind, init: d.init, writes: d.init ? 0 : 1, m });
      }
    } else if (n.type === "ImportDeclaration") {
      for (const s of n.specifiers) {
        const what = s.type === "ImportDefaultSpecifier" ? "default" : s.type === "ImportNamespaceSpecifier" ? "*" : s.imported.name ?? s.imported.value;
        declare(scope, s.local.name, { kind: "import", from: n.source.value, what, m });
      }
      return;
    }
    if (n.type === "ImportExpression") unreadable(m.name, "loads code while it runs");
    // A pattern assigned to, or a loop's own names that aren't declared there.
    if (n.type === "AssignmentExpression" && n.left.type !== "Identifier") assigned.push([n.left, scope]);
    if ((n.type === "ForOfStatement" || n.type === "ForInStatement") && n.left.type !== "VariableDeclaration") assigned.push([n.left, inner]);
    if (n.type === "Identifier") later.push([n, scope, parent]);
    for (const k of kids(n)) scan(k, inner, m, n);
  }
  for (const m of modules.values()) {
    if (!m.ast) continue;
    m.top = newScope(null, true);
    scan(m.ast, m.top, m, null);
  }
  const lookup = (scope, name) => { for (let s = scope; s; s = s.up) { const v = s.names.get(name); if (v) return v; } return null; };
  const MUTATES = new Set(["push", "unshift", "splice", "pop", "shift", "sort", "reverse", "fill", "set", "assign"]);
  for (const [id, scope, parent] of later) {
    if (refs.has(id)) continue;
    if (parent?.type === "MemberExpression" && parent.property === id && !parent.computed) continue;
    if ((parent?.type === "Property" || parent?.type === "MethodDefinition" || parent?.type === "PropertyDefinition") && parent.key === id && !parent.computed && parent.value !== id) continue;
    const v = lookup(scope, id.name);
    if (!v) continue;
    refs.set(id, v);
    if (parent?.type === "AssignmentExpression" && parent.left === id || parent?.type === "UpdateExpression") v.writes += 1;
    if (parent?.type === "MemberExpression" && parent.object === id) {
      const g = parents.get(parent);
      if (g?.type === "CallExpression" && g.callee === parent && MUTATES.has(parent.property.name)) v.mutated = true;
      if (g?.type === "AssignmentExpression" && g.left === parent) v.mutated = true;
    }
  }
  for (const [left, scope] of assigned) (function walk(p) {
    switch (p?.type) {
    case "Identifier": { const v = lookup(scope, p.name); if (v) v.writes += 1; break; }
    case "ArrayPattern": p.elements.forEach(walk); break;
    case "ObjectPattern": p.properties.forEach((x) => walk(x.type === "RestElement" ? x.argument : x.value)); break;
    case "AssignmentPattern": walk(p.left); break;
    case "RestElement": walk(p.argument); break;
    }
  })(left);
  // What a module gives by name.
  for (const m of modules.values()) {
    for (const s of m.ast?.body ?? []) {
      if (s.type === "ExportDefaultDeclaration") m.exports.set("default", { node: s.declaration });
      else if (s.type === "ExportAllDeclaration" && typeof s.source.value === "string") m.stars.push(s.source.value);
      else if (s.type === "ExportNamedDeclaration") {
        if (s.declaration?.id) m.exports.set(s.declaration.id.name, { v: m.top.names.get(s.declaration.id.name) });
        for (const d of s.declaration?.declarations ?? []) {
          const names = newScope(null, true);
          const walk = (p) => {
            if (p.type === "Identifier") m.exports.set(p.name, { v: m.top.names.get(p.name) });
            else for (const k of kids(p)) walk(k);
          };
          void names; walk(d.id);
        }
        for (const x of s.specifiers) {
          const out = x.exported.name ?? x.exported.value, local = x.local.name ?? x.local.value;
          m.exports.set(out, s.source ? { from: s.source.value, what: local } : { v: m.top.names.get(local) });
        }
      }
    }
  }

  // ---- What a name from another module is.
  function imported(m, from, what, depth) {
    if (depth > DEPTH) return D(what);
    if (from.startsWith(".")) {
      const to = find(join(m.name, from));
      const mod = to ? modules.get(to) : null;
      if (!mod) return D(what);
      if (what === "*") return { t: "module", m: mod };
      const e = mod.exports.get(what);
      if (e?.v) return variable(e.v, null, depth + 1);
      if (e?.node) return ev(e.node, null, depth + 1);
      if (e?.from) return imported(mod, e.from, e.what, depth + 1);
      for (const s of mod.stars) { const v = imported(mod, s, what, depth + 1); if (v.t !== "d") return v; }
      return D(what);
    }
    if (from === "herdr") return what === "*" || what === "default" ? { t: "herdr" } : { t: "api", name: what };
    const bare = from.replace(/^node:/, "");
    if (bare === "fs/promises" || bare === "fs") return what === "*" || what === "default" || what === "promises" ? { t: "fs" } : { t: "api", name: "fs." + what };
    if (bare === "child_process") return { t: "api", name: "child_process" };
    if (bare === "net" || bare === "websocket") return { t: "api", name: "socket" };
    if (bare === "path") return what === "*" || what === "default" ? { t: "path" } : { t: "api", name: "path." + what };
    if (bare === "process" && (what === "run")) return { t: "api", name: "exec" };
    return D(what);
  }
  const member = (o, key, depth) => {
    switch (o.t) {
    case "u": return union(o.alts.map((a) => member(a, key, depth)));
    case "herdr": return { t: "api", name: String(key) };
    case "fs": return key === "promises" ? o : { t: "api", name: "fs." + key };
    case "path": return { t: "api", name: "path." + key };
    case "module": { const e = o.m.exports.get(key); return e?.v ? variable(e.v, null, depth + 1) : e?.node ? ev(e.node, null, depth + 1) : D(String(key)); }
    case "o": return o.map.get(String(key)) ?? D(String(key));
    case "l": return typeof key === "number" && o.items[key] && !o.items.slice(0, key + 1).some((x) => x.t === "rest") ? o.items[key]
        : key === "length" ? D("count", "int") : D(String(key));
    default: return D(key === "length" ? "count" : String(key), key === "length" ? "int" : null);
    }
  };
  function variable(v, env, depth) {
    spend();
    if (depth > DEPTH) return D(v.name);
    const bound = env?.get(v);
    if (bound) return bound;
    if (v.kind === "import") return imported(v.m, v.from, v.what, depth + 1);
    if (v.kind === "fn") return v.writes ? D(v.name) : { t: "fn", node: v.init };
    if (v.kind === "class") return { t: "class", node: v.init };
    if (v.kind === "param") return { t: "d", n: v.name, k: null, param: v };
    if (v.kind === "each") {
      const list = v.init ? ev(v.init, env, depth + 1) : null;
      if (list?.t === "l" && list.items.length && list.items.every((x) => x.t !== "rest")) {
        return union(list.items.map((x) => v.path.reduce((a, k) => member(a, k, depth), x)));
      }
      return D(v.name);
    }
    if (v.writes > 0 || v.mutated || !v.init || v.rest) return D(v.name);
    let value = ev(v.init, env, depth + 1);
    for (const k of v.path) value = k === null ? D(v.name) : member(value, k, depth);
    if (value.t === "d" && v.fallback) value = union([value, ev(v.fallback, env, depth + 1)]);
    return value.t === "d" && !value.param ? { ...value, n: v.name } : value;
  }
  const classOf = (n) => { for (let p = n; p; p = parents.get(p)) if (p.type === "ClassDeclaration" || p.type === "ClassExpression") return p; return null; };
  const fnOf = (n) => { for (let p = parents.get(n); p; p = parents.get(p)) if (isFn(p)) return p; return null; };
  const written = new Map();
  for (const m of modules.values()) if (m.ast) (function walk(n) {
    if (n.type === "AssignmentExpression" && n.left.type === "MemberExpression" && n.left.object.type === "ThisExpression") {
      const c = classOf(n);
      if (c) { if (!written.has(c)) written.set(c, new Set()); written.get(c).add(n.left.property.name); }
    }
    for (const k of kids(n)) walk(k);
  })(m.ast);
  // The one expression a short function gives back.
  const gives = (fn) => {
    if (fn.body.type !== "BlockStatement") return fn.body;
    const r = fn.body.body.filter((s) => s.type === "ReturnStatement");
    return r.length === 1 && fn.body.body.every((s) => s.type === "ReturnStatement" || s.type === "VariableDeclaration") ? r[0].argument : null;
  };
  function bind(fn, args, env, depth) {
    const out = new Map(env ?? []);
    for (const v of paramsOf(fn)) {
      let value;
      if (v.rest && v.path.length === 0) {
        value = { t: "l", items: args.slice(v.index) };
      } else {
        value = args[v.index];
        if (value === undefined && args.some((a) => a?.t === "rest")) value = D(v.name);
        for (const k of v.path) value = value === undefined ? undefined : k === null ? D(v.name) : member(value, k, depth);
      }
      const missing = value === undefined || value.t === "c" && value.v === undefined;
      if (missing) value = v.fallback ? ev(v.fallback, env, depth + 1) : C(undefined);
      out.set(v, value);
    }
    return out;
  }
  const params = new Map();
  for (const v of refs.values()) if (v.kind === "param") { if (!params.has(v.fn)) params.set(v.fn, new Set()); params.get(v.fn).add(v); }
  const paramsOf = (fn) => params.get(fn) ?? [];
  const list = (nodesOf, env, depth) => {
    const out = [];
    for (const x of nodesOf) {
      // Past this many, the rest is a list Coral can't tell.
      if (out.length > MAX_ITEMS) return [...out.slice(0, MAX_ITEMS), { t: "rest", of: D("value") }];
      if (x === null) { out.push(C(undefined)); continue; }
      if (x.type !== "SpreadElement") { out.push(ev(x, env, depth + 1)); continue; }
      const v = ev(x.argument, env, depth + 1);
      if (v.t === "l") out.push(...v.items.slice(0, MAX_ITEMS + 1)); else out.push({ t: "rest", of: v });
    }
    return out;
  };
  const text = (v) => (v.t === "c" ? String(v.v) : null);
  function concat(parts) {
    const picks = product(parts.map(alts));
    if (!picks) return D("value");
    if (picks.some((ps) => ps.reduce((n, p) => n + (p.t === "c" ? String(p.v).length : p.t === "p" ? p.parts.reduce((m, x) => m + (x.t === "c" ? String(x.v).length : 1), 0) : 1), 0) > MAX_WORD)) return D("value");
    return union(picks.map((ps) => {
      const flat = ps.flatMap((p) => (p.t === "p" ? p.parts : [p]));
      const out = [];
      for (const p of flat) {
        const s = p.t === "c" && p.v == null ? null : text(p), last = out[out.length - 1];
        if (s !== null && last?.t === "c") out[out.length - 1] = C(last.v + s);
        else if (s === null || s !== "") out.push(s !== null ? C(s) : p.t === "c" ? D("value") : p);
      }
      if (out.length === 0) return C("");
      if (out.length === 1) return out[0];
      return { t: "p", parts: out };
    }));
  }
  // With no caller bound, a node's value is the same every time: kept, and one being worked out stands for itself.
  const kept = new Map();
  function ev(n, env, depth) {
    spend();
    if (!n || depth > DEPTH) return D("value");
    if (env !== null) return evaluate(n, env, depth);
    const had = kept.get(n);
    if (had) return had;
    kept.set(n, D("value"));
    const value = evaluate(n, env, depth);
    kept.set(n, value);
    return value;
  }
  function evaluate(n, env, depth) {
    switch (n.type) {
    case "Literal": return n.regex || typeof n.value === "bigint" ? D("value") : C(n.value);
    case "TemplateLiteral": return concat(n.quasis.flatMap((q, i) => [C(q.value.cooked ?? ""), ...(i < n.expressions.length ? [ev(n.expressions[i], env, depth + 1)] : [])]));
    case "Identifier": {
      if (n.name === "undefined") return C(undefined);
      const v = refs.get(n);
      if (v) return variable(v, env, depth + 1);
      return n.name === "fetch" ? { t: "api", name: "fetch" } : n.name === "process" ? { t: "o", map: new Map([["run", { t: "api", name: "exec" }]]) } : D(n.name);
    }
    case "ArrayExpression": return { t: "l", items: list(n.elements, env, depth) };
    case "ObjectExpression": {
      const map = new Map();
      for (const p of n.properties) {
        if (p.type === "SpreadElement") { const v = ev(p.argument, env, depth + 1); if (v.t === "o") for (const [k, x] of v.map) map.set(k, x); continue; }
        if (!p.computed) map.set(String(p.key.name ?? p.key.value), p.kind === "init" ? ev(p.value, env, depth + 1) : D("value"));
      }
      return { t: "o", map };
    }
    case "ConditionalExpression": {
      const test = ev(n.test, env, depth + 1);
      if (test.t === "c") return ev(test.v ? n.consequent : n.alternate, env, depth + 1);
      return union([ev(n.consequent, env, depth + 1), ev(n.alternate, env, depth + 1)]);
    }
    case "LogicalExpression": {
      const a = ev(n.left, env, depth + 1);
      if (a.t === "c") {
        const left = n.operator === "&&" ? !a.v : n.operator === "||" ? !!a.v : a.v != null;
        return left ? a : ev(n.right, env, depth + 1);
      }
      const b = ev(n.right, env, depth + 1);
      return n.operator === "&&" ? (b.t === "l" || b.t === "fn" || b.t === "api" ? b : union([C(false), b])) : union([a, b]);
    }
    case "BinaryExpression":
      if (n.operator === "+") return concat([ev(n.left, env, depth + 1), ev(n.right, env, depth + 1)]);
      if (["-", "*", "/", "%", "|", "&"].includes(n.operator)) return D("number", "int");
      return D("value");
    case "AwaitExpression": return ev(n.argument, env, depth + 1);
    case "ChainExpression": return ev(n.expression, env, depth + 1);
    case "ParenthesizedExpression": return ev(n.expression, env, depth + 1);
    case "AssignmentExpression": return n.operator === "=" ? ev(n.right, env, depth + 1) : D("value");
    case "SequenceExpression": return ev(n.expressions[n.expressions.length - 1], env, depth + 1);
    case "FunctionExpression": case "ArrowFunctionExpression": case "FunctionDeclaration": return { t: "fn", node: n };
    case "ClassExpression": case "ClassDeclaration": return { t: "class", node: n };
    case "MemberExpression": {
      if (n.object.type === "ThisExpression" && !n.computed) {
        const c = classOf(n), key = n.property.name;
        for (const x of c?.body.body ?? []) {
          if (x.computed || !x.key || (x.key.name ?? x.key.value) !== key) continue;
          if (x.type === "MethodDefinition" && x.kind === "method") return { t: "fn", node: x.value };
          if (x.type === "PropertyDefinition" && x.value && !written.get(c)?.has(key)) return ev(x.value, env, depth + 1);
        }
        return D(key);
      }
      const key = n.computed ? ev(n.property, env, depth + 1) : C(n.property.name);
      const object = ev(n.object, env, depth + 1);
      if (key.t === "c") return member(object, key.v, depth);
      // One of a fixed object's values.
      if (object.t === "o" && object.map.size && object.map.size <= MAX_ALTS) return union([...object.map.values()]);
      return D("value");
    }
    case "CallExpression": return result(n, env, depth);
    default: return D("value");
    }
  }
  // What a call gives back, where that can be told from the code.
  function result(n, env, depth) {
    const name = n.callee.type === "Identifier" ? n.callee.name : null;
    if (name === "String" && !refs.has(n.callee)) {
      const v = n.arguments[0] ? ev(n.arguments[0], env, depth + 1) : C("");
      return v.t === "c" ? C(String(v.v)) : v;
    }
    if ((name === "Number" || name === "parseInt") && !refs.has(n.callee)) return D(n.arguments[0]?.name ?? "number", "int");
    if (n.callee.type === "MemberExpression" && !n.callee.computed) {
      const key = n.callee.property.name;
      if (n.callee.object.type === "Identifier" && n.callee.object.name === "Math") return D("number", "int");
      if (["trim", "toString", "flat", "slice", "catch"].includes(key) && n.callee.object.type !== "ThisExpression") {
        const v = ev(n.callee.object, env, depth + 1);
        if (v.t !== "api" && v.t !== "fn" && !(key === "slice" && n.arguments.length)) return v;
      }
      if (key === "filter") { const v = ev(n.callee.object, env, depth + 1); if (v.t === "l" && n.arguments[0]?.name === "Boolean") return v; }
      if (key === "concat") {
        const v = ev(n.callee.object, env, depth + 1);
        if (v.t === "l") return { t: "l", items: [...v.items, ...n.arguments.flatMap((a) => { const x = ev(a, env, depth + 1); return x.t === "l" ? x.items : [x]; })] };
      }
      if (key === "join") {
        const v = ev(n.callee.object, env, depth + 1), by = n.arguments[0] ? ev(n.arguments[0], env, depth + 1) : C(",");
        if (v.t === "l" && by.t === "c" && v.items.every((x) => x.t === "c")) return C(v.items.map((x) => x.v).join(by.v));
      }
    }
    const f = ev(n.callee, env, depth + 1);
    if (f.t === "api") {
      if (f.name === "home" || f.name === "appHome") return { t: "p", parts: [{ t: "root", v: f.name }] };
      if (f.name === "path.join" || f.name === "path.resolve") {
        const items = list(n.arguments, env, depth);
        return concat(items.flatMap((x, i) => (i ? [C("/"), x] : [x])));
      }
      return D("value");
    }
    if (f.t === "fn") {
      const back = gives(f.node);
      if (back) return ev(back, bind(f.node, list(n.arguments, env, depth), env, depth), depth + 2);
    }
    return D(name ?? "value");
  }

  // ---- Who calls a function, and which timers reach it.
  const callers = new Map();
  for (const n of nodes) {
    if (n.type !== "CallExpression") continue;
    for (const f of alts(ev(n.callee, null, 0))) if (f.t === "fn") { if (!callers.has(f.node)) callers.set(f.node, []); callers.get(f.node).push(n); }
  }
  const timers = new Map();
  for (const n of nodes) {
    const c = n.callee;
    if (n.type !== "CallExpression" || c.type !== "MemberExpression" || c.property.name !== "every" || c.object.type !== "MemberExpression" || c.object.property.name !== "timer") continue;
    const ms = ev(n.arguments[0], null, 0), at = fnOf(n), f = n.arguments[1] ? ev(n.arguments[1], null, 0) : null;
    const every = ms.t === "c" && typeof ms.v === "number" ? ms.v : 0;
    if (f?.t === "fn") timers.set(f.node, every); else if (at) timers.set(at, every);
  }
  function everyOf(n) {
    const seen = new Set(); let edge = [n];
    for (let hop = 0; hop < 5; hop++) {
      const next = [];
      for (const x of edge) for (let f = fnOf(x); f; f = fnOf(f)) {
        if (seen.has(f)) continue;
        seen.add(f);
        if (timers.has(f)) return timers.get(f);
        next.push(...(callers.get(f) ?? []));
      }
      edge = next;
    }
    return null;
  }
  // The name of the function or method a call sits in.
  const near = (n) => {
    for (let p = parents.get(n); p; p = parents.get(p)) {
      if (p.type === "MethodDefinition" || p.type === "PropertyDefinition") return p.key.name ?? null;
      if (p.type === "FunctionDeclaration" && p.id) return p.id.name;
      if (p.type === "VariableDeclarator" && p.id.type === "Identifier" && p.init && isFn(p.init)) return p.id.name;
    }
    return null;
  };

  const starts = new Map();
  const lineOf = (n) => {
    const file = home.get(n).name;
    if (!starts.has(file)) { const at = [0], src = files[file]; for (let i = src.indexOf("\n"); i >= 0; i = src.indexOf("\n", i + 1)) at.push(i + 1); starts.set(file, at); }
    const at = starts.get(file);
    let low = 0, high = at.length;
    while (high - low > 1) { const mid = (low + high) >> 1; if (at[mid] <= n.start) low = mid; else high = mid; }
    return low + 1;
  };

  // ---- The calls themselves.
  const word = (v) => {
    switch (v.t) {
    case "c": return v.v === undefined || v.v === null || v.v === false ? { drop: true } : { c: String(v.v) };
    case "p": return { p: v.parts.map((p) => (p.t === "c" ? { c: p.v } : p.t === "root" ? { root: p.v } : { s: p.n ?? "value" })) };
    case "rest": return { rest: true };
    case "d": return { s: v.n, k: v.k };
    default: return { s: "value" };
    }
  };
  const hasParam = (v) => {
    if (!v) return false;
    if (v.t === "d") return !!v.param;
    if (v.t === "rest") return hasParam(v.of);
    if (v.t === "l") return v.items.some(hasParam);
    if (v.t === "u") return v.alts.some(hasParam);
    if (v.t === "p") return v.parts.some(hasParam);
    if (v.t === "o") return [...v.map.values()].some(hasParam);
    return false;
  };
  const owners = (v, out = new Set()) => {
    if (!v) return out;
    if (v.t === "d" && v.param) out.add(v.param.fn);
    else if (v.t === "rest") owners(v.of, out);
    else for (const x of v.t === "l" ? v.items : v.t === "u" ? v.alts : v.t === "p" ? v.parts : v.t === "o" ? v.map.values() : []) owners(x, out);
    return out;
  };
  const found = new Map();
  let cut = false;
  const record = (call) => {
    const key = JSON.stringify([call.api, call.words, call.on, call.why, call.given, call.timeout, call.method]);
    const had = found.get(key);
    if (had) { if (call.every != null && (had.every == null || call.every < had.every)) had.every = call.every; return; }
    if (found.size >= MAX_CALLS) { cut = true; return; }
    found.set(key, call);
  };
  const opt = (o, key) => { const v = o?.t === "o" ? o.map.get(key) : null; return v ?? null; };
  function emit(api, n, args, env, hops, at) {
    const base = () => ({ api, file: home.get(n).name, line: lineOf(n), near: near(at ?? n), every: everyOf(at ?? n) });
    // A wrapper: what it hands on is what its callers gave it.
    if (hops < HOPS && args.slice(0, 2).some(hasParam)) {
      const fns = new Set(args.slice(0, 2).flatMap((a) => [...owners(a)]));
      for (const fn of fns) {
        const sites = callers.get(fn) ?? [];
        if (!sites.length) continue;
        for (const site of sites.slice(0, 64)) {
          const bound = bind(fn, list(site.arguments, null, 0), env, 0);
          emit(api, n, list(n.arguments, bound, 0), bound, hops + 1, site);
        }
        return;
      }
    }
    if (api === "exec") {
      const heads = alts(args[0] ?? D("value"));
      for (const head of heads) for (const tail of alts(args[1] ?? { t: "l", items: [] })) {
        const on = opt(args[2], "on"), call = base();
        // Only one named in the code: a value is this Mac or not when the mod asks, and the broker looks then.
        if (["env", "input", "stdin", "shell", "uid"].some((k) => opt(args[2], k) !== null)) call.given = true;
        if (on?.t === "c" && on.v != null) call.on = true;
        const timeout = opt(args[2], "timeout");
        if (timeout?.t === "c" && typeof timeout.v === "number") call.timeout = timeout.v;
        if (tail.t !== "l") { record({ ...call, words: [word(head)], why: "list" }); continue; }
        const picks = product([head, ...tail.items].map(alts));
        if (!picks) { record({ ...call, words: [word(head)], why: "many" }); continue; }
        for (const p of picks) record({ ...call, words: p.map(word).filter((w) => !w.drop) });
      }
      return;
    }
    if (api === "hc") {
      for (const tail of alts(args[0] ?? D("value"))) {
        if (tail.t !== "l") { record({ ...base(), words: [], why: "list" }); continue; }
        const picks = product(tail.items.map(alts));
        if (!picks) { record({ ...base(), words: [], why: "many" }); continue; }
        for (const p of picks) record({ ...base(), words: p.map(word).filter((w) => !w.drop) });
      }
      return;
    }
    for (const first of alts(args[0] ?? D("value"))) {
      const call = { ...base(), words: [word(first)] };
      if (api === "fetch") {
        const m = opt(args[1], "method");
        call.method = m === null ? "GET" : m.t === "c" ? String(m.v).toUpperCase() : "?";
      }
      record(call);
    }
  }
  for (const n of nodes) {
    const callee = n.callee;
    if (n.type === "NewExpression") {
      const v = ev(callee, null, 0);
      if (v.t === "api" && v.name === "socket") record({ api: "socket", file: home.get(n).name, line: lineOf(n), near: near(n), every: null, words: [] });
      continue;
    }
    for (const f of alts(ev(callee, null, 0))) {
      let api = f.t === "api" ? f.name : null;
      // A parameter that is exec by default (`run = exec`).
      if (!api && f.t === "d" && f.param?.fallback) { const d = ev(f.param.fallback, null, 0); if (d.t === "api") api = d.name; }
      if (api === null) {
        if (callee.type === "MemberExpression" && ["read_from_clipboard", "bind_keys"].includes(callee.property.name)) api = callee.property.name;
        else continue;
      }
      if (WORKSPACE.has(api)) record({ api: "workspace", file: home.get(n).name, line: lineOf(n), near: null, every: null, words: [] });
      else if (APIS.has(api)) emit(api, n, list(n.arguments, null, 0), null, 0, null);
      else if (api.startsWith("fs.") && FS.has(api.slice(3))) emit(api, n, list(n.arguments, null, 0), null, 0, null);
      else if (["socket", "child_process", "read_from_clipboard", "bind_keys"].includes(api)) record({ api, file: home.get(n).name, line: lineOf(n), near: near(n), every: null, words: [] });
    }
  }
  return { calls: [...found.values()], unread, cut, files: [...modules.keys()], steps };
}
