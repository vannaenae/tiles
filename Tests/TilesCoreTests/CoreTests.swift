import XCTest
@testable import TilesCore

final class GeometryTests: XCTestCase {
    // A 2x2 grid:  0 1
    //              2 3
    let grid = [
        Rect(x: 0, y: 0, width: 100, height: 100),
        Rect(x: 100, y: 0, width: 100, height: 100),
        Rect(x: 0, y: 100, width: 100, height: 100),
        Rect(x: 100, y: 100, width: 100, height: 100),
    ]

    func testNeighbors() {
        XCTAssertEqual(Geometry.neighbor(of: 0, in: grid, direction: .right), 1)
        XCTAssertEqual(Geometry.neighbor(of: 0, in: grid, direction: .down), 2)
        XCTAssertEqual(Geometry.neighbor(of: 3, in: grid, direction: .left), 2)
        XCTAssertEqual(Geometry.neighbor(of: 3, in: grid, direction: .up), 1)
        XCTAssertNil(Geometry.neighbor(of: 0, in: grid, direction: .left))
        XCTAssertNil(Geometry.neighbor(of: 0, in: grid, direction: .up))
    }

    func testNeighborFromTallMasterPrefersTopAlignedWindow() {
        let frames = [
            Rect(x: 0, y: 0, width: 100, height: 200),
            Rect(x: 100, y: 0, width: 100, height: 100),
            Rect(x: 100, y: 100, width: 100, height: 100),
        ]
        XCTAssertEqual(Geometry.neighbor(of: 0, in: frames, direction: .right), 1)
        XCTAssertEqual(Geometry.neighbor(of: 2, in: frames, direction: .left), 0)
    }

    func testSplitHelpers() {
        let r = Rect(x: 0, y: 0, width: 1000, height: 500)
        let (a, b) = r.splitColumns(ratio: 0.3, gap: 10)
        XCTAssertEqual(a.width + b.width + 10, 1000)
        XCTAssertEqual(b.maxX, 1000)
        let cols = r.columns(3, gap: 10)
        XCTAssertEqual(cols.last?.maxX, 1000)
        XCTAssertEqual(cols[1].minX - cols[0].maxX, 10)
    }
}

final class TilingOrderTests: XCTestCase {
    func testSyncRemovesGoneAndAppendsNew() {
        let r = TilingOrder.sync([1, 2, 3], present: [3, 1, 4], placement: .end, focused: nil)
        XCTAssertEqual(r, [1, 3, 4])
    }

    func testSyncMasterPlacement() {
        XCTAssertEqual(TilingOrder.sync([1, 2], present: [1, 2, 9], placement: .master, focused: nil), [9, 1, 2])
    }

    func testSyncAfterFocused() {
        XCTAssertEqual(TilingOrder.sync([1, 2, 3], present: [1, 2, 3, 9], placement: .afterFocused, focused: 1), [1, 9, 2, 3])
        XCTAssertEqual(TilingOrder.sync([1, 2], present: [1, 2, 9], placement: .afterFocused, focused: nil), [1, 2, 9])
    }

    func testPromote() {
        XCTAssertEqual(TilingOrder.promote([1, 2, 3], 3), [3, 1, 2])
        XCTAssertEqual(TilingOrder.promote([1, 2, 3], 1), [2, 1, 3])
    }

    func testSwapAndCycle() {
        XCTAssertEqual(TilingOrder.swap([1, 2, 3], 1, 3), [3, 2, 1])
        XCTAssertEqual(TilingOrder.cycle([1, 2, 3], from: 3, forward: true), 1)
        XCTAssertEqual(TilingOrder.cycle([1, 2, 3], from: 1, forward: false), 3)
        XCTAssertNil(TilingOrder.cycle([Int](), from: nil, forward: true))
    }
}

final class CommandTests: XCTestCase {
    func testEveryCommandNameRoundTrips() {
        for name in Command.allNames {
            let command = Command(name: name)
            XCTAssertNotNil(command, name)
            XCTAssertEqual(command?.name, name)
        }
        XCTAssertNil(Command(name: "launch-rockets"))
    }

    func testShortcutParsing() {
        let s = Shortcut("ctrl+alt+shift+left")
        XCTAssertEqual(s?.key, "left")
        XCTAssertEqual(s?.modifiers, [.control, .option, .shift])
        XCTAssertEqual(Shortcut("hyper+1")?.modifiers, [.control, .option, .shift, .command])
        XCTAssertEqual(Shortcut("Cmd + Return")?.key, "return")
        XCTAssertEqual(Shortcut("ctrl+alt++"), Shortcut("ctrl+alt+=")) // one key on the keyboard
        XCTAssertNil(Shortcut("left"))           // needs a modifier
        XCTAssertNil(Shortcut("ctrl+banana"))
        XCTAssertNil(Shortcut("super+h"))
    }
}

final class ConfigTests: XCTestCase {
    func testEmptyFileGivesDefaults() throws {
        let config = try Config.decode(Data("{}".utf8))
        XCTAssertEqual(config, Config.default)
    }

    func testThemeAndAppearance() throws {
        let config = try Config.decode(Data(#"{"theme": "purple", "appearance": "dark"}"#.utf8))
        XCTAssertEqual(config.theme, .purple)
        XCTAssertEqual(config.appearance, .dark)
        XCTAssertEqual(Config.default.iconPlacement, .menuBar)
        XCTAssertEqual(try Config.decode(Data(#"{"iconPlacement": "both"}"#.utf8)).iconPlacement, .both)
        XCTAssertEqual(Theme.allCases.count, 5)
        XCTAssertEqual(Set(Theme.allCases.map(\.hex)).count, 5)
    }

    func testPartialLayoutSection() throws {
        let config = try Config.decode(Data(#"{"layout": {"innerGap": 20}, "defaultLayout": "columns"}"#.utf8))
        XCTAssertEqual(config.layout.innerGap, 20)
        XCTAssertEqual(config.layout.outerGap, LayoutParameters.default.outerGap)
        XCTAssertEqual(config.defaultLayout, .columns)
    }

    func testRoundTrip() throws {
        var config = Config.default
        config.displays = ["LG": .centeredMaster]
        config.hotkeys = ["cmd+alt+x": "retile"]
        XCTAssertEqual(try Config.decode(config.encoded()), config)
    }

    func testDefaultHotkeysAreAllValid() {
        let (bindings, errors) = Config.default.resolvedHotkeys()
        XCTAssertEqual(errors, [])
        XCTAssertEqual(bindings.count, Config.defaultHotkeys.count)
    }

    func testHotkeyOverridesAndRemovals() {
        var config = Config.default
        config.hotkeys = ["ctrl+alt+h": "none", "cmd+shift+9": "layout-grid", "ctrl+alt+q": "nope"]
        let (bindings, errors) = config.resolvedHotkeys()
        XCTAssertFalse(bindings.contains { $0.shortcut == Shortcut("ctrl+alt+h") })
        XCTAssertTrue(bindings.contains { $0.shortcut == Shortcut("cmd+shift+9") && $0.command == .setLayout(.grid) })
        XCTAssertEqual(errors.count, 1)
    }

    func testBindReplacesShortcuts() {
        var config = Config.default
        config.bind(Shortcut("cmd+shift+k"), to: .focus(.left))
        XCTAssertEqual(config.shortcuts(for: .focus(.left)), [Shortcut("cmd+shift+k")!])

        // Taking another command's shortcut removes it from that command.
        config.bind(Shortcut("ctrl+alt+f"), to: .retile)
        XCTAssertEqual(config.shortcuts(for: .retile), [Shortcut("ctrl+alt+f")!])
        XCTAssertEqual(config.shortcuts(for: .toggleFloat), [])

        config.bind(nil, to: .retile)
        XCTAssertEqual(config.shortcuts(for: .retile), [])
        XCTAssertEqual(config.resolvedHotkeys().errors, [])
        XCTAssertEqual(try Config.decode(config.encoded()), config)
    }

    func testDisplayLayoutSelection() {
        var config = Config.default
        config.displays = ["LG": .columns, "LG UltraFine": .grid]
        XCTAssertEqual(config.layoutKind(forDisplayNamed: "LG UltraFine 5K", aspectRatio: 1.7), .grid)
        XCTAssertEqual(config.layoutKind(forDisplayNamed: "LG HDR 4K", aspectRatio: 1.7), .columns)
        XCTAssertEqual(config.layoutKind(forDisplayNamed: "Dell U3423WE", aspectRatio: 2.38), .centeredMaster)
        XCTAssertEqual(config.layoutKind(forDisplayNamed: "Built-in Retina Display", aspectRatio: 1.54), .dwindle)
    }

    func testEmptyRuleMatchesNothing() {
        // "Add Empty Rule" used to float every window until an app name was typed.
        var config = Config.default
        config.rules = [WindowRule(app: "", titleContains: "", float: true)]
        XCTAssertFalse(config.shouldFloat(bundleID: "com.apple.Safari", appName: "Safari", title: "Docs"))
    }

    func testPlacementRules() {
        var config = Config.default
        config.rules = [
            WindowRule(app: "Slack", display: "Built-in"),
            WindowRule(app: "com.apple.dt.Xcode", display: "LG", master: true),
        ]
        XCTAssertEqual(config.placement(bundleID: "com.tinyspeck.slackmacgap", appName: "Slack", title: nil).display, "Built-in")
        let xcode = config.placement(bundleID: "com.apple.dt.Xcode", appName: "Xcode", title: nil)
        XCTAssertEqual(xcode.display, "LG")
        XCTAssertTrue(xcode.master)
        XCTAssertNil(config.placement(bundleID: "x", appName: "Notes", title: nil).display)
        // A later, more specific rule can switch "main tile" back off.
        config.rules.append(WindowRule(app: "Xcode", titleContains: "Console", master: false))
        XCTAssertFalse(config.placement(bundleID: "com.apple.dt.Xcode", appName: "Xcode", title: "Console").master)
        XCTAssertTrue(config.placement(bundleID: "com.apple.dt.Xcode", appName: "Xcode", title: "Editor").master)
        // Placement rules don't float anything.
        XCTAssertFalse(config.shouldFloat(bundleID: "com.apple.dt.Xcode", appName: "Xcode", title: nil))
        XCTAssertEqual(try Config.decode(config.encoded()), config)
    }

    func testVersionComparison() {
        XCTAssertTrue(Version.isNewer("0.10.0", than: "0.9.2"))
        XCTAssertTrue(Version.isNewer("0.4.3", than: "0.4.2"))
        XCTAssertFalse(Version.isNewer("0.4.2", than: "0.4.2"))
        XCTAssertFalse(Version.isNewer("0.3.9", than: "0.4.0"))
    }

    func testFloatRules() {
        var config = Config.default
        config.rules = [
            WindowRule(app: "Safari", float: true),
            WindowRule(app: "com.apple.Safari", titleContains: "Main", float: false),
            WindowRule(titleContains: "Picture in Picture", float: true),
        ]
        XCTAssertTrue(config.shouldFloat(bundleID: "com.apple.Safari", appName: "Safari", title: "Docs"))
        XCTAssertFalse(config.shouldFloat(bundleID: "com.apple.Safari", appName: "Safari", title: "Main Window"))
        XCTAssertTrue(config.shouldFloat(bundleID: "x", appName: "X", title: "Picture in Picture"))
        XCTAssertFalse(config.shouldFloat(bundleID: "com.apple.Notes", appName: "Notes", title: "Notes"))
        XCTAssertTrue(Config.default.shouldFloat(bundleID: "com.apple.systempreferences", appName: "System Settings", title: nil))
    }
}

final class SceneTests: XCTestCase {
    func testFingerprintIgnoresOrder() {
        XCTAssertEqual(SceneStore.fingerprint(displayIDs: ["b", "a"]), SceneStore.fingerprint(displayIDs: ["a", "b"]))
    }

    func testAssignRestoresAppsToSavedDisplaysInOrder() {
        let scene = Scene(displays: [
            "laptop": SceneDisplay(layout: .dwindle, masterRatio: 0.5, masterCount: 1, apps: ["slack"]),
            "monitor": SceneDisplay(layout: .centeredMaster, masterRatio: 0.5, masterCount: 1, apps: ["code", "safari", "safari"]),
        ])
        let windows = [
            SceneWindow(id: 1, bundleID: "safari", display: "laptop"),
            SceneWindow(id: 2, bundleID: "slack", display: "laptop"),
            SceneWindow(id: 3, bundleID: "code", display: "laptop"),
            SceneWindow(id: 4, bundleID: "safari", display: "laptop"),
            SceneWindow(id: 5, bundleID: "music", display: "laptop"),
        ]
        let result = SceneMatcher.assign(scene: scene, windows: windows, displays: ["laptop", "monitor"])
        XCTAssertEqual(result["monitor"], [3, 1, 4])
        XCTAssertEqual(result["laptop"], [2, 5])
    }

    func testAssignPrefersWindowsAlreadyOnTheDisplay() {
        let scene = Scene(displays: [
            "a": SceneDisplay(layout: .dwindle, masterRatio: 0.5, masterCount: 1, apps: ["term"]),
            "b": SceneDisplay(layout: .dwindle, masterRatio: 0.5, masterCount: 1, apps: ["term"]),
        ])
        let windows = [
            SceneWindow(id: 10, bundleID: "term", display: "b"),
            SceneWindow(id: 11, bundleID: "term", display: "a"),
        ]
        let result = SceneMatcher.assign(scene: scene, windows: windows, displays: ["a", "b"])
        XCTAssertEqual(result["a"], [11])
        XCTAssertEqual(result["b"], [10])
    }

    func testStoreRoundTripsThroughDisk() throws {
        var store = SceneStore()
        let scene = Scene(displays: ["x": SceneDisplay(layout: .grid, masterRatio: 0.4, masterCount: 2, apps: ["a"])],
                          savedAt: Date(timeIntervalSince1970: 1_700_000_000))
        store.save(scene, for: ["x"])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("scenes.json")
        try store.write(to: url)
        XCTAssertEqual(SceneStore.load(from: url), store)
    }

    func testAutosaveKeepsTheNameTheUserGave() {
        var store = SceneStore()
        let display = SceneDisplay(layout: .dwindle, masterRatio: 0.5, masterCount: 1, apps: ["a"])
        store.save(Scene(displays: ["x": display], name: "  Desk "), for: ["x"])
        XCTAssertEqual(store.scene(for: ["x"])?.name, "Desk")
        store.save(Scene(displays: ["x": display]), for: ["x"])
        XCTAssertEqual(store.scene(for: ["x"])?.name, "Desk")
        store.save(Scene(displays: ["x": display], name: "Studio"), for: ["x"])
        XCTAssertEqual(store.scene(for: ["x"])?.name, "Studio")
    }

    func testRenameAndClearName() {
        var store = SceneStore()
        store.save(Scene(displays: [:]), for: ["x"])
        let key = SceneStore.fingerprint(displayIDs: ["x"])
        store.rename(key, to: "Home office")
        XCTAssertEqual(store.scenes[key]?.name, "Home office")
        store.rename(key, to: "   ")
        XCTAssertNil(store.scenes[key]?.name)
    }

    func testScenesSavedBeforeNamesStillLoad() throws {
        let json = #"{"scenes":{"x":{"displays":{},"savedAt":"2024-01-01T00:00:00Z"}}}"#
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try Data(json.utf8).write(to: url)
        let store = SceneStore.load(from: url)
        XCTAssertNotNil(store.scenes["x"])
        XCTAssertNil(store.scenes["x"]?.name)
    }
}

final class WorkspaceTests: XCTestCase {
    func testNewWindowsJoinTheShowingWorkspace() {
        var w = Workspaces()
        w.adopt(1, on: "A")
        w.show(2, on: "A")
        w.adopt(2, on: "A")
        XCTAssertFalse(w.isShown(1, on: "A"))
        XCTAssertTrue(w.isShown(2, on: "A"))
        XCTAssertEqual(w.occupied(by: [1, 2], on: "A"), [1, 2])
        // Displays switch independently.
        XCTAssertEqual(w.active(on: "B"), 1)
    }

    func testMoveAndForget() {
        var w = Workspaces()
        w.adopt(7, on: "A")
        w.move(7, to: 3)
        XCTAssertEqual(w.workspace(of: 7, on: "A"), 3)
        w.keep(only: [])
        XCTAssertEqual(w.workspace(of: 7, on: "A"), 1)
    }

    func testWindowFromAnUnpluggedDisplayStaysVisible() {
        // A window on the LG's workspace 2; the laptop shows workspace 1. Unplug the LG:
        // the window lands on the laptop and must be on the workspace the laptop shows.
        var w = Workspaces()
        w.show(2, on: "LG")
        w.adopt(9, on: "LG")
        XCTAssertEqual(w.workspace(of: 9, on: "LG"), 2)
        w.adopt(9, on: "laptop")
        XCTAssertTrue(w.isShown(9, on: "laptop"))
        // Staying on the same display keeps an explicit choice.
        w.move(9, to: 3)
        w.adopt(9, on: "laptop")
        XCTAssertEqual(w.workspace(of: 9, on: "laptop"), 3)
    }

    func testWorkspaceCommandsRoundTrip() {
        XCTAssertEqual(Command(name: "workspace-3"), .workspace(3))
        XCTAssertEqual(Command(name: "move-to-workspace-9"), .moveToWorkspace(9))
        XCTAssertNil(Command(name: "workspace-10"))
        XCTAssertEqual(Config.default.shortcuts(for: .workspace(2)).map(\.description), ["⌃⌥2"])
        XCTAssertEqual(Config.default.shortcuts(for: .moveToWorkspace(2)).map(\.description), ["⌃⌥⇧2"])
        XCTAssertEqual(Config.default.shortcuts(for: .showShortcuts).map(\.description), ["⌃⌥/"])
        XCTAssertEqual(Command(name: "show-shortcuts"), .showShortcuts)
    }
}

final class LifecycleTests: XCTestCase {
    func testAppPhaseTransitions() {
        // Every (phase, trusted) pair: where it goes and what the app must do.
        let table: [(AppPhase, Bool, AppPhase, AppPhase.Effect)] = [
            (.launching, false, .needsPermission, .none),
            (.launching, true, .running, .start),
            (.needsPermission, false, .needsPermission, .none),
            (.needsPermission, true, .running, .start),
            (.running, true, .running, .none),
            (.running, false, .permissionLost, .pause),
            (.permissionLost, false, .permissionLost, .none),
            (.permissionLost, true, .running, .resume), // switched back on: resumes, never starts twice
        ]
        XCTAssertEqual(table.count, AppPhase.allCases.count * 2)
        for (from, trusted, to, effect) in table {
            let result = from.next(trusted: trusted)
            XCTAssertEqual(result.phase, to, "\(from) trusted=\(trusted)")
            XCTAssertEqual(result.effect, effect, "\(from) trusted=\(trusted)")
        }
        XCTAssertFalse(AppPhase.needsPermission.hasStarted)
        XCTAssertTrue(AppPhase.permissionLost.hasStarted)
    }

    func testUpdatePhaseNeverInterruptsADownload() {
        XCTAssertFalse(UpdatePhase.checking.canCheck)
        XCTAssertFalse(UpdatePhase.downloading(version: "1.0").canCheck)
        XCTAssertFalse(UpdatePhase.installing(version: "1.0").canCheck)
        XCTAssertTrue(UpdatePhase.failed(version: "1.0").canCheck)
        // Install is offered when available, and again after a failure; never mid-download.
        XCTAssertEqual(UpdatePhase.available(version: "1.0").installable, "1.0")
        XCTAssertEqual(UpdatePhase.failed(version: "1.0").installable, "1.0")
        XCTAssertNil(UpdatePhase.downloading(version: "1.0").installable)
        XCTAssertNil(UpdatePhase.upToDate.installable)
    }

    func testUpdateCheckResult() {
        XCTAssertEqual(UpdatePhase.checked(latest: "0.10.0", current: "0.9.2"), .available(version: "0.10.0"))
        XCTAssertEqual(UpdatePhase.checked(latest: "0.6.0", current: "0.6.0"), .upToDate)
        XCTAssertEqual(UpdatePhase.checked(latest: nil, current: "0.6.0"), .offline)
        XCTAssertEqual(UpdatePhase.checked(latest: nil, current: "0.6.0", known: "0.7.0"), .available(version: "0.7.0"))
        XCTAssertEqual(UpdatePhase.checked(latest: "v0.7.0", current: "0.6.0"), .upToDate) // a tag typed as "vv0.7.0"
    }

    func testStatusSnapshotExplainsProblemsAndRoundTrips() throws {
        func snapshot(_ phase: AppPhase, enabled: Bool = true, error: String? = nil) -> StatusSnapshot {
            StatusSnapshot(version: "0.7.0", pid: 42, phase: phase, tilingEnabled: enabled, update: .upToDate,
                           configError: error, displays: [.init(name: "LG", layout: .dwindle, workspace: 2, workspaces: [1, 2], windows: 3)])
        }
        XCTAssertNil(snapshot(.running).problem)
        XCTAssertTrue(snapshot(.needsPermission).problem?.contains("Accessibility") == true)
        XCTAssertTrue(snapshot(.permissionLost).problem?.contains("Accessibility") == true)
        XCTAssertTrue(snapshot(.running, enabled: false).problem?.contains("⌃⌥T") == true)
        XCTAssertTrue(snapshot(.running, error: "Invalid JSON").problem?.contains("Invalid JSON") == true)

        let original = snapshot(.running)
        let decoded = try JSONDecoder().decode(StatusSnapshot.self, from: original.encoded())
        XCTAssertEqual(decoded, original)
        let text = String(decoding: try original.encoded(), as: UTF8.self)
        XCTAssertTrue(text.contains("\"phase\" : \"running\""))
    }
}

final class FloatOverrideTests: XCTestCase {
    func testOverrideBeatsTheRules() {
        XCTAssertTrue(FloatOverride.floats(.float, ruleSaysFloat: false))
        XCTAssertFalse(FloatOverride.floats(.tile, ruleSaysFloat: true))
        XCTAssertTrue(FloatOverride.floats(nil, ruleSaysFloat: true))
        XCTAssertFalse(FloatOverride.floats(nil, ruleSaysFloat: false))
    }

    func testToggleAlwaysFlipsTheOutcome() {
        for tiled in [true, false] {
            for rule in [true, false] {
                let next = FloatOverride.toggled(isTiled: tiled, ruleSaysFloat: rule)
                XCTAssertEqual(FloatOverride.floats(next, ruleSaysFloat: rule), tiled, "tiled=\(tiled) rule=\(rule)")
            }
        }
        XCTAssertNil(FloatOverride.toggled(isTiled: false, ruleSaysFloat: false)) // back to following the rules
    }
}

final class SnapAndSearchTests: XCTestCase {
    let screen = Rect(x: 0, y: 0, width: 1440, height: 900)
    let noGaps = LayoutParameters(innerGap: 0, outerGap: 0, masterRatio: 0.5, masterCount: 1)

    func testSnapZones() {
        XCTAssertEqual(SnapZone.zone(atX: 2, y: 450, screen: screen), .left)
        XCTAssertEqual(SnapZone.zone(atX: 1438, y: 450, screen: screen), .right)
        XCTAssertEqual(SnapZone.zone(atX: 700, y: 3, screen: screen), .full)
        XCTAssertEqual(SnapZone.zone(atX: 2, y: 40, screen: screen), .topLeft)
        XCTAssertEqual(SnapZone.zone(atX: 60, y: 2, screen: screen), .topLeft)
        XCTAssertEqual(SnapZone.zone(atX: 1438, y: 880, screen: screen), .bottomRight)
        XCTAssertNil(SnapZone.zone(atX: 700, y: 450, screen: screen))
        XCTAssertNil(SnapZone.zone(atX: 700, y: 898, screen: screen)) // bottom middle is the Dock's
        // Another display on the right: the pointer passes through that edge.
        XCTAssertNil(SnapZone.zone(atX: 1438, y: 450, screen: screen, skipRight: true))
    }

    func testSnapFramesTileTheScreen() {
        XCTAssertEqual(SnapZone.left.frame(in: screen, parameters: noGaps), Rect(x: 0, y: 0, width: 720, height: 900))
        XCTAssertEqual(SnapZone.right.frame(in: screen, parameters: noGaps), Rect(x: 720, y: 0, width: 720, height: 900))
        XCTAssertEqual(SnapZone.full.frame(in: screen, parameters: noGaps), screen)
        XCTAssertEqual(SnapZone.bottomRight.frame(in: screen, parameters: noGaps), Rect(x: 720, y: 450, width: 720, height: 450))
    }

    func testWindowSearch() {
        let items = [
            WindowSearch.Item(id: 1, app: "Safari", title: "Slack pricing"),
            WindowSearch.Item(id: 2, app: "Slack", title: "general"),
            WindowSearch.Item(id: 3, app: "Notes", title: "Shopping"),
        ]
        XCTAssertEqual(WindowSearch.rank("sla", in: items).map(\.id), [2, 1]) // the app beats a title mention
        XCTAssertEqual(WindowSearch.rank("saf pric", in: items).map(\.id), [1])
        XCTAssertEqual(WindowSearch.rank("", in: items).map(\.id), [1, 2, 3])
        XCTAssertEqual(WindowSearch.rank("zzz", in: items), [])
    }

    func testQuieterDefaultsAndMigration() throws {
        XCTAssertEqual(Config.default.outlineColor, "") // no outline unless you ask for one
        // A file from an older Tiles has no version: the outline is switched off once.
        let old = Data(##"{"enabled": true, "outlineColor": "#E8643C", "theme": "pink"}"##.utf8)
        XCTAssertEqual(Config.fileVersion(old), 1)
        let migrated = try Config.decode(old).migrated(from: 1)
        XCTAssertEqual(migrated.outlineColor, "")
        XCTAssertEqual(migrated.theme, .pink)
        // Once migrated, turning the outline back on sticks.
        var again = migrated
        again.outlineColor = "#3478F6"
        let data = try again.encoded()
        XCTAssertEqual(Config.fileVersion(data), Config.currentVersion)
        XCTAssertEqual(try Config.decode(data).outlineColor, "#3478F6")
    }

    func testWorkspaceNamesAndModes() throws {
        let config = try Config.decode(Data(#"{"mode": "snap", "workspaceNames": {"2": "Music"}, "workspaceLayouts": {"2": "columns"}}"#.utf8))
        XCTAssertEqual(config.mode, .snap)
        XCTAssertEqual(config.workspaceName(2), "Music")
        XCTAssertEqual(config.workspaceName(3), "Desktop 3")
        XCTAssertEqual(config.workspaceLayouts["2"], .columns)
        XCTAssertEqual(Config.default.mode, .automatic)
        XCTAssertEqual(Config.default.shortcuts(for: .findWindow).map(\.description), ["⌃⌥G"])
    }
}

final class TabStripTests: XCTestCase {
    let tile = Rect(x: 0, y: 0, width: 400, height: 300)
    let other = Rect(x: 410, y: 0, width: 400, height: 300)

    func testWindowsSharingATileMakeRoomForAStrip() {
        let result = TabStrips.carve([tile, other, tile], height: 28)
        XCTAssertEqual(result.strips, [TabStrips.Strip(frame: Rect(x: 0, y: 0, width: 400, height: 28), members: [0, 2])])
        XCTAssertEqual(result.frames[0], Rect(x: 0, y: 28, width: 400, height: 272))
        XCTAssertEqual(result.frames[2], result.frames[0])
        XCTAssertEqual(result.frames[1], other, "a window alone on its tile is untouched")
    }

    func testNoStripWhenNothingIsShared() {
        let result = TabStrips.carve([tile, other], height: 28)
        XCTAssertEqual(result.frames, [tile, other])
        XCTAssertTrue(result.strips.isEmpty)
    }

    func testNoStripWhenTurnedOffOrTheTileIsTooShort() {
        XCTAssertTrue(TabStrips.carve([tile, tile], height: 0).strips.isEmpty)
        let short = Rect(x: 0, y: 0, width: 400, height: 80)
        let result = TabStrips.carve([short, short], height: 28)
        XCTAssertTrue(result.strips.isEmpty)
        XCTAssertEqual(result.frames, [short, short])
    }
}

final class NestingTests: XCTestCase {
    func testSplitsAlongTheLongerSide() {
        let wide = Nesting.frames(count: 2, in: Rect(x: 0, y: 0, width: 810, height: 300), gap: 10)
        XCTAssertEqual(wide, [Rect(x: 0, y: 0, width: 400, height: 300), Rect(x: 410, y: 0, width: 400, height: 300)])
        let tall = Nesting.frames(count: 2, in: Rect(x: 0, y: 0, width: 300, height: 810), gap: 10)
        XCTAssertEqual(tall, [Rect(x: 0, y: 0, width: 300, height: 400), Rect(x: 0, y: 410, width: 300, height: 400)])
    }

    func testOneWindowKeepsTheTileAndNoneGetsNothing() {
        let tile = Rect(x: 5, y: 5, width: 100, height: 100)
        XCTAssertEqual(Nesting.frames(count: 1, in: tile, gap: 10), [tile])
        XCTAssertTrue(Nesting.frames(count: 0, in: tile, gap: 10).isEmpty)
    }
}

final class ZoomTests: XCTestCase {
    func testLevelsStepInAndOutAndStopAtTheEnds() {
        // (from, zooming in) → to
        let table: [(ZoomLevel, Bool, ZoomLevel)] = [
            (.overview, true, .tiles), (.tiles, true, .focus), (.focus, true, .focus),
            (.focus, false, .tiles), (.tiles, false, .overview), (.overview, false, .overview),
        ]
        for (from, zoomingIn, to) in table {
            XCTAssertEqual(from.stepped(zoomingIn: zoomingIn), to, "\(from) in:\(zoomingIn)")
        }
    }

    func testOnePinchIsOneStep() {
        var pinch = PinchGesture()
        XCTAssertNil(pinch.feed(magnification: 0.1, at: 0))
        XCTAssertEqual(pinch.feed(magnification: 0.1, at: 0.02), .zoomIn)
        XCTAssertNil(pinch.feed(magnification: 0.5, at: 0.04), "the rest of the same gesture does nothing")
        XCTAssertNil(pinch.feed(magnification: 0.5, at: 0.2))
    }

    func testANewGestureStartsAfterAPause() {
        var pinch = PinchGesture()
        XCTAssertEqual(pinch.feed(magnification: 0.3, at: 0), .zoomIn)
        XCTAssertEqual(pinch.feed(magnification: -0.3, at: 1), .zoomOut)
        // A small wobble that stops doesn't carry over into the next gesture.
        XCTAssertNil(pinch.feed(magnification: 0.1, at: 2))
        XCTAssertNil(pinch.feed(magnification: 0.1, at: 3))
    }

    func testNewSettingsDefaultOnAndOldFilesStillLoad() throws {
        let old = try Config.decode(Data(#"{"animateWindows": true}"#.utf8))
        XCTAssertTrue(old.stackTabs)
        XCTAssertTrue(old.pinchToZoom)
        let off = try Config.decode(Data(#"{"stackTabs": false, "pinchToZoom": false}"#.utf8))
        XCTAssertFalse(off.stackTabs)
        XCTAssertFalse(off.pinchToZoom)
        XCTAssertEqual(Config.default.shortcuts(for: .zoomOut).map(\.description), ["⌃⌥O"])
    }
}
