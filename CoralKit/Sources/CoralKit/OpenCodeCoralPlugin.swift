import Foundation

/// Coral's plugin for OpenCode, shared by Coral Island (written to `~/.config/opencode/plugins/coral.js`,
/// `OpenCodePluginInstaller`) and Coral Terminal (passed to the OpenCode it starts, T3.5). OpenCode has no hooks, only
/// JS plugins that run inside its process: the plugin runs `coral-hook --agent openCode` for each event, already in
/// the Claude Code hook shape, and carries the replies back.
public enum OpenCodeCoralPlugin {
    /// Stands for the hook binary's path in `template`: `source` puts it in as a JSON string literal.
    public static let hookPlaceholder = "\"__CORAL_HOOK__\""

    /// The line that picks the folder the plugin keeps its transcripts and prompt socket in (Coral Island's).
    public static let supportLine = #"const SUPPORT = process.platform === "darwin" ? join(homedir(), "Library", "Application Support", "Coral") : join(homedir(), ".coral")"#

    /// The whole file: `template` with the hook binary's path in place, as a JSON string literal (valid JS) so spaces,
    /// quotes and backslashes in the path stay one string. `support`: another folder for the plugin's own files in
    /// place of Coral Island's, the same way.
    public static func source(hookBinary: String, support: String? = nil) -> String {
        var text = template.replacingOccurrences(of: hookPlaceholder, with: jsString(hookBinary))
        if let support {
            text = text.replacingOccurrences(of: supportLine, with: "const SUPPORT = " + jsString(support))
        }
        return text
    }

    /// `text` as a JSON string literal, quotes included.
    static func jsString(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes]))
            ?? Data("[\"\"]".utf8)
        // `["…"]`: the array's one element, quotes included.
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    /// The plugin's source, verified live on OpenCode 1.19.0. `source` fills in `hookPlaceholder`. Ends with a
    /// newline, like the file. Coral Island keeps a hash of each version it shipped
    /// (`OpenCodePluginInstaller.shippedTemplateHashes`): change it there too.
    public static let template = #"""
// Coral for OpenCode. Written by Coral.app; remove it from Coral's menu (Hooks) or delete this file.
// It tells Coral when each session is working, needs you or is done, and carries Coral's answers back.
// Every event goes to Coral through coral-hook in the Claude Code hook shape. Nothing here may break
// OpenCode: every failure is swallowed, and only a prompt waits on Coral (3 s at most).
// OpenCode 2 loads the default export's `setup`; OpenCode 1 loads its `server`.
import { spawn } from "node:child_process"
import { appendFile, chmod, mkdir, rm } from "node:fs/promises"
import { createServer } from "node:net"
import { homedir } from "node:os"
import { isAbsolute, join } from "node:path"

const HOOK = "__CORAL_HOOK__"
const SUPPORT = process.platform === "darwin" ? join(homedir(), "Library", "Application Support", "Coral") : join(homedir(), ".coral")
const TRANSCRIPTS = join(SUPPORT, "opencode")

// MARK: Shared by both versions

const transcript = (sid) => join(TRANSCRIPTS, sid + ".jsonl")

/** Session → how a prompt from Coral reaches it, and how to stop its turn, for the plugin's socket. */
const routes = new Map()
const stops = new Map()
/** For a session this process hasn't seen start (the plugin loaded after it): the last version's way in. */
let anyRoute = null
let anyStop = null
let sock = ""
let listening = null

/** Coral sends prompts here (from the phone or Peek), one JSON line each: {"session_id","text"}, or
 * {"session_id","abort":true} to stop the session's turn (Esc in the TUI: the session stays). One per process. */
const listen = () =>
  (listening ??= (async () => {
    try {
      await mkdir(TRANSCRIPTS, { recursive: true, mode: 0o700 })
      const path = join(TRANSCRIPTS, `oc-${process.pid}.sock`)
      await rm(path, { force: true })
      const server = createServer((conn) => {
        let buf = ""
        let handled = false
        conn.on("error", () => {})
        conn.on("data", async (d) => {
          if (handled) return
          buf += d
          const nl = buf.indexOf("\n")
          if (nl < 0) return
          handled = true
          let ok = false
          try {
            const msg = JSON.parse(buf.slice(0, nl))
            if (msg.session_id && msg.abort) {
              const stop = stops.get(msg.session_id) ?? (anyStop && (() => anyStop(msg.session_id)))
              ok = stop ? (await stop()) === true : false
            } else if (msg.session_id && msg.text) {
              const route = routes.get(msg.session_id) ?? (anyRoute && ((text) => anyRoute(msg.session_id, text)))
              if (route) {
                route(msg.text)
                ok = true
              }
            }
          } catch {}
          conn.end(ok ? "ok\n" : "error\n")
        })
      })
      server.on("error", () => {})
      server.unref?.()
      await new Promise((resolve) => server.listen(path, resolve))
      await chmod(path, 0o600)
      sock = path
    } catch {}
  })())

/** Runs coral-hook with one event; resolves with Coral's reply (parsed JSON) or null. `waitMs` 0 waits for as long
 * as Coral holds it (a card). */
const send = (payload, waitMs, cwd) =>
  new Promise((resolve) => {
    let out = ""
    let done = false
    const finish = (value) => {
      if (done) return
      done = true
      clearTimeout(timer)
      resolve(value)
    }
    let child
    try {
      child = spawn(HOOK, ["--agent", "openCode"], { stdio: ["pipe", "pipe", "ignore"] })
    } catch {
      return resolve(null)
    }
    const timer = waitMs
      ? setTimeout(() => {
          try { child.kill() } catch {}
          finish(null)
        }, waitMs)
      : null
    child.on("error", () => finish(null))
    child.stdout.on("data", (d) => (out += d))
    child.on("close", () => {
      try { finish(out.trim() ? JSON.parse(out) : null) } catch { finish(null) }
    })
    const full = { ...payload, cwd, coral_sock: sock }
    if (full.session_id) full.transcript_path = transcript(full.session_id)
    child.stdin.on("error", () => {})
    child.stdin.end(JSON.stringify(full))
  })

/** One line of the session's Coral transcript (Peek, done cards, briefs). */
const record = (sid, line, cwd) =>
  mkdir(TRANSCRIPTS, { recursive: true, mode: 0o700 })
    .then(() =>
      appendFile(
        transcript(sid),
        JSON.stringify({ oc: 1, ts: Date.now(), ...(typeof cwd === "string" && cwd ? { cwd } : {}), ...line }) + "\n",
        { mode: 0o600 },
      ),
    )
    .catch(() => {})

const context = (reply) => reply?.hookSpecificOutput?.additionalContext

/** OpenCode's questions in the shape of Claude Code's AskUserQuestion, which Coral shows as a card. */
const askUserQuestion = (questions) => ({
  questions: (questions ?? []).map((q) => ({
    question: q.question,
    header: q.header,
    options: q.options ?? [],
    multiSelect: !!q.multiple,
  })),
})

/** Coral's answers ({question: "label" or "a, b"}) as OpenCode's: one array of labels per question. */
const answerLabels = (questions, given) =>
  questions.map((q) => {
    const text = given?.[q.question]
    if (typeof text !== "string" || !text) return []
    const labels = (q.options ?? []).map((o) => o.label)
    if (labels.includes(text)) return [text]
    if (q.multiple) {
      const parts = text.split(", ")
      if (parts.every((p) => labels.includes(p))) return parts
    }
    return [text]
  })

// MARK: OpenCode 1

export const CoralPlugin = async ({ client, directory }) => {
  const parentOf = new Map() // child session → parent (subagents run in child sessions)
  const started = new Map() // root session → its SessionStart (in flight or done), so nothing overtakes it
  const memory = new Map() // session → what Coral gave at its start, added to every system prompt
  const injected = new Set() // "session\u0000text" of prompts Coral sent itself: not the user's
  const calls = new Map() // callID → { tool, args }, from tool.execute.before
  const aborted = new Set() // sessions whose turn ended with Esc: no Stop
  const held = new Map() // request id → payload Coral holds a card for
  await listen()

  const root = (sid) => {
    let id = sid
    for (let i = 0; i < 16 && parentOf.has(id); i++) id = parentOf.get(id)
    return id
  }
  const hook = (payload, waitMs) => send(payload, waitMs, directory)

  /** Sends `text` as a user message: starts a turn on an idle session, or queues it to the next step. */
  const prompt = async (sid, text, fromCoral) => {
    if (fromCoral) injected.add(sid + "\u0000" + text)
    try {
      await client.session.promptAsync({ path: { id: sid }, body: { parts: [{ type: "text", text }] } })
    } catch {}
  }

  /** Stops the session's turn, as Esc does in the TUI. True when OpenCode says it did. */
  const abort = async (sid) => {
    try {
      const res = await client.session.abort({ path: { id: sid } })
      return !res?.error && res?.data !== false
    } catch {
      return false
    }
  }
  anyRoute = (sid, text) => prompt(sid, text, false)
  anyStop = abort

  const sessionStart = (sid, source) => {
    if (!started.has(sid)) {
      routes.set(sid, (text) => prompt(sid, text, false))
      stops.set(sid, () => abort(sid))
      started.set(sid, hook({ hook_event_name: "SessionStart", session_id: sid, source }, 3000).then((reply) => {
        const text = context(reply)
        if (text) memory.set(sid, text)
      }))
    }
    return started.get(sid)
  }

  /** Answers a held permission or question with Coral's reply. */
  const answer = async (request, reply) => {
    const decision = reply?.hookSpecificOutput?.decision
    if (!decision) return
    const post = (url, body) =>
      client._client.post({ url, path: { requestID: request.id }, body, headers: { "Content-Type": "application/json" } })
    try {
      if (request.questions) {
        if (decision.behavior !== "allow") {
          await post("/question/{requestID}/reject", {})
          if (decision.message) await prompt(request.sessionID, decision.message, true)
          return
        }
        await post("/question/{requestID}/reply", { answers: answerLabels(request.questions, decision.updatedInput?.answers) })
      } else if (decision.behavior === "allow") {
        await post("/permission/{requestID}/reply", { reply: decision.updatedPermissions?.length ? "always" : "once" })
      } else {
        await post("/permission/{requestID}/reply", { reply: "reject", message: decision.message })
      }
    } catch {}
  }

  /** Holds a card in Coral until it's answered there (the reply) or here (`*.replied` ends it). */
  const ask = async (request, payload) => {
    held.set(request.id, payload)
    const reply = await hook(payload, 0)
    if (held.delete(request.id)) await answer(request, reply)
  }

  /** The user answered in the TUI first: the card goes, as a finished tool. */
  const answeredHere = (requestID) => {
    const payload = held.get(requestID)
    if (!payload) return
    held.delete(requestID)
    hook({ ...payload, hook_event_name: "PostToolUseFailure", error: "Answered in OpenCode." }, 3000)
  }

  return {
    event: async ({ event }) => {
      try {
        const p = event.properties ?? {}
        switch (event.type) {
          case "session.created": {
            const info = p.info ?? {}
            if (info.parentID) parentOf.set(info.id, info.parentID)
            else if (info.id) await sessionStart(info.id, "startup")
            break
          }
          case "permission.asked": {
            const sid = root(p.sessionID)
            const call = calls.get(p.tool?.callID)
            const outside = p.permission === "external_directory"
            ask(p, {
              hook_event_name: "PermissionRequest",
              session_id: sid,
              tool_name: outside ? "external_directory" : call?.tool ?? p.permission,
              tool_input: outside ? { path: p.patterns?.[0] ?? "" } : call?.args ?? { ...p.metadata, patterns: p.patterns },
              tool_use_id: p.tool?.callID ?? p.id,
            })
            break
          }
          case "question.asked": {
            ask(p, {
              hook_event_name: "PermissionRequest",
              session_id: root(p.sessionID),
              tool_name: "AskUserQuestion",
              tool_input: askUserQuestion(p.questions),
              tool_use_id: p.tool?.callID ?? p.id,
            })
            break
          }
          case "permission.replied":
          case "question.replied":
          case "question.rejected":
            answeredHere(p.requestID)
            break
          case "session.error": {
            if (!p.sessionID || parentOf.has(p.sessionID)) break
            aborted.add(p.sessionID)
            if (p.error?.name === "MessageAbortedError") {
              hook({ hook_event_name: "Interrupt", session_id: p.sessionID }, 3000)
            } else {
              hook({
                hook_event_name: "StopFailure",
                session_id: p.sessionID,
                error: p.error?.name ?? "unknown",
                error_details: p.error?.data?.message ?? "",
              }, 3000)
            }
            break
          }
          case "session.idle": {
            const sid = p.sessionID
            if (!sid || parentOf.has(sid)) break
            if (aborted.delete(sid)) break
            let last = ""
            try {
              const res = await client.session.messages({ path: { id: sid } })
              const msg = (res.data ?? []).filter((m) => m.info?.role === "assistant").pop()
              last = (msg?.parts ?? []).filter((x) => x.type === "text" && !x.synthetic).map((x) => x.text).join("\n").trim()
              if (last) await record(sid, { type: "assistant", text: last.slice(0, 20000), cost: msg.info?.cost }, directory)
            } catch {}
            await record(sid, { type: "stop" }, directory)
            const reply = await hook({ hook_event_name: "Stop", session_id: sid, last_assistant_message: last }, 3000)
            if (reply?.decision === "block" && reply.reason) await prompt(sid, reply.reason, true)
            break
          }
        }
      } catch {}
    },

    "chat.message": async (input, output) => {
      try {
        const sid = input.sessionID
        if (!sid || parentOf.has(sid)) return
        await sessionStart(sid, "resume")
        const text = (output.parts ?? []).filter((x) => x.type === "text" && !x.synthetic).map((x) => x.text).join("\n")
        if (injected.delete(sid + "\u0000" + text)) return
        await record(sid, { type: "user", text: text.slice(0, 20000) }, directory)
        const extra = context(await hook({ hook_event_name: "UserPromptSubmit", session_id: sid, prompt: text }, 3000))
        const first = output.parts?.find((x) => x.type === "text")
        if (extra && first) {
          // Part ids sort by time; this one sorts right after the user's last part.
          const last = output.parts[output.parts.length - 1]
          output.parts.push({ ...first, id: last.id + "0", text: extra, synthetic: true })
        }
      } catch {}
    },

    "tool.execute.before": async (input, output) => {
      try {
        calls.set(input.callID, { tool: input.tool, args: output.args })
        if (calls.size > 200) calls.delete(calls.keys().next().value)
        if (input.tool === "question") return
        hook({
          hook_event_name: "PreToolUse",
          session_id: root(input.sessionID),
          tool_name: input.tool,
          tool_input: output.args,
          tool_use_id: input.callID,
        }, 3000)
      } catch {}
    },

    "tool.execute.after": async (input, output) => {
      try {
        const sid = root(input.sessionID)
        const args = input.args ?? calls.get(input.callID)?.args ?? {}
        calls.delete(input.callID)
        const files = output?.metadata?.files?.map?.((f) => f.filePath ?? f.file ?? f).filter((f) => typeof f === "string")
          ?? (["edit", "write"].includes(input.tool) && args.filePath ? [args.filePath] : [])
        await record(sid, { type: "tool", tool: input.tool, title: output?.title ?? "", files }, directory)
        if (input.tool === "question") return
        const reply = await hook({
          hook_event_name: "PostToolUse",
          session_id: sid,
          tool_name: input.tool,
          tool_input: args,
          tool_use_id: input.callID,
        }, 3000)
        const note = context(reply)
        if (note) prompt(sid, note, true)
      } catch {}
    },

    "experimental.chat.system.transform": async (input, output) => {
      try {
        const text = input.sessionID && memory.get(root(input.sessionID))
        if (text) output.system.push(text)
      } catch {}
    },

    "experimental.session.compacting": async (input) => {
      try {
        if (!parentOf.has(input.sessionID)) hook({ hook_event_name: "PreCompact", session_id: input.sessionID }, 3000)
      } catch {}
    },

    dispose: async () => {
      try {
        await Promise.all([...started.keys()].map((sid) => hook({ hook_event_name: "SessionEnd", session_id: sid }, 2000)))
        if (sock) await rm(sock, { force: true })
      } catch {}
    },
  }
}

// MARK: OpenCode 2
// Runs once per project folder, in OpenCode's background service (shared by every terminal) or in the server a
// standalone terminal starts. The event stream covers every folder, so each copy reports only its own sessions.

/** OpenCode 2's tool names and inputs as Coral knows them from OpenCode 1: `shell` is `bash`, `path` is `filePath`. */
const coralTool = (tool, input) => ({
  name: tool === "shell" ? "bash" : tool,
  input: input && typeof input === "object" && input.path && !input.filePath ? { ...input, filePath: input.path } : input ?? {},
})

async function setup(ctx) {
  const here = ctx.location?.directory ?? process.cwd()
  const parentOf = new Map() // child session → parent
  const mine = new Set() // root sessions in this folder
  const started = new Map()
  const memory = new Map()
  const hidden = new Map() // user message id → Coral's context for it, added on every request
  const injected = new Set()
  const calls = new Map() // call id → { tool, input }, from execute.before
  const held = new Map() // permission id → payload Coral holds a card for
  await listen()
  const hook = (payload, waitMs) => send(payload, waitMs, here)
  const abs = (p) => (typeof p === "string" && p ? (isAbsolute(p) ? p : join(here, p)) : null)

  /** The session's root, asking OpenCode about sessions this copy hasn't seen start. */
  const rootOf = async (sid) => {
    if (!parentOf.has(sid) && !mine.has(sid)) {
      try {
        const s = await ctx.session.get({ sessionID: sid })
        if (s?.parentID) parentOf.set(sid, s.parentID)
      } catch {}
    }
    let id = sid
    for (let i = 0; i < 16 && parentOf.has(id); i++) id = parentOf.get(id)
    return id
  }

  const prompt = async (sid, text, fromCoral) => {
    if (fromCoral) injected.add(sid + "\u0000" + text)
    try {
      await ctx.session.prompt({ sessionID: sid, text })
    } catch {}
  }

  /** Stops the session's turn, as Esc does in the terminal. */
  const interrupt = async (sid) => {
    try {
      await ctx.session.interrupt({ sessionID: sid })
      return true
    } catch {
      return false
    }
  }
  anyRoute = (sid, text) => prompt(sid, text, false)
  anyStop = interrupt

  const sessionStart = (sid, source) => {
    mine.add(sid)
    if (!started.has(sid)) {
      routes.set(sid, (text) => prompt(sid, text, false))
      stops.set(sid, () => interrupt(sid))
      started.set(sid, hook({ hook_event_name: "SessionStart", session_id: sid, source }, 3000).then((reply) => {
        const text = context(reply)
        if (text) memory.set(sid, text)
      }))
    }
    return started.get(sid)
  }

  await ctx.session.hook("prompt", async (e) => {
    try {
      const sid = e.sessionID
      if ((await rootOf(sid)) !== sid) return
      await sessionStart(sid, "resume")
      const text = e.prompt?.text ?? ""
      if (injected.delete(sid + "\u0000" + text)) return
      await record(sid, { type: "user", text: text.slice(0, 20000) }, here)
      const extra = context(await hook({ hook_event_name: "UserPromptSubmit", session_id: sid, prompt: text }, 3000))
      if (extra) hidden.set(e.messageID, `<system-reminder>\n${extra}\n</system-reminder>`)
    } catch {}
  })

  await ctx.session.hook("context", (e) => {
    try {
      const text = memory.get(e.sessionID)
      if (text) e.system.push({ type: "text", text })
      for (const m of e.messages ?? []) {
        const extra = m.role === "user" && hidden.get(m.id)
        if (extra) m.content.push({ type: "text", text: extra })
      }
    } catch {}
  })

  await ctx.tool.hook("execute.before", async (e) => {
    try {
      calls.set(e.id, { tool: e.tool, input: e.input })
      if (calls.size > 200) calls.delete(calls.keys().next().value)
      if (e.tool === "question") return
      const t = coralTool(e.tool, e.input)
      hook({ hook_event_name: "PreToolUse", session_id: await rootOf(e.sessionID), tool_name: t.name, tool_input: t.input,
             tool_use_id: e.id }, 3000)
    } catch {}
  })

  await ctx.tool.hook("execute.after", async (e) => {
    try {
      const sid = await rootOf(e.sessionID)
      const input = e.input ?? calls.get(e.id)?.input ?? {}
      calls.delete(e.id)
      const done = e.status === "completed"
      const files = done
        ? [...(e.result?.metadata?.files ?? []).map((f) => abs(f?.file ?? f)), abs(e.result?.output?.target)].filter(Boolean)
        : []
      const title = input.command ?? input.path ?? input.pattern ?? input.url ?? input.description ?? ""
      await record(sid, { type: "tool", tool: e.tool, title: String(title).slice(0, 300), files: [...new Set(files)] }, here)
      if (e.tool === "question") return
      const t = coralTool(e.tool, input)
      const reply = await hook({
        hook_event_name: done ? "PostToolUse" : "PostToolUseFailure",
        session_id: sid, tool_name: t.name, tool_input: t.input, tool_use_id: e.id,
        ...(done ? {} : { error: e.error?.message ?? "" }),
      }, 3000)
      const note = context(reply)
      if (note) prompt(sid, note, true)
    } catch {}
  })

  // Questions have no reply API in OpenCode 2, so the question tool asks Coral and the terminal at once; the
  // first answer wins, and Coral's cancels the terminal's form.
  try {
    await ctx.tool.transform((editor) =>
      editor.update("question", (tool) => {
        const original = tool.execute
        tool.execute = async (input, context) => {
          const inner = new AbortController()
          const stop = () => inner.abort()
          context?.signal?.addEventListener?.("abort", stop, { once: true })
          const asked = original(input, { ...context, signal: inner.signal }).then((result) => ({ result }))
          const payload = {
            hook_event_name: "PermissionRequest",
            session_id: await rootOf(context?.sessionID),
            tool_name: "AskUserQuestion",
            tool_input: askUserQuestion(input?.questions),
            tool_use_id: context?.id,
          }
          let settled = false
          const coral = hook(payload, 0).then((reply) => {
            const decision = reply?.hookSpecificOutput?.decision
            // No decision: dropped in Coral, so only the terminal can answer.
            if (settled || !decision) return new Promise(() => {})
            return { decision }
          })
          const won = await Promise.race([asked, coral])
          settled = true
          context?.signal?.removeEventListener?.("abort", stop)
          if (won.result) {
            // Answered in the terminal: the card goes.
            hook({ ...payload, hook_event_name: "PostToolUseFailure", error: "Answered in OpenCode." }, 3000)
            return won.result
          }
          inner.abort()
          asked.catch(() => {})
          const { decision } = won
          if (decision.behavior !== "allow") {
            const said = decision.message ? ` They said: ${decision.message}` : ""
            return { output: { answers: [] }, metadata: { answers: [] },
                     content: `The user chose not to answer this question in Coral.${said}` }
          }
          const answers = answerLabels(input.questions ?? [], decision.updatedInput?.answers)
          const said = (input.questions ?? []).map((q, i) => `"${q.question}"="${answers[i].join(", ")}"`).join(", ")
          return { output: { answers }, metadata: { answers },
                   content: `User has answered your questions: ${said}. You can now continue with the user's answers in mind.` }
        }
      }),
    )
  } catch {}

  const answerPermission = async (request, reply) => {
    const decision = reply?.hookSpecificOutput?.decision
    if (!decision) return
    try {
      await ctx.permission.reply(decision.behavior === "allow"
        ? { sessionID: request.sessionID, requestID: request.id, decision: decision.updatedPermissions?.length ? "always" : "once" }
        : { sessionID: request.sessionID, requestID: request.id, decision: "reject", message: decision.message })
    } catch {}
  }

  const turnEnded = async (sid) => {
    let last = ""
    try {
      const messages = await ctx.session.context({ sessionID: sid })
      const msg = [...(messages ?? [])].reverse().find((m) => m.type === "assistant")
      last = (msg?.content ?? []).filter((p) => p.type === "text").map((p) => p.text).join("\n").trim()
      if (last) await record(sid, { type: "assistant", text: last.slice(0, 20000), cost: msg.cost }, here)
    } catch {}
    await record(sid, { type: "stop" }, here)
    const reply = await hook({ hook_event_name: "Stop", session_id: sid, last_assistant_message: last }, 3000)
    if (reply?.decision === "block" && reply.reason) await prompt(sid, reply.reason, true)
  }

  const events = new AbortController()
  ;(async () => {
    for await (const ev of ctx.event.subscribe({ signal: events.signal })) {
      const d = ev.data ?? {}
      const sid = d.sessionID
      try {
        switch (ev.type) {
          case "session.created":
            if (d.location?.directory !== here) break
            if (d.parentID) parentOf.set(sid, d.parentID)
            else sessionStart(sid, "startup")
            break
          case "permission.asked": {
            const rid = await rootOf(sid)
            if (!mine.has(rid)) break
            const call = calls.get(d.source?.id)
            const outside = d.action === "external_directory"
            const t = call ? coralTool(call.tool, call.input)
              : coralTool(d.action, d.action === "shell" ? { command: (d.resources ?? []).join(" ") } : { path: d.resources?.[0] })
            const payload = {
              hook_event_name: "PermissionRequest",
              session_id: rid,
              tool_name: outside ? "external_directory" : t.name,
              tool_input: outside ? { path: d.resources?.[0] ?? "" } : t.input,
              tool_use_id: d.source?.id ?? d.id,
            }
            held.set(d.id, payload)
            hook(payload, 0).then((reply) => {
              if (held.delete(d.id)) answerPermission(d, reply)
            })
            break
          }
          case "permission.replied": {
            // Answered in the terminal first: the card goes.
            const payload = held.get(d.requestID)
            if (!payload) break
            held.delete(d.requestID)
            hook({ ...payload, hook_event_name: "PostToolUseFailure", error: "Answered in OpenCode." }, 3000)
            break
          }
          case "session.execution.succeeded":
            if (mine.has(sid) && !parentOf.has(sid)) turnEnded(sid)
            break
          case "session.execution.failed":
            if (!mine.has(sid) || parentOf.has(sid)) break
            await record(sid, { type: "stop" }, here)
            hook({ hook_event_name: "StopFailure", session_id: sid, error: d.error?.type ?? "unknown",
                   error_details: d.error?.message ?? "" }, 3000)
            break
          case "session.execution.interrupted":
            if (mine.has(sid) && !parentOf.has(sid) && d.reason === "user") {
              hook({ hook_event_name: "Interrupt", session_id: sid }, 3000)
            }
            break
          case "session.compaction.started":
          case "session.compact":
            if (mine.has(sid) && !parentOf.has(sid)) {
              hook({ hook_event_name: "PreCompact", session_id: sid }, 3000)
            }
            break
          case "session.compaction.ended":
            if (mine.has(sid) && !parentOf.has(sid)) {
              hook({ hook_event_name: "SessionStart", session_id: sid, source: "compact" }, 3000).then((reply) => {
                const text = context(reply)
                if (text) memory.set(sid, text)
              })
            }
            break
        }
      } catch {}
    }
  })().catch(() => {})

  return async () => {
    events.abort()
    try {
      await Promise.all([...started.keys()].map((sid) => hook({ hook_event_name: "SessionEnd", session_id: sid }, 2000)))
    } catch {}
  }
}

export default { id: "coral", setup, server: CoralPlugin }

"""#
}
