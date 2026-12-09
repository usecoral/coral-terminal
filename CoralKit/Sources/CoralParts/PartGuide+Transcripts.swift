import Foundation

extension PartGuide {
    /// K8 · agents' conversations and usage (docs/39 section 14): `reads: ["transcripts"]` and `["usage"]`, the
    /// `transcript` and `usage` entries, and `listSessions`, `readSession`, `searchSessions` from `coral/host`.
    static var transcriptsSection: Section {
        Section(markdown: { _ in transcriptsMarkdown }, types: transcriptsTypes)
    }

    static let transcriptsMarkdown = """
    ## Agents' conversations and usage

    `"reads": ["transcripts"]` puts "Read this project's agents' conversations" on the card (amber when the mod has a way out). `"reads": ["usage"]` alone is a quiet "See this project's agents' token use". Only this project's agents and sessions, text only: prompts, replies, each tool step's one line (never its output), turn ends. Every read is in the power log.
    - Data: `t: { transcript: "agents", entries: 20, every: "5s" }` gives `t[tabId]` = `{ agent, session, entries, hasOlder, now, at }` or `{ error }`; `u: { usage: "agents", every: "30s" }` gives `u[tabId]` = `{ agent, session, model, input, output, cacheRead, cacheWrite, total, costUSD, turns, context, cut, at }`. `"agents"`, `"open"` or a tab's id; `{}` until the first read. `every` 5 s at least (usage 10 s); `entries` 1 to 100.
    - `import { listSessions, readSession, searchSessions } from "coral/host"`, in `onEvent` (any event), each answered as `onEvent(onResult, { ok, … } | { ok: false, error })`: `listSessions({ limit, onResult })` gives `sessions` (live tabs' and past ones, newest first); `readSession(id, { before, limit, onResult })` gives `entries` and `hasOlder` (`before` is an entry's id, for older ones); `searchSessions("words", { limit, onResult })` gives `hits` (`session`, `entry`, `kind`, `at`, `text` around the words).
    - An entry is `{ id, kind: "prompt" | "reply" | "steps" | "turnEnd" | "failure", at, text, steps?, duration?, filesChanged?, costUSD? }`; text is cut at 4,000 characters (`cut`). Usage comes from the agents' own files, never their logins; Claude Code's `costUSD` is at API prices; `context` is 0 to 1 or null.
    - 2 at once and 30 a minute per mod, 6 searches; a search looks in the 50 newest sessions.
    """

    static let transcriptsTypes = """
    declare module "coral/host" {
      /** This project's agents' sessions, newest first; needs "transcripts" under powers.reads. */
      export function listSessions(options: { limit?: number; onResult: string }): void;
      /** One session's entries, the newest `limit` before `before`. */
      export function readSession(id: string, options: { before?: string; limit?: number; onResult: string }): void;
      /** The words in this project's sessions' prompts, replies and steps, ignoring case. */
      export function searchSessions(text: string, options: { limit?: number; onResult: string }): void;
    }
    declare namespace Coral {
      type SessionEntry = { id: string; kind: "prompt" | "reply" | "steps" | "turnEnd" | "failure"; at: string | null; text: string; cut?: boolean;
        steps?: { kind: "read" | "edit" | "command" | "search" | "web" | "agent" | "other"; text: string; added?: number; removed?: number }[];
        duration?: number; filesChanged?: number; costUSD?: number };
      type Session = { id: string; agent: string; tab: string | null; title: string | null; startedAt: string | null; updatedAt: string | null;
        size: number; working: boolean };
      /** A { transcript } data entry's value, by tab id. */
      type Transcripts = Record<string, { agent: string; session: string; entries: SessionEntry[]; hasOlder: boolean; now: string | null; at: string }
        | { error: string }>;
      /** A { usage } data entry's value, by tab id. */
      type Usage = Record<string, { agent: string; session: string; model: string | null; input: number; output: number; cacheRead: number;
        cacheWrite: number; total: number; costUSD: number | null; turns: number; context: number | null; cut: boolean; at: string } | { error: string }>;
      type Sessions = { ok: true; sessions: Session[] } | { ok: false; error: string };
      type SessionPage = { ok: true; session: string; agent: string; entries: SessionEntry[]; hasOlder: boolean } | { ok: false; error: string };
      type SessionHits = { ok: true; hits: { session: string; agent: string; entry: string; kind: string; at: string | null; text: string }[];
        searched: number; cut: boolean } | { ok: false; error: string };
    }
    """
}
