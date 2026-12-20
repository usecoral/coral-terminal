import Foundation

extension PartGuide {
    /// One project in `workspace` (docs/39 section 2.1). The app's `ModWorkspaceData` builds exactly these; a test holds
    /// the two together.
    public static let workspaceProjectFields: [PartProp] = [
        PartProp("id", "string"), PartProp("name", "string"),
        PartProp("path", "string", "\"~/code/app\", for showing only: commands and files take the project, never a path."),
        PartProp("color", "string", "#RRGGBB"), PartProp("pinned", "boolean"), PartProp("home", "boolean"),
        PartProp("open", "boolean", "The open project of this copy's window."),
        PartProp("status", "Status | null", "Its most urgent agent: needsYou, working, done, idle."),
        PartProp("needsYou", "number"), PartProp("branch", "string | null"),
        PartProp("machine", "string | null", "herdr's: null is this Mac, the only one yet (K12a)."),
        PartProp("groups", "{ id: string; name: string; tint: string; collapsed: boolean }[]"),
        PartProp("tabs", "Tab[]", "In the sidebar's order."),
    ]

    /// One tab in a project's `tabs`.
    public static let workspaceTabFields: [PartProp] = [
        PartProp("id", "string"), PartProp("project", "string"), PartProp("group", "string | null"), PartProp("index", "number"),
        PartProp("kind", "\"agent\" | \"terminal\""), PartProp("agent", "string"), PartProp("name", "string", "\"Claude 1\"."),
        PartProp("title", "string", "May hold words from a prompt; what looks like a secret is •••."),
        PartProp("model", "string | null"), PartProp("status", "Status | null", "Null for a Terminal."),
        PartProp("since", "string | null", "ISO: when what its time counts began."), PartProp("pinned", "boolean"),
        PartProp("settled", "boolean", "Put away on this window: off the list, still running."),
        PartProp("settledAt", "string | null", "ISO: when it was put away."),
        PartProp("snoozedUntil", "string | null", "ISO: when a snoozed tab comes back; \"indefinitely\" until woken."),
        PartProp("branch", "string", "\"\" outside git."),
        PartProp("worktree", "{ path: string; branch: string } | null", "A worktree Coral made for it."),
        PartProp("folder", "string | null", "\"~/…\" where Coral started it."),
        PartProp("open", "boolean", "The open tab of this copy's window."),
        PartProp("pair", "{ with: string; side: \"left\" | \"right\"; zoomed: boolean } | null"),
        PartProp("ask", "{ kind: \"perm\" | \"q\" | \"plan\" | \"form\" | \"net\" | \"secret\"; since: string | null } | null",
                 "What it waits on, never what it says."),
        PartProp("servers", "{ port: number; label: string }[]"),
        PartProp("handedOffTo", "string | null"), PartProp("continuedFrom", "string | null"),
        PartProp("startedBy", "string | null", "The id of the agent tab that started it."),
        PartProp("startedTask", "string | null", "The start of the task it was given."),
    ]

    /// `focus`: the copy's window.
    public static let focusFields: [PartProp] = [
        PartProp("project", "string"), PartProp("tab", "string | null"), PartProp("side", "\"left\" | \"right\" | \"only\" | null"),
        PartProp("agent", "string | null"), PartProp("overview", "boolean"),
        PartProp("window", "{ width: number; height: number; fullScreen: boolean; active: boolean; appearance: \"light\" | \"dark\" }"),
    ]

    /// `app`: what the person can run and use.
    public static let appFields: [PartProp] = [
        PartProp("layout", "string"), PartProp("layouts", "string[]"),
        PartProp("commands", "{ name: string; args: string[]; title: string }[]", "The named actions a view may run."),
        PartProp("keys", "{ command: string; keys: string }[]"), PartProp("themes", "string[]"),
        PartProp("agents", "KnownAgent[]", "What agent.start takes (herdr's knownAgents())."),
    ]

    private static func fieldsLine(_ fields: [PartProp]) -> String {
        fields.map { "`\($0.name)`" }.joined(separator: ", ")
    }

    private static func interface(_ name: String, _ fields: [PartProp]) -> String {
        "  interface \(name) {\n" + fields.map { ($0.note.isEmpty ? "" : "    /** \($0.note) */\n") + "    \($0.name): \($0.type);" }.joined(separator: "\n") + "\n  }"
    }

    /// K2 · workspace data (docs/39 section 2, Lanes A and A2): every project and tab, the window, the app, a copy's own
    /// area and tab, and data entries that run per tab or in every project with a yes.
    static var workspaceSection: Section {
        Section(markdown: { _ in
            """
            ## Projects, tabs and the window

            `data = { ws: { subscribe: "workspace" }, focus: { subscribe: "focus" }, app: { subscribe: "app" } }`; `workspace` needs `"reads": ["workspace"]`, which asks no card: `ws` has every project at once (`mods check` and `shot` draw a sample of four). A view that subscribes draws again on each change (10 a second at most): ask only for what you draw.

            - `ws`: `{ seq, machines, projects, truncated }`; `where: { project: "open" | "here" | id }` keeps one. A project: \(fieldsLine(workspaceProjectFields)). A tab: \(fieldsLine(workspaceTabFields)). Types: `Coral.Project`, `Coral.Tab`.
            - `focus`: \(fieldsLine(focusFields)). `app`: \(fieldsLine(appFields)). Every view gets `size: { width, height }` and `here: { tab } | null`.
            - `ask` is a kind, never its words. Paths are `~` text. 64 projects of 128 tabs, 256 KB: past that, `truncated`.
            - `each: "agents"` (or `"tabs"`) on a run entry runs it per tab (\(ModData.maxTabs) at most) with `$branch`, `$tab`, `$name` in `values`: `{ [tabId]: value | null }`, `runs.<key>.tabs[tabId]`. `"cwd": "tab"` in `mod.json` runs it in the tab's folder or worktree.
            - `"scope": "granted"` on the command in `mod.json` (the card says "in every project you allow") and `scope: "granted"` on the entry run it in each project with a yes (32 at most): `{ [projectId]: value | null }`, `runs.<key>.projects[projectId]`. Not with `each`.
            """
        }, types: """
        declare namespace Coral {
          type Status = "needsYou" | "working" | "done" | "idle";
          interface Workspace { seq: number; machines: Machine[]; projects: Project[]; truncated: boolean }
        \(interface("Project", workspaceProjectFields))
        \(interface("Tab", workspaceTabFields))
        \(interface("Focus", focusFields))
        \(interface("App", appFields))
          interface Size { width: number; height: number }
          interface Here { tab: string }
        }
        """)
    }
}
