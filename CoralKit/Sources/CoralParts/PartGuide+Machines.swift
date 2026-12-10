import Foundation

extension PartGuide {
    /// K12a · herdr's machines with only this Mac (docs/39 "As built (K12a)"): the list, a project's
    /// `machine`, and `on` / `machine` taken as this Mac and refused for any other (`ModMachine`).
    static var machinesSection: Section {
        Section(markdown: { _ in machinesMarkdown }, types: machinesTypes)
    }

    static let machinesMarkdown = """
    ## Machines

    - `ws.machines` is herdr's `machines()`: `[{ name: null, layout: "ready" }]`, this Mac only for now. Every project's `machine` is `null`, herdr's "this computer".
    - herdr's `on: space.machine` ports as it is: `on` in `command.run`'s args, on a run entry, in `readFile`, `writeFile` and `watchFolder`, and `machine` on `project.add`, `tab.new` and `agent.start`, take `null`, `""` or nothing as this Mac. Any other name is refused: "\(ModMachine.noOthers)".
    - A list grouped by machine shows one group: draw the others only when `ws.machines` has more. `hc machine ls` is `ws.machines` without this Mac (none yet).
    - Never from a mod: adding, removing, renaming or logging in to a machine, `hc exec --on`, `ssh -G`.
    """

    static let machinesTypes = """
    declare namespace Coral {
      /** herdr's machines(): null names this Mac, the only one yet. */
      interface Machine { name: string | null; layout: "loading" | "ready" | "unavailable" }
    }
    """
}
