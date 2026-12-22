/// How every window is arranged right now, by window number: which display and tile it's in, its
/// desktop, who it shares a tile with, how wide it is.
///
/// Tiles keeps one of these in memory for every set of displays it has seen since it started.
/// Unplug the monitor and the desk arrangement is put aside whole; plug it back in and
/// every window goes back to its own place, even two windows of the same app. If an app was
/// reopened meanwhile, its new window takes the old one's place. The copy on disk
/// (`Scene`) only knows apps, and is used when Tiles wasn't running last time.
public struct Arrangement: Equatable {
    public var orders: [String: [UInt32]]
    public var layouts: [String: LayoutKind]
    public var parameters: [String: LayoutParameters]
    public var workspaces: Workspaces
    /// "display#number" → the layout that desktop had last time.
    public var workspaceLayouts: [String: LayoutKind]
    /// Window → the window whose tile it shares.
    public var stackedOn: [UInt32: UInt32]
    /// Hosts whose shared tile is split side by side instead of showing tabs.
    public var nested: Set<UInt32>
    public var scrollWidths: [UInt32: Double]
    public var scrollOffsets: [String: Double]
    /// Window → its app, to recognise an app that was closed and opened again.
    public var apps: [UInt32: String]

    public init(orders: [String: [UInt32]] = [:], layouts: [String: LayoutKind] = [:],
                parameters: [String: LayoutParameters] = [:], workspaces: Workspaces = Workspaces(),
                workspaceLayouts: [String: LayoutKind] = [:], stackedOn: [UInt32: UInt32] = [:],
                nested: Set<UInt32> = [], scrollWidths: [UInt32: Double] = [:], scrollOffsets: [String: Double] = [:],
                apps: [UInt32: String] = [:]) {
        self.orders = orders
        self.layouts = layouts
        self.parameters = parameters
        self.workspaces = workspaces
        self.workspaceLayouts = workspaceLayouts
        self.stackedOn = stackedOn
        self.nested = nested
        self.scrollWidths = scrollWidths
        self.scrollOffsets = scrollOffsets
        self.apps = apps
    }

    /// `new` takes over everything about `old`: its tile, desktop, tabs and width.
    /// For macOS's own window tabs (Finder, Terminal, Safari…), where every tab is secretly a
    /// separate window and switching tabs swaps one for the other.
    public mutating func replace(_ old: UInt32, with new: UInt32) {
        guard old != new else { return }
        for (d, ids) in orders {
            guard let i = ids.firstIndex(of: old) else { continue }
            orders[d]?[i] = new
            orders[d]?.removeAll { $0 == old }
            var seen = false
            orders[d]?.removeAll { id in
                guard id == new else { return false }
                defer { seen = true }
                return seen
            }
        }
        workspaces.replace(old, with: new)
        if let host = stackedOn.removeValue(forKey: old), host != new { stackedOn[new] = host }
        for (id, host) in stackedOn where host == old { stackedOn[id] = id == new ? nil : new }
        if nested.remove(old) != nil { nested.insert(new) }
        if let width = scrollWidths.removeValue(forKey: old) { scrollWidths[new] = width }
        if let app = apps.removeValue(forKey: old) { apps[new] = app }
    }

    /// Apps quit and open again (an update, a crash), and then their windows have new numbers.
    /// Each window that closed since hands its place to one of the same app that has a tile in `now`,
    /// one you can see before one that's minimised.
    /// `open` is every window that still exists, floating ones included: those keep their claim.
    public func handingOver(to now: Arrangement, open: Set<UInt32>, visible: Set<UInt32>) -> Arrangement {
        var result = self
        let mine = Set(orders.values.joined())
        var newcomers = now.orders.values.joined().filter { !mine.contains($0) }
            .sorted { (visible.contains($0) ? 0 : 1, $0) < (visible.contains($1) ? 0 : 1, $1) }
        for d in orders.keys.sorted() {
            for closed in orders[d] ?? [] where !open.contains(closed) {
                guard let app = apps[closed], let i = newcomers.firstIndex(where: { now.apps[$0] == app }) else { continue }
                result.replace(closed, with: newcomers.remove(at: i))
            }
        }
        return result
    }

    /// Windows that took another's place: one went out of sight and one of the same app appeared
    /// in exactly the same spot, in the same moment. Returns new → old.
    public static func successors(of gone: [(id: UInt32, pid: Int32, frame: Rect)],
                                  among appeared: [(id: UInt32, pid: Int32, frame: Rect)]) -> [UInt32: UInt32] {
        var result: [UInt32: UInt32] = [:]
        var free = gone
        for new in appeared {
            // The tab bar appearing with a second tab makes the window a little shorter or taller.
            guard let i = free.firstIndex(where: { $0.pid == new.pid && $0.frame.isClose(to: new.frame, tolerance: 40) }) else { continue }
            result[new.id] = free.remove(at: i).id
        }
        return result
    }

    /// This remembered arrangement, brought back over `now`: windows it knows return to their
    /// places, windows that closed meanwhile are forgotten, and windows opened since stay on the
    /// display and desktop they're on, after the others.
    /// `open` is every window that still exists, for the ones that have no tile right now
    /// (minimised, say). Left out, it's the windows in `now`.
    public func restored(over now: Arrangement, open: Set<UInt32>? = nil, displays: [String]) -> Arrangement {
        let open = open ?? Set(now.orders.values.joined())
        var result = now
        var placed = Set<UInt32>()
        result.workspaces = workspaces
        for d in displays {
            let back = (orders[d] ?? []).filter { open.contains($0) && placed.insert($0).inserted }
            result.orders[d] = back
            if !back.isEmpty, !back.contains(where: workspaces.knows) {
                // Saved by a Tiles that didn't note desktops: leave everyone on the one they're on.
                result.workspaces.show(now.workspaces.active(on: d), on: d)
                for id in back {
                    result.workspaces.adopt(id, on: d)
                    result.workspaces.move(id, to: now.workspaces.workspace(of: id, on: d))
                }
            }
            if let kind = layouts[d] { result.layouts[d] = kind }
            if let old = parameters[d] {
                // The split comes back; gaps and limits stay as Settings has them today.
                var p = now.parameters[d] ?? old
                p.masterRatio = old.masterRatio
                p.masterCount = old.masterCount
                result.parameters[d] = p
            }
        }
        result.workspaces.keep(only: placed)
        for d in displays {
            for id in now.orders[d] ?? [] where !placed.contains(id) {
                result.orders[d, default: []].append(id)
                result.workspaces.adopt(id, on: d)
                if !now.workspaces.isShown(id, on: d) {
                    result.workspaces.move(id, to: now.workspaces.workspace(of: id, on: d))
                }
            }
        }
        for d in displays {
            // Never come back to an empty desktop while the display's windows sit on another one.
            let ids = result.orders[d] ?? []
            if !ids.isEmpty, !ids.contains(where: { result.workspaces.isShown($0, on: d) }) {
                result.workspaces.show(result.workspaces.workspace(of: ids[0], on: d), on: d)
            }
        }
        result.workspaceLayouts.merge(workspaceLayouts) { $1 }
        result.scrollWidths.merge(scrollWidths) { $1 }
        result.scrollOffsets.merge(scrollOffsets) { $1 }
        // Pairs as remembered, plus pairs made since between windows this arrangement never knew.
        result.stackedOn = stackedOn.filter { open.contains($0.key) && open.contains($0.value) }
        result.nested = nested.filter { open.contains($0) }
        for (id, host) in now.stackedOn where !placed.contains(id) && !placed.contains(host) {
            result.stackedOn[id] = host
            if now.nested.contains(host) { result.nested.insert(host) }
        }
        return result
    }
}
