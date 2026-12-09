import AppKit
import Observation
import SwiftUI

/// A drag in the sidebar's Groups view (U.5), All by project or All's one list (T2.10): a tab or a group header picked up, the floating copy that
/// follows the pointer, where it would land and the coral line that shows it, closed groups that open while
/// held over, and the glow on a row that just landed. The drop math is `SidebarDrop`'s; this holds the
/// pointer and the frames it needs and calls the model when the drag ends.
@MainActor
@Observable
final class SidebarDragState {
    enum Item: Hashable, Sendable {
        case tab(String)
        case group(String)
        /// All by project: a project's section, its header and rows.
        case project(String)
    }

    /// Lifted: the pointer is still inside the row it picked up, and letting go puts it back. Moving: it
    /// left, the source row steps out of the list and the line shows the spot.
    enum Phase: Sendable {
        case lifted, moving
    }

    enum Drop: Equatable, Sendable {
        case tab(TabDrop)
        case group(Int)
        /// Over the right half of the canvas: shown beside this open tab, as one pair (T1.2, Figma C1).
        case beside(String)
        /// All by project: a Terminal (or an agent working in its folder) into another project's section, at that spot
        /// among its rows.
        case project(String, TabDrop)
        /// All by project: an agent working outside this project's folder, over its section. Letting go hands it off
        /// there (Figma AG4): the whole section lights, no line.
        case handOff(String)
        /// All by project: an agent that can neither move nor hand off over this section (AG6). Nothing drops; the
        /// pointer says no and a tip says why.
        case refused(String)
        /// All by project: a project's section to this place among the projects (`moveProject(_:toPlace:)`).
        case projectPlace(Int)

        var isBeside: Bool {
            if case .beside = self { return true }
            return false
        }
    }

    /// How a row or header the drag started from looks: faded while lifted, folded away while moving.
    enum SourceLook: Equatable, Sendable {
        case normal, lifted, gone
    }

    /// The list's coordinate space: the scroll view's content, so frames and the pointer don't move with
    /// scrolling.
    nonisolated static let space = "sidebarList"

    /// The floating copy sits this far right of where it was picked up, and hangs this far under the pointer.
    static let liftX: CGFloat = 26
    static let hang: CGFloat = 5

    private(set) var item: Item?
    private(set) var phase: Phase = .lifted
    private(set) var drop: Drop?
    /// The coral line's center, in list coordinates. Nil while lifted, over a closed header or the new-group
    /// slot (they light up instead), and outside the sidebar.
    private(set) var lineY: CGFloat?
    /// The row that just landed, glowing coral for a moment.
    private(set) var glowingTab: String?

    // The floating copy. Kept apart from `item` so it can fade out or glide back after the drag is over.
    private(set) var floating: Item?
    /// Pointer minus grab offset: where the picked-up row's top-left would be. Moves with no animation.
    private(set) var floatBase: CGPoint = .zero
    /// The lift off the list, animated once on pick-up and back to zero on cancel.
    private(set) var floatLift: CGSize = .zero
    private(set) var floatShown = false
    private(set) var floatWidth: CGFloat = 0

    /// Where each header, row and the new-group slot sit in list coordinates, and the list's width. Written
    /// by the views as they lay out; not observed, so measuring never redraws.
    @ObservationIgnored var rowFrames: [String: CGRect] = [:]
    @ObservationIgnored var headerFrames: [String: CGRect] = [:]
    /// All by project: each project section's header, by project id.
    @ObservationIgnored var sectionFrames: [String: CGRect] = [:]
    @ObservationIgnored var newGroupFrame: CGRect?
    @ObservationIgnored var listWidth: CGFloat = Sidebar.width - 8
    /// The list's top-left in window points (top-left origin); moves as the list scrolls.
    @ObservationIgnored var listOrigin: CGPoint = .zero
    /// Where a dragged tab drops to show beside the open tab (T1.2): the canvas's right half in window points, and
    /// that tab. Nil while no tab is on the canvas. Set by `MainPane`.
    @ObservationIgnored var besideZone: (frame: CGRect, tab: String)?

    @ObservationIgnored private var pointer: CGPoint = .zero
    @ObservationIgnored private var grab: CGSize = .zero
    @ObservationIgnored private var source: CGRect = .zero
    /// Groups opened by holding over their header during this drag; they close again unless the tab landed in one.
    @ObservationIgnored private var springOpened: Set<String> = []
    @ObservationIgnored private var hoveredHeader: String?
    /// A group that just sprang open, whose rows have no frames yet: until they lay out, the drop stays on
    /// its header (lit; letting go puts the tab last in it).
    @ObservationIgnored private var springHold: String?
    @ObservationIgnored private var springTask: Task<Void, Never>?
    @ObservationIgnored private var recomputeTask: Task<Void, Never>?
    @ObservationIgnored private var glowTask: Task<Void, Never>?
    @ObservationIgnored private var clearTask: Task<Void, Never>?
    @ObservationIgnored private var demoTask: Task<Void, Never>?
    /// Esc (or the window going inactive) ended the drag while the button is still down: the rest of that
    /// gesture (known by where it started) does nothing. A new gesture starts elsewhere and clears it.
    @ObservationIgnored private var cancelledStart: CGPoint?
    @ObservationIgnored private var gestureStart: CGPoint = .zero
    @ObservationIgnored private var cursorPushed = false
    @ObservationIgnored private var endedAt = Date.distantPast
    /// Counts drags, so a gesture that ends late can tell whether the drag it started is still the current one.
    @ObservationIgnored private var session = 0
    /// The Sample menu's drag demo holds a state still: the pointer and timers don't change it.
    @ObservationIgnored private(set) var frozen = false
    /// Once a drag starts, the window's own mouse events drive it, so the source row folding away (or any
    /// other change to the rows) can't take the gesture with it.
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private weak var trackedActions: CoralActions?
    /// The window's view state, for the part of the list that shows (`rowsViewport`).
    @ObservationIgnored private weak var listUI: WorkspaceUI?
    /// The gap between the gesture's coordinates and the ones worked out from window events, measured when
    /// the drag starts (zero when the two agree, as they should).
    @ObservationIgnored private var calibration: CGSize = .zero
    /// Scrolls the list one row or header toward the held edge (the sidebar's ScrollViewReader). Set by Sidebar.
    @ObservationIgnored var scrollToward: ((_ id: String, _ up: Bool) -> Void)?
    @ObservationIgnored private var edgeTimer: Timer?
    @ObservationIgnored private var edgeUp: Bool?
    /// The last pointer position in window coordinates, so a still pointer can be re-read after the rows move.
    @ObservationIgnored private var lastWindowPoint: (window: NSWindow, point: NSPoint)?
    /// Held this close to the list's top or bottom edge, the list scrolls (U.5, Figma "E at scale" c).
    static let edgeZone: CGFloat = 28

    var isActive: Bool { item != nil }

    /// A tap that ends a drag (or comes right after one) must not open the tab or fold the group.
    var suppressesTap: Bool { item != nil || Date().timeIntervalSince(endedAt) < 0.3 }

    /// Whether the drag would drop beside the open tab (the canvas's right half lights up).
    var dropsBeside: Bool { drop?.isBeside == true }

    /// The closed header a tab is held over: it lights up.
    var highlightedHeader: String? {
        if case .tab(.header(let group)) = drop { return group }
        return nil
    }

    var newGroupHovered: Bool { drop == .tab(.newGroup) }

    /// The project section a drop would hand off into: it lights coral with "Hand off here".
    var handOffTarget: String? {
        if case .handOff(let project) = drop { return project }
        return nil
    }

    /// Held over a section that won't take the agent: the pointer says no.
    var refusesDrop: Bool {
        if case .refused = drop { return true }
        return false
    }

    /// A section's header and shown rows, in list coordinates, for the hand-off outline.
    func sectionBounds(_ project: String, actions: CoralActions) -> CGRect? {
        guard var bounds = sectionFrames[project] else { return nil }
        if !actions.workspace.isSectionCollapsed(project) {
            for tab in actions.workspace.sidebarOrder(project) {
                if let row = rowFrames[tab.id], item != .tab(tab.id) || phase != .moving { bounds = bounds.union(row) }
            }
        }
        return bounds
    }

    /// The dashed "New group" slot shows under the list while a tab is on the move.
    var showsNewGroupSlot: Bool {
        if case .tab = item, phase == .moving { return true }
        return false
    }

    func look(ofTab id: String, group: String?, project: String? = nil) -> SourceLook {
        switch item {
        case .tab(id)?: phase == .lifted ? .lifted : .gone
        case .group(let dragged)? where dragged == group: phase == .lifted ? .lifted : .gone
        case .project(let dragged)? where dragged == project: phase == .lifted ? .lifted : .gone
        default: .normal
        }
    }

    func look(ofProject id: String) -> SourceLook {
        guard item == .project(id) else { return .normal }
        return phase == .lifted ? .lifted : .gone
    }

    func look(ofGroup id: String) -> SourceLook {
        guard item == .group(id) else { return .normal }
        return phase == .lifted ? .lifted : .gone
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The source row folding out of the list, and back.
    var collapseAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.2, dampingFraction: 0.9)
    }

    // MARK: The gesture

    /// The pointer moved with the button down over `item` (a `DragGesture` past 4 pt), in list coordinates.
    /// Only the pick-up comes from here: from then on the window's events drive the drag.
    func changed(_ item: Item, location: CGPoint, start: CGPoint, actions: CoralActions, ui: WorkspaceUI) {
        if let cancelledStart {
            guard start != cancelledStart else { return }
            self.cancelledStart = nil
        }
        // A real drag ends a frozen Drag demo and goes on from the list as it is.
        if frozen { stopDemo(actions: actions, reset: false) }
        guard self.item == nil else { return }
        begin(item, start: start, actions: actions, ui: ui)
        guard self.item == item else { return }
        startTracking(actions: actions, at: location)
        move(to: location, actions: actions)
    }

    /// The gesture saw the button come up: a tap right after it must not open the tab or fold the group, and
    /// a gesture Esc ended is over.
    func ended(start: CGPoint) {
        endedAt = Date()
        if start == cancelledStart { cancelledStart = nil }
    }

    /// The gesture is over, however it ended (the source row folding away can end it early). Once the event
    /// in hand is done, a drag it started that is still on with the button up never got its button-up (the
    /// window passed it elsewhere): it goes back. With the button still down the window's events keep driving it.
    func gestureFinished(_ item: Item, actions: CoralActions) {
        let session = session
        DispatchQueue.main.async { [weak self, weak actions] in
            MainActor.assumeIsolated {
                guard let self, let actions, self.session == session, self.item == item, !self.frozen,
                      NSEvent.pressedMouseButtons & 1 == 0 else { return }
                self.settleBack(actions: actions)
            }
        }
    }

    /// The button came up at `location`: drop where the line (or the lit header, or the slot) shows. Still
    /// lifted, outside the sidebar or on no spot, it goes back.
    private func release(_ item: Item, at location: CGPoint, actions: CoralActions) {
        endedAt = Date()
        stopEdge()
        move(to: location, actions: actions)
        guard phase == .moving, let drop, !isOutside(location) || drop.isBeside else {
            settleBack(actions: actions)
            return
        }
        land(item, on: drop, actions: actions)
    }

    // MARK: Window events

    private func startTracking(actions: CoralActions, at location: CGPoint) {
        trackedActions = actions
        calibration = .zero
        // The event being handled is the drag that started this; it ties the two coordinate systems together.
        if let event = NSApp.currentEvent, let point = listPoint(event) {
            let gap = CGSize(width: location.x - point.x, height: location.y - point.y)
            if abs(gap.width) < 40, abs(gap.height) < 40 { calibration = gap }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .leftMouseDown]) { [weak self] event in
            nonisolated(unsafe) let event = event
            MainActor.assumeIsolated { self?.track(event) }
            return event
        }
    }

    private func stopTracking() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        trackedActions = nil
        stopEdge()
        lastWindowPoint = nil
    }

    private func track(_ event: NSEvent) {
        guard let item, let actions = trackedActions, let point = listPoint(event) else { return }
        lastWindowPoint = event.window.map { (window: $0, point: event.locationInWindow) }
        let location = CGPoint(x: point.x + calibration.width, y: point.y + calibration.height)
        if event.type == .leftMouseDown {
            // A new press while still dragging: the last mouse-up never came. Nothing drops; the press goes on.
            settleBack(actions: actions)
        } else if event.type == .leftMouseUp {
            release(item, at: location, actions: actions)
        } else {
            move(to: location, actions: actions)
        }
    }

    /// An event's location in the list's coordinates (before calibration).
    private func listPoint(_ event: NSEvent) -> CGPoint? {
        guard let window = event.window else { return nil }
        return listPoint(in: window, at: event.locationInWindow)
    }

    /// A point in a window's coordinates, in the list's coordinates (before calibration).
    private func listPoint(in window: NSWindow, at locationInWindow: NSPoint) -> CGPoint? {
        guard let view = window.contentView else { return nil }
        let local = view.convert(locationInWindow, from: nil)
        let y = view.isFlipped ? local.y : view.bounds.height - local.y
        return CGPoint(x: local.x - listOrigin.x, y: y - listOrigin.y)
    }

    // MARK: Auto-scroll

    /// Held near the list's top or bottom edge while moving, the list scrolls a row at a time.
    private func updateEdge(_ location: CGPoint, actions: CoralActions) {
        guard phase == .moving, let viewport = listUI?.rowsViewport, !viewport.isEmpty,
              location.x >= -8, location.x <= listWidth + 8 else { return stopEdge() }
        let top = viewport.minY - listOrigin.y
        let bottom = viewport.maxY - listOrigin.y
        let up: Bool? = location.y < top + Self.edgeZone ? true : location.y > bottom - Self.edgeZone ? false : nil
        guard let up else { return stopEdge() }
        edgeUp = up
        guard edgeTimer == nil else { return }
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.edgeTick(actions: actions) }
        }
        // Common modes: the timer keeps firing while the mouse button is held.
        RunLoop.main.add(timer, forMode: .common)
        edgeTimer = timer
    }

    private func edgeTick(actions: CoralActions) {
        // First against the layout as it is now, so the drop matches what shows before the list moves on.
        rereadPointer(actions: actions)
        guard isActive, !frozen, let up = edgeUp, let target = edgeTarget(up: up, actions: actions) else { return stopEdge() }
        scrollToward?(target, up)
        // The rows moved under a still pointer, but `listOrigin` only follows after the layout pass: read it
        // again on the next main-queue turn.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isActive, !self.frozen, self.edgeTimer != nil else { return }
                self.rereadPointer(actions: actions)
            }
        }
    }

    /// The pointer where it was last seen, read again in the list's current position.
    private func rereadPointer(actions: CoralActions) {
        guard let last = lastWindowPoint, let point = listPoint(in: last.window, at: last.point) else { return }
        move(to: CGPoint(x: point.x + calibration.width, y: point.y + calibration.height), actions: actions)
    }

    private func stopEdge() {
        edgeTimer?.invalidate()
        edgeTimer = nil
        edgeUp = nil
    }

    /// The visible row or header just past the held edge. Only rows the list shows now count: frames of rows in
    /// folded groups linger in `rowFrames`.
    private func edgeTarget(up: Bool, actions: CoralActions) -> String? {
        guard let viewport = listUI?.rowsViewport, !viewport.isEmpty else { return nil }
        let top = viewport.minY - listOrigin.y
        let bottom = viewport.maxY - listOrigin.y
        var items: [(id: String, frame: CGRect)] = actions.workspace.visibleTabOrder().compactMap { id in rowFrames[id].map { (id, $0) } }
        // All shows no group headers.
        if !actions.workspace.allShown {
            items += actions.workspace.groups(in: actions.workspace.selectedProjectID).compactMap { g in headerFrames[g.id].map { ("header-\(g.id)", $0) } }
        }
        if up { return items.filter { $0.frame.minY < top - 1 }.max { $0.frame.minY < $1.frame.minY }?.id }
        return items.filter { $0.frame.maxY > bottom + 1 }.min { $0.frame.maxY < $1.frame.maxY }?.id
    }

    /// The picked-up row or header left the screen (project switch, the list changing view): the drag ends.
    func sourceDisappeared(_ item: Item, actions: CoralActions) {
        guard self.item == item else { return }
        settleBack(actions: actions)
    }

    /// Esc, the window going inactive, the project switching: back to where it started, nothing moves.
    /// `gestureContinues`: the button is still down, so the rest of that gesture is ignored. A frozen demo
    /// stays (it opens in a window that may not be key); Esc ends it with `stopDemo`.
    func cancel(actions: CoralActions, gestureContinues: Bool = true) {
        stopEdge()
        guard item != nil, !frozen else { return }
        if gestureContinues { cancelledStart = gestureStart }
        settleBack(actions: actions)
    }

    // MARK: Steps

    private func begin(_ item: Item, start: CGPoint, actions: CoralActions, ui: WorkspaceUI) {
        let frame: CGRect? = switch item {
        case .tab(let id): rowFrames[id]
        case .group(let id): headerFrames[id]
        case .project(let id): sectionFrames[id]
        }
        guard let frame else { return }
        endRenames(actions: actions)
        session += 1
        gestureStart = start
        listUI = ui
        clearTask?.cancel()
        ui.hideCard()
        source = frame
        grab = CGSize(width: start.x - frame.minX, height: start.y - frame.minY)
        springOpened = []
        hoveredHeader = nil
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            floating = item
            floatWidth = max(frame.width - Self.liftX - 4, 120)
            floatBase = frame.origin
            floatLift = .zero
            floatShown = reduceMotion ? false : true
        }
        withAnimation(collapseAnimation) {
            self.item = item
            phase = .lifted
            drop = nil
            lineY = nil
        }
        let lift = CGSize(width: Self.liftX, height: grab.height + Self.hang)
        if reduceMotion {
            withTransaction(still) { floatLift = lift }
            withAnimation(.easeOut(duration: 0.15)) { floatShown = true }
        } else {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) { floatLift = lift }
        }
        pushCursor()
    }

    private func move(to location: CGPoint, actions: CoralActions) {
        pointer = location
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { floatBase = CGPoint(x: location.x - grab.width, y: location.y - grab.height) }
        if phase == .lifted, !source.contains(location) {
            withAnimation(collapseAnimation) { phase = .moving }
            // The list closed up under the pointer: look again once the rows have their new frames.
            scheduleRecompute(actions: actions, after: .milliseconds(240))
        }
        if cursorPushed { NSCursor.closedHand.set() }
        recompute(actions: actions)
        updateEdge(location, actions: actions)
    }

    /// Off the list: more than 8 pt past either side, or above or below the part of it that shows (over the
    /// nav rows or the Projects list). Nothing drops there.
    private func isOutside(_ location: CGPoint) -> Bool {
        if location.x < -8 || location.x > listWidth + 8 { return true }
        guard let viewport = listUI?.rowsViewport, !viewport.isEmpty else { return false }
        return location.y < viewport.minY - listOrigin.y - 8 || location.y > viewport.maxY - listOrigin.y + 8
    }

    /// Where it would drop now, from the frames measured in the current layout.
    private func recompute(actions: CoralActions) {
        guard let item else { return }
        if let held = springHold {
            let newDrop: Drop? = phase == .moving && !isOutside(pointer) ? .tab(.header(held)) : nil
            if newDrop != drop { withAnimation(Motion.hover) { drop = newDrop } }
            if lineY != nil { lineY = nil }
            return
        }
        var newDrop: Drop?
        var newLine: CGFloat?
        let window = CGPoint(x: pointer.x + listOrigin.x, y: pointer.y + listOrigin.y)
        if phase == .moving, case .tab(let id) = item, let zone = besideZone, zone.tab != id,
           zone.frame.contains(window), sameProject(id, zone.tab, actions: actions) {
            newDrop = .beside(zone.tab)
        } else if phase == .moving, !isOutside(pointer) {
            let layout = layout(actions: actions)
            switch item {
            case .tab(let id):
                if actions.workspace.allShown, actions.workspace.allSort == .byProject {
                    if let hit = projectDrop(at: pointer.y, dragging: id, actions: actions) {
                        newDrop = hit.drop
                        newLine = hit.lineY
                    }
                } else if let hit = actions.workspace.allShown
                    ? SidebarDrop.sectionDrop(at: pointer.y, dragging: id, rows: layout.entries)
                    : SidebarDrop.tabDrop(at: pointer.y, dragging: id, in: layout) {
                    newDrop = .tab(hit.drop)
                    newLine = hit.lineY
                }
            case .group(let id):
                if let hit = SidebarDrop.groupDrop(at: pointer.y, dragging: id, in: layout) {
                    newDrop = .group(hit.index)
                    newLine = hit.lineY
                }
            case .project(let id):
                if let hit = sectionPlace(at: pointer.y, dragging: id, actions: actions) {
                    newDrop = .projectPlace(hit.place)
                    newLine = hit.lineY
                }
            }
        }
        if newDrop != drop { withAnimation(Motion.hover) { drop = newDrop } }
        if newLine != lineY { lineY = newLine }
        // Here, not only on a pointer move: a scroll or a late look can bring a refusing section under a still pointer.
        if cursorPushed { (refusesDrop ? NSCursor.operationNotAllowed : NSCursor.closedHand).set() }
        springLoad(highlightedHeader, actions: actions)
    }

    /// All by project: the section under the pointer is the one whose header is the last above it. In the tab's own
    /// section it moves among its own rows; in another, a tab that may move (`canMoveTab`) drops among that project's
    /// rows, or on top of them when the section is folded. An agent that can't (it works elsewhere) hands off over the
    /// whole section when it can, else that section refuses it.
    private func projectDrop(at y: CGFloat, dragging id: String,
                             actions: CoralActions) -> (drop: Drop, lineY: CGFloat?)? {
        let workspace = actions.workspace
        guard let owner = workspace.tabs.first(where: { $0.id == id })?.projectID else { return nil }
        func rows(_ project: String) -> [SidebarDropLayout.Entry] {
            workspace.sidebarOrder(project).compactMap { tab in
                guard tab.id != id || phase != .moving, let frame = rowFrames[tab.id] else { return nil }
                return .init(item: .row(tab: tab.id, group: tab.groupID), frame: frame)
            }
        }
        let headers = workspace.allSections().compactMap { section in
            sectionFrames[section.project.id].map { (project: section.project.id, frame: $0) }
        }
        let under = headers.last { $0.frame.minY <= y } ?? headers.first
        let own = { SidebarDrop.sectionDrop(at: y, dragging: id, rows: rows(owner)).map { (Drop.tab($0.drop), $0.lineY) } }
        guard let under, under.project != owner else { return own() }
        guard actions.canMoveTab(id, toProject: under.project) else {
            guard workspace.tabs.first(where: { $0.id == id })?.isAgent == true else { return own() }
            return (actions.canHandOff(id, into: under.project) ? .handOff(under.project) : .refused(under.project), nil)
        }
        if workspace.isSectionCollapsed(under.project) {
            return (.project(under.project, .slot(group: nil, index: 0)), under.frame.maxY)
        }
        return SidebarDrop.sectionDrop(at: y, dragging: id, rows: rows(under.project))
            .map { (.project(under.project, $0.drop), $0.lineY) }
    }

    /// All by project, a project's section on the move: the spots are the tops of the other sections and the bottom of
    /// the last (Home stays first), as for a group. The place is among all the listed projects, so a project with no
    /// tab open (no section) keeps its place between them.
    private func sectionPlace(at y: CGFloat, dragging id: String,
                              actions: CoralActions) -> (place: Int, lineY: CGFloat)? {
        let workspace = actions.workspace
        let others = workspace.allSections().map(\.project.id).filter { $0 != id && !workspace.isHome($0) }
        var entries: [SidebarDropLayout.Entry] = []
        for project in others {
            guard let frame = sectionFrames[project] else { continue }
            let collapsed = workspace.isSectionCollapsed(project)
            entries.append(.init(item: .header(group: project, collapsed: collapsed), frame: frame))
            guard !collapsed else { continue }
            for tab in workspace.sidebarOrder(project) {
                if let row = rowFrames[tab.id] { entries.append(.init(item: .row(tab: tab.id, group: project), frame: row)) }
            }
        }
        guard let hit = SidebarDrop.groupDrop(at: y, dragging: id, in: SidebarDropLayout(entries: entries, newGroupZone: nil))
        else { return nil }
        let rest = workspace.listedProjects.map(\.id).filter { $0 != id }
        let shown = entries.compactMap { entry -> String? in
            if case .header(let project, _) = entry.item { return project }
            return nil
        }
        let place = if hit.index < shown.count { rest.firstIndex(of: shown[hit.index]) ?? rest.count } else {
            shown.last.flatMap { rest.firstIndex(of: $0) }.map { $0 + 1 } ?? rest.count
        }
        return (place, hit.lineY)
    }

    /// A pair is two tabs of one project: in All, the canvas doesn't light up for another project's tab.
    private func sameProject(_ a: String, _ b: String, actions: CoralActions) -> Bool {
        let tabs = actions.workspace.tabs
        guard let first = tabs.first(where: { $0.id == a })?.projectID else { return false }
        return first == tabs.first { $0.id == b }?.projectID
    }

    private func scheduleRecompute(actions: CoralActions, after delay: Duration) {
        recomputeTask?.cancel()
        recomputeTask = Task { @MainActor [weak self, weak actions] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let actions, self.item != nil else { return }
            // The rows have laid out by now, a group that sprang open included.
            self.springHold = nil
            self.recompute(actions: actions)
        }
    }

    /// The list as the drop math sees it: the loose rows, then headers and visible rows top to bottom, with
    /// the new-group slot while it shows. The row being moved is left out once it has stepped out of the list.
    private func layout(actions: CoralActions) -> SidebarDropLayout {
        let project = actions.workspace.selectedProjectID
        var entries: [SidebarDropLayout.Entry] = []
        func add(_ tab: TabItem) {
            if case .tab(tab.id) = item, phase == .moving { return }
            if let frame = rowFrames[tab.id] { entries.append(.init(item: .row(tab: tab.id, group: tab.groupID), frame: frame)) }
        }
        // All by project: only the rows of the dragged tab's own project, which show with no group headers. All as
        // one list: every row, as one section (no row says a group, so a slot's index counts the whole list).
        if actions.workspace.allShown {
            if actions.workspace.allSort == .list {
                for tab in actions.workspace.allList() where item != .tab(tab.id) || phase != .moving {
                    if let frame = rowFrames[tab.id] { entries.append(.init(item: .row(tab: tab.id, group: nil), frame: frame)) }
                }
            } else if case .tab(let id) = item, let owner = actions.workspace.tabs.first(where: { $0.id == id }) {
                actions.workspace.sidebarOrder(owner.projectID).forEach(add)
            }
            return SidebarDropLayout(entries: entries, newGroupZone: nil)
        }
        actions.workspace.looseTabs(in: project).forEach(add)
        for group in actions.workspace.groups(in: project) {
            guard let frame = headerFrames[group.id] else { continue }
            let collapsed = actions.workspace.isCollapsed(group.id)
            entries.append(.init(item: .header(group: group.id, collapsed: collapsed), frame: frame))
            if !collapsed { actions.workspace.tabs(inGroup: group.id).forEach(add) }
        }
        return SidebarDropLayout(entries: entries, newGroupZone: showsNewGroupSlot ? newGroupFrame : nil)
    }

    /// Held over a closed header for 0.6 s, the group opens, as folders do in Finder.
    private func springLoad(_ header: String?, actions: CoralActions) {
        guard header != hoveredHeader else { return }
        hoveredHeader = header
        springTask?.cancel()
        guard let header else { return }
        springTask = Task { @MainActor [weak self, weak actions] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, let actions, !self.frozen, self.item != nil,
                  self.hoveredHeader == header else { return }
            self.springOpened.insert(header)
            self.hoveredHeader = nil
            // Its rows' frames are stale or missing until they lay out: hold the drop on the header till then.
            self.springHold = header
            actions.setCollapsed(header, false)
            self.scheduleRecompute(actions: actions, after: .milliseconds(360))
        }
    }

    /// Lets go on a spot: the model moves it (and says so in a toast at the bottom of the sidebar), the
    /// floating copy fades as the row lands glowing, and groups opened on the way close again. Let go where
    /// it already was, nothing moves and the copy glides back as on Esc.
    private func land(_ item: Item, on drop: Drop, actions: CoralActions) {
        let opened = springOpened
        var target: String?
        var moved = false
        // The model moves first, in the same turn as the drag ends, so the row steps back in at its new spot.
        switch (item, drop) {
        case (.tab(let id), .tab(.slot(_, let index))) where actions.workspace.allShown && actions.workspace.allSort == .list:
            moved = actions.moveInList(id, to: index)
        case (.tab(let id), .project(let project, .slot(let group, let index))):
            target = group
            moved = actions.moveTab(id, toProject: project, group: group, at: index, announce: .sidebar)
        case (.tab(let id), .tab(.slot(let group, let index))):
            target = group
            moved = actions.moveTab(id, toGroup: group, at: index, announce: .sidebar)
        case (.tab(let id), .tab(.header(let group))):
            target = group
            moved = actions.moveTab(id, toGroup: group, announce: .sidebar)
        case (.tab(let id), .tab(.newGroup)):
            target = actions.newGroup(with: id, announce: .sidebar)
            moved = target != nil
        case (.group(let id), .group(let index)):
            moved = actions.moveGroup(id, to: index)
        case (.project(let id), .projectPlace(let place)):
            moved = actions.moveProject(id, toPlace: place)
        case (.tab(let id), .handOff(let project)):
            // Nothing moves: the row settles back and its Chat shows the hand off starting.
            _ = actions.handOff(id, into: project)
        case (.tab(let id), .beside(let open)):
            // The group the pair now sits in stays open, as for a drop into a group.
            target = actions.workspace.tabs.first { $0.id == open }?.groupID
            moved = actions.perform(.splitWith(open, id))
        default:
            break
        }
        finish(back: !moved)
        for group in opened where group != target || !moved { actions.setCollapsed(group, true) }
        if moved, case .tab(let id) = item { glow(id) }
    }

    /// Nothing moves: the floating copy glides back to the row's spot and fades, the row comes back.
    private func settleBack(actions: CoralActions) {
        stopEdge()
        let opened = springOpened
        finish(back: true)
        for group in opened { actions.setCollapsed(group, true) }
    }

    /// A drag ends an open tab or group rename, keeping what was typed: the name field gives up the keyboard
    /// and saves as on a click away. A rename whose field never had the keyboard just closes.
    private func endRenames(actions: CoralActions) {
        let tab = actions.workspace.renamingTabID, group = actions.workspace.renamingGroupID
        guard tab != nil || group != nil else { return }
        if let window = NSApp.keyWindow, window.firstResponder is NSText { window.makeFirstResponder(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak actions] in
            MainActor.assumeIsolated {
                guard let actions else { return }
                if let tab, actions.workspace.renamingTabID == tab { actions.cancelRename() }
                if let group, actions.workspace.renamingGroupID == group { actions.cancelGroupRename() }
            }
        }
    }

    private func finish(back: Bool) {
        stopEdge()
        springTask?.cancel()
        recomputeTask?.cancel()
        hoveredHeader = nil
        springHold = nil
        springOpened = []
        newGroupFrame = nil
        endedAt = Date()
        withAnimation(Motion.standard) {
            item = nil
            phase = .lifted
            drop = nil
            lineY = nil
        }
        if back && !reduceMotion {
            withAnimation(Motion.standard) {
                floatBase = source.origin
                floatLift = .zero
                floatShown = false
            }
        } else {
            withAnimation(.easeOut(duration: back ? 0.18 : 0.15)) { floatShown = false }
        }
        clearTask?.cancel()
        clearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, self.item == nil else { return }
            self.floating = nil
        }
        stopTracking()
        popCursor()
    }

    /// A row that just landed (a drop, ⌥⌘↑ / ⌥⌘↓ into another group) glows coral and fades over 1.2 s. It
    /// lights a moment after the move: a row that changed groups is a new view, and a change made in the
    /// same turn as its arrival doesn't show.
    func glow(_ tab: String) {
        glowTask?.cancel()
        glowTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.glowDelay))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.15)) { self.glowingTab = tab }
            guard !self.frozen else { return }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, self.glowingTab == tab else { return }
            withAnimation(.easeOut(duration: 1.2)) { self.glowingTab = nil }
        }
    }

    private static let glowDelay = 150

    // MARK: Cursor

    private func pushCursor() {
        guard !cursorPushed else { return }
        NSCursor.closedHand.push()
        cursorPushed = true
    }

    private func popCursor() {
        guard cursorPushed else { return }
        NSCursor.pop()
        cursorPushed = false
    }

    // MARK: Demo (Sample menu, -SampleDragDemo N)

    /// Freezes the sidebar in one of the six designed states (Figma "Drag tabs between groups") on core-api,
    /// with "Latency badge in README" as the dragged tab. Needs no mouse.
    func startDemo(_ step: Int, actions: CoralActions, ui: WorkspaceUI) {
        stopDemo(actions: actions, reset: false)
        actions.reload(from: SampleWorkspace())
        ui.hideHome()
        actions.perform(.projectSwitch("core-api"))
        let release = "release-2", main = "api-main", tab = Item.tab("codex-1")
        switch step {
        case 4, 5: actions.setCollapsed(main, true)
        default: actions.setCollapsed(release, true)
        }
        frozen = true
        demoTask = Task { @MainActor [weak self, weak actions, weak ui] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, let actions, let ui, let src = self.rowFrames["codex-1"] else { return }
            let grabX: CGFloat = 40, grabY: CGFloat = 20
            let start = CGPoint(x: src.minX + grabX, y: src.minY + grabY)
            if step == 5 {
                actions.moveTab("codex-1", toGroup: release, at: 1, announce: .sidebar)
                self.glow("codex-1")
                return
            }
            self.begin(tab, start: start, actions: actions, ui: ui)
            if step == 1 {
                self.move(to: CGPoint(x: start.x + 6, y: start.y + 14), actions: actions)
                return
            }
            // Out of the row so it steps out of the list, then to the spot once the rows have moved up.
            self.move(to: CGPoint(x: start.x, y: src.minY - 30), actions: actions)
            if step == 4 { self.springOpened.insert(release) }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            let x = src.minX + grabX
            let y: CGFloat? = switch step {
            case 2: self.rowFrames["bench"]?.maxY
            case 3: self.headerFrames[release].map { $0.maxY - 6 }
            case 4: self.rowFrames["codex-4"]?.minY
            default: self.newGroupFrame?.midY
            }
            if let y { self.move(to: CGPoint(x: x, y: y), actions: actions) }
        }
    }

    /// Ends the demo; `reset` puts the sample back as it was.
    func stopDemo(actions: CoralActions, reset: Bool = true) {
        demoTask?.cancel()
        stopEdge()
        let wasFrozen = frozen
        frozen = false
        guard wasFrozen else { return }
        if item != nil { settleBack(actions: actions) }
        glowTask?.cancel()
        withAnimation(.easeOut(duration: 0.3)) { glowingTab = nil }
        if reset { actions.reload(from: SampleWorkspace()) }
    }
}

// MARK: - Views

/// Makes a sidebar row or group header draggable in the Groups view. The gesture only picks it up (the
/// window's events drive the drag after that) and runs beside the row's own tap, which `suppressesTap` keeps
/// from firing at the end of a drag.
struct SidebarDragSource: ViewModifier {
    let item: SidebarDragState.Item
    let actions: CoralActions
    let ui: WorkspaceUI
    let enabled: Bool

    @GestureState private var pressing = false

    func body(content: Content) -> some View {
        let drag = ui.sidebarDrag
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named(SidebarDragState.space))
                    .updating($pressing) { _, state, _ in state = true }
                    .onChanged { value in
                        drag.changed(item, location: value.location, start: value.startLocation, actions: actions, ui: ui)
                    }
                    .onEnded { value in drag.ended(start: value.startLocation) },
                including: enabled ? .all : .subviews)
            .onChange(of: pressing) { _, now in
                if !now { drag.gestureFinished(item, actions: actions) }
            }
            .onDisappear { drag.sourceDisappeared(item, actions: actions) }
    }
}

/// The look of a row or header the drag started from: 35% while lifted; folded to nothing while moving
/// (with Reduce Motion it only fades and keeps its place, so nothing slides).
struct SidebarSourceLook: ViewModifier {
    let look: SidebarDragState.SourceLook
    let animation: Animation

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let gone = look == .gone && !reduceMotion
        content
            .opacity(look == .normal ? 1 : look == .lifted ? 0.35 : 0)
            .frame(height: gone ? 0 : nil, alignment: .top)
            .clipped()
            // The list's 2 pt spacing goes too, so the rows close up all the way.
            .padding(.bottom, gone ? -2 : 0)
            .animation(animation, value: look)
    }
}

/// What floats over the list during a drag: the coral line at the spot and the lifted copy of the row or
/// header under the pointer. Drawn in the list's coordinates, never hit.
struct SidebarDragOverlay: View {
    let drag: SidebarDragState
    let actions: CoralActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let y = drag.lineY {
                DropLine()
                    .frame(width: max(drag.listWidth - 12, 0), height: 8)
                    .offset(x: 6, y: y - 4)
                    .id(reduceMotion ? y : 0)
                    .transition(.opacity)
                    // Glides from spot to spot; with Reduce Motion the old line fades out as the new one fades in.
                    .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.18, dampingFraction: 0.9),
                               value: y)
            }
            if let project = drag.handOffTarget, let bounds = drag.sectionBounds(project, actions: actions) {
                HandOffOutline()
                    .frame(width: max(drag.listWidth - 8, 0), height: bounds.height + 8)
                    .offset(x: 4, y: bounds.minY - 4)
                    .transition(.opacity)
            }
            if let floating = drag.floating {
                VStack(alignment: .leading, spacing: 6) {
                    lifted(floating)
                        .frame(width: drag.floatWidth, alignment: .leading)
                    if case .refused(let project)? = drag.drop, case .tab(let id) = floating,
                       let reason = stayReason(id, over: project) {
                        Text(reason)
                            .font(TypeScale.small)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: max(drag.floatWidth - 20, 120), alignment: .leading)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Theme.card, in: .rect(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.10), lineWidth: 1))
                            .padding(.leading, 20)
                            .transition(.opacity)
                    }
                }
                .offset(drag.floatLift)
                .offset(x: drag.floatBase.x, y: drag.floatBase.y)
                .opacity(drag.floatShown ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : Motion.hover, value: drag.lineY == nil)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : Motion.hover, value: drag.handOffTarget)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : Motion.hover, value: drag.refusesDrop)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Why an agent held over `project` stays where it is (Figma AG6): one line.
    private func stayReason(_ id: String, over project: String) -> String? {
        let workspace = actions.workspace
        guard let tab = workspace.tabs.first(where: { $0.id == id }), tab.isAgent,
              let target = workspace.projects.first(where: { $0.id == project }) else { return nil }
        let launch = workspace.launches[id]
        if launch?.worktree != nil { return "Works in a worktree, so it stays with its repo." }
        let place = launch.map { "Works in \(Project.shownPath($0.workingFolder)). " } ?? ""
        // Nothing hands off into these, whatever the agent.
        if workspace.isHome(project) { return place + "No agent starts in Home, so it stays." }
        if target.folder == nil { return "\(target.name) has no folder on this Mac, so it stays." }
        return TerminalHandoffs.kinds.contains(tab.kind)
            ? place + "It can't hand off right now, so it stays."
            : place + "\(tab.kind.displayName) can't hand off, so it stays."
    }

    @ViewBuilder
    private func lifted(_ item: SidebarDragState.Item) -> some View {
        switch item {
        case .tab(let id):
            if let tab = actions.workspace.tabs.first(where: { $0.id == id }) {
                LiftedTabRow(tab: tab, folder: RowLineText.folderName(of: tab, in: actions.workspace))
            }
        case .group(let id):
            if let group = actions.workspace.group(id) { LiftedGroupHeader(group: group, tabs: actions.workspace.tabs(inGroup: id)) }
        case .project(let id):
            if let section = actions.workspace.allSections().first(where: { $0.project.id == id }) {
                LiftedSectionHeader(section: section)
            }
        }
    }
}

/// A project's section an agent would hand off into (Figma AG4): outlined coral on a faint coral wash, "Hand off here"
/// at its top right, where the drop line would be for a move.
private struct HandOffOutline: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(Theme.coral.opacity(0.06))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.coral, lineWidth: 1.5))
            .overlay(alignment: .topTrailing) {
                Text("Hand off here")
                    .font(TypeScale.small.weight(.medium))
                    .foregroundStyle(Theme.onCoral)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Theme.coral, in: .capsule)
                    .padding(.top, 9)
                    .padding(.trailing, 8)
            }
    }
}

/// The coral line with a small hollow circle at its left end.
private struct DropLine: View {
    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .strokeBorder(Theme.coral, lineWidth: 1.5)
                .frame(width: 7, height: 7)
            Rectangle()
                .fill(Theme.coral)
                .frame(height: 2)
        }
    }
}

/// The floating copy of a row: the row on a card with a soft shadow.
private struct LiftedTabRow: View {
    let tab: TabItem
    let folder: String?

    var body: some View {
        HStack(spacing: 10) {
            AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(tab.title)
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(Theme.textStrong)
                    .frame(height: 17)
                RowLineText(tab: tab, folder: folder)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let time = tab.time {
                Text(time)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.chromeTertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .liftedCard()
    }
}

/// The floating copy of a group header: the header's own line, its name a step brighter, on a card.
private struct LiftedGroupHeader: View {
    let group: TabGroup
    let tabs: [TabItem]

    var body: some View {
        GroupHeaderLabel(group: group, tabs: tabs, collapsed: false) {
            Text(group.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .liftedCard()
    }
}

/// All by project: a project's section header as it floats under the pointer.
private struct LiftedSectionHeader: View {
    let section: AllSection

    var body: some View {
        GroupHeaderLabel(dot: Color(rgb: section.project.color), tabs: section.tabs, collapsed: false) {
            Text(section.project.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .liftedCard()
    }
}

private extension View {
    func liftedCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        return background {
            shape.fill(Theme.liftedRow)
                .shadow(color: Theme.cardShadow, radius: 12, y: 6)
        }
        .overlay(shape.strokeBorder(Theme.cardHairline, lineWidth: 1))
    }
}

/// The dashed "New group" slot under the list while a tab is dragged; it fills in when the tab is over it.
/// All by project: the top of the section a hand off was dropped on (Figma AG5), dashed, until Start puts the new
/// session there.
struct NewSessionSlot: View {
    var body: some View {
        Text("New session starts here")
            .font(TypeScale.small)
            .foregroundStyle(Theme.coralText)
            .opacity(0.8)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Theme.coral.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            .accessibilityHidden(true)
    }
}

struct NewGroupSlot: View {
    let hovered: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        HStack(spacing: 6) {
            Icon(.plus, .body, .medium)
            Text("New group")
                .font(TypeScale.rowTitle)
        }
        .foregroundStyle(Theme.coralText)
        .opacity(hovered ? 1 : 0.6)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .background {
            shape.fill(Theme.coralWashBottom).opacity(hovered ? 1 : 0)
            shape.strokeBorder(Theme.coral.opacity(hovered ? 0.9 : 0.35),
                               style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        .animation(Motion.hover, value: hovered)
        .accessibilityHidden(true)
    }
}

/// The coral glow on a row that just landed.
struct DropGlow: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        shape.fill(Theme.coralWashBottom)
            .overlay(shape.strokeBorder(Theme.coral.opacity(0.7), lineWidth: 1.5))
    }
}
