import XCTest
@testable import TilesCore

/// Bugs found by auditing the whole app in December 2026, one test each.
final class HardeningTests: XCTestCase {
    private let screens = [
        ("laptop", Rect(x: 0, y: 38, width: 1512, height: 944)), ("27 inch", Rect(x: 0, y: 25, width: 2560, height: 1415)),
        ("ultrawide", Rect(x: 0, y: 25, width: 3440, height: 1415)), ("49 inch", Rect(x: 0, y: 25, width: 5120, height: 1415)),
        ("small", Rect(x: 0, y: 25, width: 1024, height: 692)), ("portrait", Rect(x: -1080, y: 0, width: 1080, height: 1895)),
    ]

    func testEveryLayoutStaysInsideTheScreenWithUsableTiles() {
        for (name, area) in screens {
            for kind in LayoutKind.allCases where kind != .scrolling && kind != .float {
                for gap in [0.0, 8, 24, 64, 500] {
                    for count in 1...14 {
                        let p = LayoutParameters(innerGap: gap, outerGap: gap)
                        let frames = LayoutEngine.frames(count: count, in: area, kind: kind, parameters: p)
                        XCTAssertEqual(frames.count, count)
                        for f in frames {
                            XCTAssertEqual(area.intersection(f), f, "\(name) \(kind) \(count) windows, gap \(gap): \(f)")
                            XCTAssertGreaterThan(min(f.width, f.height), 1)
                        }
                    }
                }
            }
        }
    }

    func testTilesNeverShrinkToSlivers() {
        // Dwindle with 12 windows on a 27" ended in a 27×35 tile.
        for (name, area) in screens where name != "small" {
            for kind in [LayoutKind.dwindle, .masterStack, .grid, .centeredMaster] {
                for f in LayoutEngine.frames(count: 12, in: area, kind: kind) {
                    XCTAssertGreaterThan(f.width, 200, "\(name) \(kind) \(f)")
                    XCTAssertGreaterThan(f.height, 160, "\(name) \(kind) \(f)")
                }
            }
        }
        // An explicit limit is still taken at its word.
        let p = LayoutParameters(maxTiles: 12)
        XCTAssertEqual(Set(LayoutEngine.frames(count: 12, in: screens[1].1, kind: .grid, parameters: p).map { "\($0)" }).count, 12)
    }

    func testATallDockDoesNotMakeAScreenUltrawide() {
        let area = Rect(x: 0, y: 25, width: 1600, height: 795)
        XCTAssertLessThan(LayoutEngine.frames(count: 1, in: area, kind: .dwindle)[0].width, 1100, "judged by the usable area alone")
        XCTAssertGreaterThan(LayoutEngine.frames(count: 1, in: area, kind: .dwindle, aspectRatio: 16.0 / 9)[0].width, 1500)
    }

    func testShortcutsMatchHoweverTheyAreSpelled() {
        for spelling in ["ctrl+opt+h", "alt+ctrl+h", "Ctrl+Alt+H", "⌃+⌥+h"] {
            var config = Config(hotkeys: [spelling: "none"])
            XCTAssertFalse(config.shortcuts(for: .focus(.left)).contains(Shortcut("ctrl+alt+h")!), spelling)
            config.hotkeys = [spelling: "retile"]
            XCTAssertTrue(config.shortcuts(for: .retile).contains(Shortcut("ctrl+alt+h")!), spelling)
        }
        // One shortcut, spelled two ways: the command beats "none", whichever comes first.
        for hotkeys in [["alt+ctrl+h": "retile", "ctrl+alt+h": "none"], ["alt+ctrl+h": "none", "ctrl+alt+h": "retile"]] {
            XCTAssertTrue(Config(hotkeys: hotkeys).shortcuts(for: .retile).contains(Shortcut("ctrl+alt+h")!))
        }
        XCTAssertNil(Shortcut("shift+a"), "would swallow every capital A")
        XCTAssertNotNil(Shortcut("shift+f5"))
        XCTAssertEqual(Config.default.resolvedHotkeys().bindings.count, Config.defaultHotkeys.count)
        XCTAssertEqual(Config.default.label(for: .undoRestore), "⌃⌥Z")
        XCTAssertEqual(Config.default.label(for: .focus(.left)), "⌃⌥←")
        XCTAssertEqual(Config.default.label(for: .saveScene), "⌃⌥S")
        XCTAssertEqual(Config.default.label(for: .restoreScene), "–")
    }

    func testDisplayLayoutIsNeverALottery() {
        let config = Config(displays: ["DELL": .rows, "2720": .columns, "Built-in": .monocle, "DELL U2720Q": .grid])
        XCTAssertEqual(config.displayKey(matching: "DELL U2720Q"), "DELL U2720Q")
        XCTAssertEqual(config.displayKey(matching: "Dell U2720Q (2)"), "DELL U2720Q")
        XCTAssertEqual(config.displayKey(matching: "Dell 2720"), "2720", "equally long: alphabetical, the same every launch")
        XCTAssertEqual(config.displayKey(matching: "Built-in Retina Display"), "Built-in")
        XCTAssertNil(config.displayKey(matching: "LG"))
    }

    func testOnlySettingsFilesCountAsSettings() throws {
        XCTAssertTrue(Config.looksLikeSettings(try Config.default.encoded()))
        XCTAssertTrue(Config.looksLikeSettings(Data(#"{"defaultLayout":"grid"}"#.utf8)))
        for wrong in [#"{"scenes":{}}"#, #"{"name":"left-pad","version":"1.0.0"}"#, "[1,2]", "hello", ""] {
            XCTAssertFalse(Config.looksLikeSettings(Data(wrong.utf8)), wrong)
        }
    }

    func testHandWrittenConfigIsNotTakenForAnOldOne() {
        XCTAssertEqual(Config.fileVersion(Data(##"{"outlineColor": "#E8643C"}"##.utf8)), Config.currentVersion)
        XCTAssertEqual(Config.fileVersion(Data(#"{"enabled": true}"#.utf8)), 1)
    }

    func testWindowsArrivingTogetherKeepTheirOrder() {
        XCTAssertEqual(TilingOrder.sync([], present: [1, 2, 3], placement: .master, focused: nil), [1, 2, 3])
        XCTAssertEqual(TilingOrder.sync([7, 8], present: [7, 8, 1, 2, 3], placement: .afterFocused, focused: 7), [7, 1, 2, 3, 8])
        XCTAssertEqual(TilingOrder.sync([7], present: [7, 1], placement: .afterFocused, focused: 1), [7, 1])
        XCTAssertEqual(TilingOrder.moveToFront([7, 5, 6], 7), [7, 5, 6], "a main-tile rule doesn't push it out again")
        XCTAssertEqual(TilingOrder.moveToFront([7, 5, 6], 6), [6, 7, 5])
    }

    func testHiddenWindowsDoNotPeekOutOnTheNextDisplay() {
        let laptop = Rect(x: 0, y: 38, width: 1512, height: 944), monitor = Rect(x: 1512, y: 0, width: 2560, height: 1440)
        let scrolled = ScrollingLayout.layout(widths: Array(repeating: 0.5, count: 5), in: laptop, parameters: .default,
                                              focused: 0, offset: 0, hideRight: true).frames
        for f in scrolled { XCTAssertEqual(monitor.intersection(f).area, 0, "\(f)") }

        let parked = Geometry.parkingFrame(width: 900, height: 700, area: laptop, others: [monitor])
        XCTAssertEqual(monitor.intersection(parked).area, 0)
        XCTAssertGreaterThan(laptop.intersection(parked).area, 0, "one point stays on screen, or macOS pulls it back")
        // Monitors on both sides: whichever side shows least of it.
        let left = Rect(x: -1920, y: 38, width: 1920, height: 944)
        let between = Geometry.parkingFrame(width: 900, height: 700, area: laptop, others: [monitor, left])
        XCTAssertLessThanOrEqual(left.intersection(between).area, 900)
        XCTAssertEqual(monitor.intersection(between).area, 0)
        // The Dock is on the middle one of three alike: parked below it, nothing shows next door.
        let sides = [-1920.0, 1920].map { Rect(x: $0, y: 0, width: 1920, height: 1080) }
        let below = Geometry.parkingFrame(width: 900, height: 700, area: Rect(x: 0, y: 25, width: 1920, height: 960),
                                          full: Rect(x: 0, y: 0, width: 1920, height: 1080), others: sides)
        XCTAssertLessThanOrEqual(sides.reduce(0) { $0 + $1.intersection(below).area }, 900)
    }

    func testSnapModeSaysWhyNothingIsTiled() {
        let status = StatusSnapshot(version: "1", pid: 1, phase: .running, tilingEnabled: true, mode: .snap, update: .idle, configError: nil, displays: [])
        XCTAssertTrue(status.problem?.contains("Snap mode") == true)
        let broken = StatusSnapshot(version: "1", pid: 1, phase: .running, tilingEnabled: true, mode: .snap, update: .idle, configError: "oops", displays: [])
        XCTAssertTrue(broken.problem?.contains("oops") == true, "a broken file matters more")
    }

    func testEveryCommandIsListedOnceWithATitle() {
        let grouped = Command.groups.flatMap(\.commands).map(\.name)
        XCTAssertEqual(grouped.sorted(), Command.allNames.sorted())
        XCTAssertEqual(Set(Command.all.map(\.title)).count, Command.all.count, "no two commands read the same")
        for command in Command.all { XCTAssertEqual(Command(name: command.name), command) }
    }
}
