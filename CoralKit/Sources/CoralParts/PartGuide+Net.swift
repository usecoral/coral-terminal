import Foundation

extension PartGuide {
    /// K11 · the network by domain (docs/39 section 13): `powers.net`, `fetch` from `coral/host`, the `fetch` entry and
    /// pictures from a declared domain.
    static var netSection: Section {
        Section(markdown: { _ in netMarkdown }, types: netTypes)
    }

    static let netMarkdown = """
    ## The network

    `"net": ["api.github.com", "*.githubusercontent.com"]` under powers puts "Reach api.github.com" on the card, one row a domain (amber when the mod also reads files, terminals, conversations, git or servers). A name is exactly that host; `*.` covers every host under it, not the bare one. Never an address, a port, `localhost` or a local name.
    - `import { fetch } from "coral/host"`, inside `onEvent` (any event): `fetch("https://api.github.com/…", { method: "GET" | "POST", headers, body, parse: "json" | "text" | "lines", onResult: "got" })`. `onEvent("got", { ok, status, headers, value, size, truncated } | { ok: false, status: 0, error })`; `ok` is a 2xx status. No promise, no `await`: the answer is an event.
    - A data entry: `status: { fetch: "https://status.claude.com/api/v2/status.json", every: "60s" }` (`parse` is `json` unless said). `null` until the first answer, then the same shape plus `at`; again on `{ action: "data.refresh", args: { key: "status" } }`. `every` is 10 s at least.
    - A picture: `image("https://avatars.githubusercontent.com/u/1")` from a declared domain. PNG, JPEG, GIF or SVG, 10 MB and 4096 × 4096 at most; nothing is drawn until it came.
    - https and port 443 only; a redirect stays on the declared domains (5 at most). No cookies and no login of the person's: a token goes in `headers`, from the person, never from Coral. 15 s a request, 2 MB a reply (192 KB of it in an event, 512 KB in an entry), uncompressed. 4 at once and 60 a minute per mod. Every request is in the power log by method and host.
    """

    static let netTypes = """
    declare module "coral/host" {
      /** A GET or POST to a domain under powers.net in mod.json; the answer comes as onEvent(onResult, Coral.Fetched). */
      export function fetch(url: string, options?: { method?: "GET" | "POST"; headers?: Record<string, string>; body?: string;
                                                     parse?: "json" | "text" | "lines"; onResult?: string }): void;
    }
    declare namespace Coral {
      /** A fetch's answer, and a { fetch } data entry's value (with at, ms since 1970). */
      type Fetched = { ok: boolean; status: number; headers: Record<string, string>; value: unknown; size: number; truncated: boolean; at?: number }
        | { ok: false; status: 0; error: string };
    }
    """
}
