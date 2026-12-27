import XCTest
@testable import TilesCore

/// Unplugging and plugging back in: every window goes back to its own place.
final class ArrangementTests: XCTestCase {
    private let desk = ["LG", "laptop"]

    /// Desk: Safari 1 and Safari 2 (in that order) and Notes on the LG, Mail on the laptop,
    /// Music out of sight on the LG's desktop 2, Notes tabbed onto Safari 1.
    private func deskArrangement() -> Arrangement {
        var a = Arrangement(
            orders: ["LG": [11, 12, 13, 15], "laptop": [14]],
            layouts: ["LG": .centeredMaster, "laptop": .dwindle],
            parameters: ["LG": LayoutParameters(innerGap: 8, masterRatio: 0.7, masterCount: 2)],
            stackedOn: [13: 11], scrollWidths: [12: 0.66])
        for id: UInt32 in [11, 12, 13, 15] { a.workspaces.adopt(id, on: "LG") }
        a.workspaces.adopt(14, on: "laptop")
        a.workspaces.move(15, to: 2)
        return a
    }

    func testReplugPutsEveryWindowBackEvenTwoOfTheSameApp() {
        let desk = deskArrangement()
        // On the laptop everything piled up in another order, the split changed, the tabs came
        // apart, 12 closed and 20 opened.
        var away = Arrangement(orders: ["laptop": [20, 14, 13, 11, 15]], layouts: ["laptop": .columns])
        for id: UInt32 in [20, 14, 13, 11, 15] { away.workspaces.adopt(id, on: "laptop") }

        let back = desk.restored(over: away, displays: self.desk)
        XCTAssertEqual(back.orders, ["LG": [11, 13, 15], "laptop": [14, 20]])
        XCTAssertEqual(back.layouts, ["LG": .centeredMaster, "laptop": .dwindle])
        XCTAssertEqual(back.parameters["LG"]?.masterRatio, 0.7)
        XCTAssertEqual(back.stackedOn, [13: 11])
        XCTAssertEqual(back.workspaces.workspace(of: 15, on: "LG"), 2, "Music goes back to desktop 2")
        XCTAssertTrue(back.workspaces.isShown(11, on: "LG"))
        XCTAssertTrue(back.workspaces.isShown(20, on: "laptop"), "a window opened on the go stays in sight")
    }

    func testRoundTripsForever() {
        let desk = deskArrangement()
        var away = Arrangement(orders: ["laptop": [14, 11, 12, 13, 15]])
        for id: UInt32 in [14, 11, 12, 13, 15] { away.workspaces.adopt(id, on: "laptop") }
        var current = desk
        for _ in 0..<5 {
            let gone = away.restored(over: current, displays: ["laptop"])
            XCTAssertEqual(gone.orders["laptop"], away.orders["laptop"])
            current = desk.restored(over: gone, displays: self.desk)
            XCTAssertEqual(current.orders["LG"], desk.orders["LG"])
            XCTAssertEqual(current.orders["laptop"], desk.orders["laptop"])
        }
    }

    func testReopenedAppsTakeTheirOldPlace() {
        var desk = deskArrangement()
        desk.apps = [11: "Safari", 12: "Safari", 13: "Notes", 14: "Mail", 15: "Music"]
        // On the go: Safari 1 and Music quit and came back, and Slack opened for the first time.
        let open: [UInt32: String] = [12: "Safari", 13: "Notes", 14: "Mail", 21: "Safari", 22: "Music", 23: "Slack"]
        var away = Arrangement(orders: ["laptop": [14, 12, 13, 23, 22, 21]], apps: open)
        for id in open.keys { away.workspaces.adopt(id, on: "laptop") }

        let back = desk.handingOver(to: away, open: Set(open.keys), visible: Set(open.keys)).restored(over: away, displays: self.desk)
        XCTAssertEqual(back.orders, ["LG": [21, 12, 13, 22], "laptop": [14, 23]])
        XCTAssertEqual(back.stackedOn, [13: 21], "Notes is a tab of the new Safari window")
        XCTAssertEqual(back.workspaces.workspace(of: 22, on: "LG"), 2, "Music is on desktop 2 again")
        XCTAssertEqual(back.scrollWidths[12], 0.66)
    }

    func testOnlyClosedWindowsHandOverTheirPlace() {
        var desk = deskArrangement()
        desk.apps = [11: "Safari", 12: "Safari", 13: "Notes", 14: "Mail", 15: "Music"]
        // A third Safari window is just a new window; and nobody inherits from an app that's gone for good.
        let open: [UInt32: String] = [11: "Safari", 12: "Safari", 13: "Notes", 14: "Mail", 30: "Safari"]
        let now = Arrangement(orders: ["laptop": [11, 12, 13, 14, 30]], apps: open)
        XCTAssertEqual(desk.handingOver(to: now, open: Set(open.keys), visible: Set(open.keys)), desk)
    }

    func testAFloatingWindowKeepsItsClaimAndMinimisedOnesWait() {
        let saved = Arrangement(orders: ["A": [1, 2]], apps: [1: "Safari", 2: "Mail"])
        // Safari 1 floats, so it has no tile, but it isn't gone. Mail 2 is; Mail 3 is minimised, Mail 4 in view.
        let now = Arrangement(orders: ["A": [3, 4, 5]], apps: [3: "Mail", 4: "Mail", 5: "Safari"])
        let after = saved.handingOver(to: now, open: [1, 3, 4, 5], visible: [4, 5])
        XCTAssertEqual(after.orders, ["A": [1, 4]])
    }

    func testAnArrivalStaysOnTheDesktopYouSwitchedTo() {
        var saved = Arrangement(orders: ["A": [1]])
        saved.workspaces.adopt(1, on: "A")
        var now = saved
        now.workspaces.show(2, on: "A")
        now.orders = ["A": [1, 9]]
        now.workspaces.adopt(9, on: "A")
        // What Tiles does for a display where you changed desktop since: the saved view shows that one.
        saved.workspaces.show(2, on: "A")
        let back = saved.restored(over: now, displays: ["A"])
        XCTAssertEqual(back.workspaces.workspace(of: 9, on: "A"), 2)
        XCTAssertTrue(back.workspaces.isShown(9, on: "A"))
        XCTAssertEqual(back.workspaces.workspace(of: 1, on: "A"), 1)
    }

    func testGapsStayAsSettingsHasThemNow() {
        let old = Arrangement(orders: ["A": [1]], parameters: ["A": LayoutParameters(innerGap: 8, masterRatio: 0.7)])
        let now = Arrangement(orders: ["A": [1]], parameters: ["A": LayoutParameters(innerGap: 24, masterRatio: 0.5)])
        let p = old.restored(over: now, displays: ["A"]).parameters["A"]
        XCTAssertEqual(p?.innerGap, 24)
        XCTAssertEqual(p?.masterRatio, 0.7)
    }

    func testNeverComesBackToAnEmptyDesktop() {
        // The LG showed desktop 3, but everything on it was closed on the train.
        var old = Arrangement(orders: ["LG": [1, 2]])
        old.workspaces.adopt(1, on: "LG")
        old.workspaces.show(3, on: "LG")
        old.workspaces.adopt(2, on: "LG")
        let back = old.restored(over: Arrangement(orders: ["laptop": [1]]), displays: ["LG"])
        XCTAssertEqual(back.workspaces.active(on: "LG"), 1)
        XCTAssertTrue(back.workspaces.isShown(1, on: "LG"))
    }

    func testNoWindowIsEverLostOrDoubled() {
        let desk = deskArrangement()
        for open in [[], [14], [11, 12], [99, 98], [11, 12, 13, 14, 15, 16]] as [[UInt32]] {
            let now = Arrangement(orders: ["laptop": open])
            let back = desk.restored(over: now, displays: self.desk)
            XCTAssertEqual(back.orders.values.joined().sorted(), open.sorted())
        }
    }

    func testMinimisedWindowsKeepTheirPlace() {
        // 12 is minimised while the monitor is unplugged, so it has no tile on the laptop.
        let now = Arrangement(orders: ["laptop": [11, 14]])
        let back = deskArrangement().restored(over: now, open: [11, 12, 14], displays: desk)
        XCTAssertEqual(back.orders["LG"], [11, 12])
    }

    func testAWindowOpenedOnAnotherDesktopStaysThere() {
        var now = Arrangement(orders: ["laptop": [14, 20]])
        now.workspaces.adopt(14, on: "laptop")
        now.workspaces.adopt(20, on: "laptop")
        now.workspaces.move(20, to: 4)
        let back = deskArrangement().restored(over: now, displays: desk)
        XCTAssertEqual(back.workspaces.workspace(of: 20, on: "laptop"), 4)
    }

    func testNoWindowIsLeftWhereYouCannotReachIt() {
        let laptop = Rect(x: 0, y: 25, width: 1512, height: 920)
        let fine = Rect(x: 1200, y: 100, width: 800, height: 600)
        XCTAssertEqual(Geometry.reachable(fine, on: [laptop]), fine, "partly off screen but its title bar shows")
        // On the monitor that was unplugged; parked in the corner; taller and wider than the laptop.
        for lost in [Rect(x: 3000, y: -400, width: 900, height: 700), Rect(x: 1511, y: 944, width: 900, height: 700),
                     Rect(x: -5000, y: 5000, width: 3000, height: 2000)] {
            let back = Geometry.reachable(lost, on: [laptop])
            XCTAssertEqual(laptop.intersection(back), back, "\(lost) → \(back)")
            XCTAssertGreaterThan(back.width, 100)
        }
        XCTAssertEqual(Geometry.reachable(fine, on: []), fine)
    }

    func testTabsMadeOnTheGoSurvive() {
        let now = Arrangement(orders: ["laptop": [20, 21, 14]], stackedOn: [21: 20], nested: [20])
        let back = deskArrangement().restored(over: now, displays: desk)
        XCTAssertEqual(back.stackedOn, [21: 20])
        XCTAssertEqual(back.nested, [20])
    }

    // MARK: - On disk

    func testSceneRemembersDesktopsTabsAndWidths() throws {
        var a = deskArrangement()
        a.nested = [11]
        a.workspaces.show(1, on: "LG")
        a.workspaceLayouts = ["LG#2": .grid, "other#2": .rows]
        let apps: [UInt32: String] = [11: "safari", 12: "safari", 13: "notes", 14: "mail", 15: "music"]
        let scene = Scene(a, displays: [("LG", "LG UltraFine", false), ("laptop", "Pantalla integrada", true)],
                          apps: apps, defaultLayout: .dwindle, defaults: .default)
        XCTAssertEqual(scene.displays["LG"]?.apps, ["safari", "safari", "notes", "music"])
        XCTAssertEqual(scene.displays["LG"]?.workspaceLayouts, ["2": .grid])

        // Written, read back after a restart, and matched to new windows by app.
        let data = try JSONEncoder().encode(scene)
        let loaded = try JSONDecoder().decode(Scene.self, from: data)
        let windows = [(101, "music", "laptop"), (102, "safari", "LG"), (103, "notes", "laptop"), (104, "safari", "LG"), (105, "mail", "LG")]
            .map { SceneWindow(id: UInt32($0.0), bundleID: $0.1, display: $0.2) }
        let back = SceneMatcher.arrangement(scene: loaded, windows: windows, displays: desk)
        XCTAssertEqual(back.orders, ["LG": [102, 104, 103, 101], "laptop": [105]])
        XCTAssertEqual(back.stackedOn, [103: 102])
        XCTAssertEqual(back.nested, [102])
        XCTAssertEqual(back.scrollWidths, [104: 0.66])
        XCTAssertEqual(back.workspaces.workspace(of: 101, on: "LG"), 2)
        XCTAssertEqual(back.workspaceLayouts, ["LG#2": .grid])
        XCTAssertEqual(back.parameters["LG"]?.masterCount, 2)
    }

    func testSceneFileFromAnOlderVersionStillLoads() throws {
        let json = #"{"displays":{"LG":{"apps":["a","b"],"layout":"grid","masterCount":1,"masterRatio":0.5}},"savedAt":"2026-11-01T10:00:00Z"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let scene = try decoder.decode(Scene.self, from: Data(json.utf8))
        let back = SceneMatcher.arrangement(scene: scene, windows: [SceneWindow(id: 1, bundleID: "b", display: "LG")], displays: ["LG"])
        XCTAssertEqual(back.orders, ["LG": [1]])
        XCTAssertEqual(back.layouts, ["LG": .grid])
    }

    func testUnreadableSceneFileIsPutAsideNotReplaced() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("scenes.json")
        try Data("{ not json".utf8).write(to: url)
        XCTAssertEqual(SceneStore.load(from: url), SceneStore())
        let aside = dir.appendingPathComponent("scenes.unreadable.json")
        XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), "{ not json")
    }

    func testAutomaticSetupNames() {
        // The Mac's own screen has a translated name, so it's told apart by what it is.
        XCTAssertEqual(Scene.automaticName([("Pantalla integrada", true)]), "Laptop only")
        XCTAssertEqual(Scene.automaticName([("LG UltraFine", false)]), "LG UltraFine")
        XCTAssertEqual(Scene.automaticName([("Pantalla integrada", true), ("LG UltraFine", false)]), "LG UltraFine + laptop")
        XCTAssertEqual(Scene.automaticName([("", false), ("", false)]), "2 displays")
    }

    func testASetupYouSavedYourselfIsNotOverwritten() {
        func scene(_ apps: [String]) -> Scene {
            Scene(displays: ["LG": SceneDisplay(layout: .grid, masterRatio: 0.5, masterCount: 1, apps: apps)])
        }
        var store = SceneStore()
        XCTAssertTrue(store.autosave(scene(["a", "b"]), for: ["LG"]))
        XCTAssertFalse(store.autosave(scene(["a", "b"]), for: ["LG"]), "nothing changed, nothing to write")
        var mine = scene(["b", "a"])
        mine.isLocked = true
        store.save(mine, for: ["LG"])
        XCTAssertFalse(store.autosave(scene(["c"]), for: ["LG"]))
        XCTAssertEqual(store.scene(for: ["LG"])?.displays["LG"]?.apps, ["b", "a"])
        store.lock("LG", false)
        XCTAssertTrue(store.autosave(scene(["c"]), for: ["LG"]))
    }

    func testOneBadSetupDoesNotTakeTheOthersWithIt() throws {
        let good = #"{"displays":{"LG":{"apps":["a"],"layout":"grid","masterCount":1,"masterRatio":0.5}},"savedAt":"2026-11-01T10:00:00Z","name":"Desk"}"#
        let bad = good.replacingOccurrences(of: "grid", with: "spiral-from-the-future")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"scenes":{"LG":\#(good),"other":\#(bad)}}"#.utf8).write(to: url)
        let store = SceneStore.load(from: url)
        XCTAssertEqual(store.scenes.keys.sorted(), ["LG"])
        XCTAssertEqual(store.scenes["LG"]?.title, "Desk")
        let aside = url.deletingPathExtension().appendingPathExtension("unreadable.json")
        defer { try? FileManager.default.removeItem(at: aside) }
        XCTAssertTrue(try String(contentsOf: aside, encoding: .utf8).contains("spiral"), "the one it couldn't read is kept")
    }

    func testASetupSavedByAnOlderTilesLeavesDesktopsAlone() {
        // No desktops noted in it: windows stay on the desktop they're on instead of all landing on 1.
        let scene = Scene(displays: ["LG": SceneDisplay(layout: .columns, masterRatio: 0.5, masterCount: 1, apps: ["b", "a"])])
        var now = Arrangement(orders: ["LG": [1, 2]])
        now.workspaces.adopt(1, on: "LG")
        now.workspaces.adopt(2, on: "LG")
        now.workspaces.move(1, to: 3)
        now.workspaces.show(3, on: "LG")
        let windows = [SceneWindow(id: UInt32(1), bundleID: "a", display: "LG"), SceneWindow(id: UInt32(2), bundleID: "b", display: "LG")]
        let back = SceneMatcher.arrangement(scene: scene, windows: windows, displays: ["LG"]).restored(over: now, displays: ["LG"])
        XCTAssertEqual(back.orders["LG"], [2, 1])
        XCTAssertEqual(back.layouts["LG"], .columns)
        XCTAssertEqual(back.workspaces.active(on: "LG"), 3)
        XCTAssertEqual(back.workspaces.workspace(of: 1, on: "LG"), 3)
        XCTAssertEqual(back.workspaces.workspace(of: 2, on: "LG"), 1)
    }

    // MARK: - macOS's own window tabs

    func testSwitchingANativeTabKeepsTheTile() {
        var a = deskArrangement()
        // Safari 11 (which Notes 13 is tabbed onto) shows another of its own tabs: window 31.
        a.replace(11, with: 31)
        XCTAssertEqual(a.orders["LG"], [31, 12, 13, 15])
        XCTAssertEqual(a.stackedOn, [13: 31])
        a.replace(15, with: 32)
        XCTAssertEqual(a.workspaces.workspace(of: 32, on: "LG"), 2)
        a.replace(12, with: 33)
        XCTAssertEqual(a.scrollWidths, [33: 0.66])
        // The new window was already known (added at the end a moment before): it isn't doubled.
        a.replace(31, with: 14)
        XCTAssertEqual(a.orders["LG"], [14, 33, 13, 32])
    }

    func testSuccessors() {
        let f = Rect(x: 0, y: 0, width: 800, height: 600), g = Rect(x: 900, y: 0, width: 800, height: 600)
        // Same app, same place (give or take the tab bar): it took over.
        XCTAssertEqual(Arrangement.successors(of: [(1, 7, f)], among: [(2, 7, Rect(x: 0, y: 28, width: 800, height: 572))]), [2: 1])
        XCTAssertEqual(Arrangement.successors(of: [(1, 7, f)], among: [(2, 8, f)]), [:], "another app")
        XCTAssertEqual(Arrangement.successors(of: [(1, 7, f)], among: [(2, 7, g)]), [:], "somewhere else")
        XCTAssertEqual(Arrangement.successors(of: [(1, 7, f), (3, 7, g)], among: [(4, 7, g), (5, 7, f), (6, 7, f)]), [4: 3, 5: 1])
    }

    // MARK: - Desktops when a monitor goes away

    func testHiddenDesktopsOfAnUnpluggedMonitorKeepTheirNumber() {
        var w = Workspaces()
        w.adopt(1, on: "LG")
        w.adopt(2, on: "LG")
        w.move(2, to: 2)
        // Unplugged: the window you could see stays in sight, the one on desktop 2 waits on desktop 2.
        w.adopt(1, on: "laptop", connected: ["laptop"])
        w.adopt(2, on: "laptop", connected: ["laptop"])
        XCTAssertTrue(w.isShown(1, on: "laptop"))
        XCTAssertEqual(w.workspace(of: 2, on: "laptop"), 2)
        // Dragged between two connected displays, it always stays in sight.
        w.adopt(2, on: "LG", connected: ["laptop", "LG"])
        XCTAssertTrue(w.isShown(2, on: "LG"))
    }
}
