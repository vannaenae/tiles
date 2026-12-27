import Foundation

/// One window's place in a saved scene. Only the app is known, never the window's title.
public struct SceneSlot: Codable, Equatable {
    /// Bundle identifier.
    public var app: String
    /// The desktop it was on.
    public var workspace: Int?
    /// Its width in the Scrolling layout.
    public var width: Double?
    /// Position (in this display's slots) of the window whose tile it shares.
    public var sharesTileWith: Int?
    /// For the window others share a tile with: they sit side by side instead of as tabs.
    public var sideBySide: Bool?

    public init(app: String, workspace: Int? = nil, width: Double? = nil, sharesTileWith: Int? = nil, sideBySide: Bool? = nil) {
        self.app = app
        self.workspace = workspace
        self.width = width
        self.sharesTileWith = sharesTileWith
        self.sideBySide = sideBySide
    }
}

/// The saved arrangement of one display: its layout and which apps sit in
/// which tile. Stores app bundle identifiers only, never window titles.
public struct SceneDisplay: Codable, Equatable {
    public var layout: LayoutKind
    public var masterRatio: Double
    public var masterCount: Int
    /// Bundle identifiers in tiling order. An app appears once per window.
    public var apps: [String]
    /// The same windows with their desktops, widths and shared tiles.
    /// Optional like everything below, so files saved by older versions still load.
    public var slots: [SceneSlot]?
    /// The desktop the display was showing.
    public var workspace: Int?
    /// Desktop number → its layout.
    public var workspaceLayouts: [String: LayoutKind]?
    /// The display's name, to tell setups apart while it isn't connected.
    public var name: String?
    /// Whether it's the Mac's own screen. (Its name is translated, so it can't be recognised by that.)
    public var isBuiltIn: Bool?

    public init(layout: LayoutKind, masterRatio: Double, masterCount: Int, apps: [String], slots: [SceneSlot]? = nil,
                workspace: Int? = nil, workspaceLayouts: [String: LayoutKind]? = nil, name: String? = nil, isBuiltIn: Bool? = nil) {
        self.layout = layout
        self.masterRatio = masterRatio
        self.masterCount = masterCount
        self.apps = apps
        self.slots = slots
        self.workspace = workspace
        self.workspaceLayouts = workspaceLayouts
        self.name = name
        self.isBuiltIn = isBuiltIn
    }
}

/// The arrangement across a whole set of connected displays.
public struct Scene: Codable, Equatable {
    /// Keyed by stable display identifier (the display's UUID).
    public var displays: [String: SceneDisplay]
    public var savedAt: Date
    /// What the user calls this setup, e.g. "Desk". Nil until they name it.
    /// Optional, so scene files saved before names existed still load.
    public var name: String?
    /// Saved by hand: this is the view the user wants back, so autosave leaves it alone.
    public var isLocked: Bool?

    public init(displays: [String: SceneDisplay], savedAt: Date = Date(), name: String? = nil, isLocked: Bool? = nil) {
        self.displays = displays
        self.savedAt = savedAt
        self.name = name
        self.isLocked = isLocked
    }
}

/// All saved scenes, one per distinct combination of displays.
public struct SceneStore: Codable, Equatable {
    public var scenes: [String: Scene]

    public init(scenes: [String: Scene] = [:]) {
        self.scenes = scenes
    }

    /// One setup that can't be read (a layout from a newer Tiles, a typo) doesn't take the others with it.
    public init(from decoder: Decoder) throws {
        struct Lossy: Decodable {
            let scene: Scene?
            init(from decoder: Decoder) throws { scene = try? Scene(from: decoder) }
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        scenes = try container.decode([String: Lossy].self, forKey: .scenes).compactMapValues(\.scene)
    }

    private enum CodingKeys: String, CodingKey { case scenes }

    /// A key that identifies a set of displays regardless of arrangement order.
    public static func fingerprint(displayIDs: [String]) -> String {
        displayIDs.sorted().joined(separator: "|")
    }

    public func scene(for displayIDs: [String]) -> Scene? {
        scenes[SceneStore.fingerprint(displayIDs: displayIDs)]
    }

    /// Saves `scene` for this set of displays. An unnamed scene keeps the name
    /// already saved there, so autosave never wipes what the user typed.
    public mutating func save(_ scene: Scene, for displayIDs: [String]) {
        let key = SceneStore.fingerprint(displayIDs: displayIDs)
        var scene = scene
        scene.name = SceneStore.clean(scene.name) ?? scenes[key]?.name
        scene.isLocked = scene.isLocked ?? scenes[key]?.isLocked
        scenes[key] = scene
    }

    /// Saves as you work. Leaves a setup you saved yourself alone, and returns whether anything changed.
    public mutating func autosave(_ scene: Scene, for displayIDs: [String]) -> Bool {
        let old = self.scene(for: displayIDs)
        guard old?.isLocked != true, old?.displays != scene.displays else { return false }
        save(scene, for: displayIDs)
        return true
    }

    /// Locks a setup to how it's saved, or lets it follow along as you work again.
    public mutating func lock(_ key: String, _ on: Bool) {
        scenes[key]?.isLocked = on
    }

    /// Names or renames the scene stored under `key`. A blank name removes it.
    public mutating func rename(_ key: String, to name: String) {
        scenes[key]?.name = SceneStore.clean(name)
    }

    private static func clean(_ name: String?) -> String? {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func load(from url: URL) -> SceneStore {
        guard let data = try? Data(contentsOf: url) else { return SceneStore() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let store = try? decoder.decode(SceneStore.self, from: data)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let store, store.scenes.count == (json?["scenes"] as? [String: Any])?.count { return store }
        // All or part of it can't be read (damaged, or written by a newer Tiles). Keep a copy:
        // the next save would drop those setups for good.
        let aside = url.deletingPathExtension().appendingPathExtension("unreadable.json")
        if !FileManager.default.fileExists(atPath: aside.path) { try? data.write(to: aside) }
        if let store {
            try? store.write(to: url)
            return store
        }
        try? FileManager.default.removeItem(at: url)
        return SceneStore()
    }

    public func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// A window as the scene matcher sees it.
public struct SceneWindow<ID: Hashable>: Equatable {
    public var id: ID
    public var bundleID: String
    public var display: String

    public init(id: ID, bundleID: String, display: String) {
        self.id = id
        self.bundleID = bundleID
        self.display = display
    }
}

public enum SceneMatcher {
    /// Assigns current windows to displays and tile order according to `scene`.
    ///
    /// For each display, each saved app slot takes a matching window, preferring
    /// one already on that display. Windows the scene doesn't mention stay on
    /// their current display, after the restored ones.
    public static func assign<ID: Hashable>(
        scene: Scene,
        windows: [SceneWindow<ID>],
        displays: [String]
    ) -> [String: [ID]] {
        let (slots, taken) = match(scene: scene, windows: windows, displays: displays)
        var result: [String: [ID]] = [:]
        for d in displays { result[d] = (slots[d] ?? []).compactMap { $0 } }
        for w in windows where !taken.contains(w.id) {
            let target = result[w.display] != nil ? w.display : (displays.first ?? w.display)
            result[target, default: []].append(w.id)
        }
        return result
    }

    /// The window picked for each saved slot (nil when that app has no window left to give).
    private static func match<ID: Hashable>(
        scene: Scene, windows: [SceneWindow<ID>], displays: [String]
    ) -> (slots: [String: [ID?]], taken: Set<ID>) {
        var taken = Set<ID>()
        let ordered = displays.sorted()

        // slots[display][i] is the window picked for the i-th saved app.
        var slots: [String: [ID?]] = [:]
        for display in ordered {
            if let saved = scene.displays[display] {
                slots[display] = Array(repeating: nil, count: saved.apps.count)
            }
        }

        // Pass 1: windows already on the right display. Pass 2: anything left.
        for sameDisplayOnly in [true, false] {
            for display in ordered {
                guard let saved = scene.displays[display], var filled = slots[display] else { continue }
                for (i, app) in saved.apps.enumerated() where filled[i] == nil {
                    let pick = windows.first {
                        $0.bundleID == app && !taken.contains($0.id) && (!sameDisplayOnly || $0.display == display)
                    }
                    guard let pick else { continue }
                    taken.insert(pick.id)
                    filled[i] = pick.id
                }
                slots[display] = filled
            }
        }
        return (slots, taken)
    }

    /// `scene` as an arrangement of the windows open now. Hand it to `restored(over:displays:)`.
    public static func arrangement(scene: Scene, windows: [SceneWindow<UInt32>], displays: [String]) -> Arrangement {
        let (slots, _) = match(scene: scene, windows: windows, displays: displays)
        var result = Arrangement()
        for d in displays {
            guard let saved = scene.displays[d], let picked = slots[d] else { continue }
            result.orders[d] = picked.compactMap { $0 }
            result.layouts[d] = saved.layout
            result.parameters[d] = LayoutParameters(masterRatio: saved.masterRatio, masterCount: saved.masterCount)
            if let number = saved.workspace, Workspaces.numbers.contains(number) { result.workspaces.show(number, on: d) }
            for (number, kind) in saved.workspaceLayouts ?? [:] { result.workspaceLayouts["\(d)#\(number)"] = kind }
            guard let details = saved.slots, details.count == picked.count else { continue }
            for (slot, id) in zip(details, picked) {
                guard let id else { continue }
                result.workspaces.adopt(id, on: d)
                if let number = slot.workspace, Workspaces.numbers.contains(number) { result.workspaces.move(id, to: number) }
                if let width = slot.width { result.scrollWidths[id] = width }
                if let at = slot.sharesTileWith, picked.indices.contains(at), let host = picked[at], host != id {
                    result.stackedOn[id] = host
                    if details[at].sideBySide == true { result.nested.insert(host) }
                }
            }
        }
        return result
    }
}

extension Scene {
    /// What to save of `arrangement`. Windows missing from `apps` (already closed) are left out.
    public init(_ arrangement: Arrangement, displays: [(id: String, name: String, isBuiltIn: Bool)], apps: [UInt32: String],
                defaultLayout: LayoutKind, defaults: LayoutParameters) {
        var saved: [String: SceneDisplay] = [:]
        for display in displays {
            let d = display.id
            let ids = (arrangement.orders[d] ?? []).filter { apps[$0] != nil }
            let p = arrangement.parameters[d] ?? defaults
            let prefix = d + "#"
            let layouts = arrangement.workspaceLayouts.filter { $0.key.hasPrefix(prefix) }
                .map { (String($0.key.dropFirst(prefix.count)), $0.value) }
            saved[d] = SceneDisplay(
                layout: arrangement.layouts[d] ?? defaultLayout,
                masterRatio: p.masterRatio, masterCount: p.masterCount,
                apps: ids.map { apps[$0]! },
                slots: ids.map { id in
                    SceneSlot(app: apps[id]!, workspace: arrangement.workspaces.workspace(of: id, on: d),
                              width: arrangement.scrollWidths[id],
                              sharesTileWith: arrangement.stackedOn[id].flatMap { ids.firstIndex(of: $0) },
                              sideBySide: arrangement.nested.contains(id) ? true : nil)
                },
                workspace: arrangement.workspaces.active(on: d),
                workspaceLayouts: layouts.isEmpty ? nil : Dictionary(uniqueKeysWithValues: layouts),
                name: display.name, isBuiltIn: display.isBuiltIn)
        }
        self.init(displays: saved)
    }

    /// What to call this setup: the name you gave it, or one made from its displays.
    public var title: String {
        name ?? Scene.automaticName(displays.sorted { $0.key < $1.key }.map { ($0.value.name ?? "", $0.value.isBuiltIn ?? false) })
    }

    /// "Laptop only" for the Mac's own screen alone, "LG UltraFine" with the lid closed,
    /// "LG UltraFine + laptop" for both.
    public static func automaticName(_ displays: [(name: String, isBuiltIn: Bool)]) -> String {
        let others = displays.filter { !$0.isBuiltIn && !$0.name.isEmpty }.map(\.name).sorted()
        let builtIn = displays.contains(where: \.isBuiltIn)
        if others.isEmpty {
            return builtIn ? "Laptop only" : "\(displays.count) display\(displays.count == 1 ? "" : "s")"
        }
        return (others + (builtIn ? ["laptop"] : [])).joined(separator: " + ")
    }
}
