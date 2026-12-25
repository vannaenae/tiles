// Drives Tiles like a person would, on a real Mac: real key presses and mouse drags,
// then checks where the windows ended up. Prints PASS/FAIL per check, exits 1 on any FAIL.
// Needs Accessibility (to post input events). Used by .github/workflows/e2e.yml.
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

struct Win { let id: Int; let owner: String; let pid: pid_t; let frame: CGRect }

func windows() -> [Win] {
    let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return info.compactMap { w in
        guard (w[kCGWindowLayer as String] as? Int) == 0,
              let owner = w[kCGWindowOwnerName as String] as? String, ["TextEdit", "Finder"].contains(owner),
              let id = w[kCGWindowNumber as String] as? Int,
              let pid = w[kCGWindowOwnerPID as String] as? Int,
              let b = w[kCGWindowBounds as String] as? [String: Double] else { return nil }
        return Win(id: id, owner: owner, pid: pid_t(pid), frame: CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!))
    }
}

func frames() -> [Int: CGRect] { Dictionary(uniqueKeysWithValues: windows().map { ($0.id, $0.frame) }) }
func settle(_ seconds: Double = 1.5) { Thread.sleep(forTimeInterval: seconds) }
/// The same windows in the same places, give or take a pixel or two.
func same(_ a: [Int: CGRect], _ b: [Int: CGRect]) -> Bool {
    a.count == b.count && a.allSatisfy { id, f in
        b[id].map { abs($0.minX - f.minX) <= 4 && abs($0.minY - f.minY) <= 4 && abs($0.width - f.width) <= 4 } ?? false
    }
}

func press(_ key: CGKeyCode, _ flags: CGEventFlags = [.maskControl, .maskAlternate]) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
        usleep(40_000)
    }
    releaseModifiers()
}

/// Synthetic key presses leave their modifiers "held" as far as macOS is concerned, which would
/// turn the next window drag into an ⌥-drag (stack) instead of a swap. Let go of them explicitly.
func releaseModifiers() {
    for key: CGKeyCode in [55, 56, 58, 59] { // cmd, shift, option, control
        let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false)
        e?.flags = []
        e?.post(tap: .cghidEventTap)
    }
    usleep(60_000)
}

func drag(from a: CGPoint, to b: CGPoint, beforeRelease: () -> Void = {}) {
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: a, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(150_000)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(150_000)
    for step in 1...20 {
        let t = Double(step) / 20
        let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(25_000)
    }
    usleep(300_000)
    beforeRelease()
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left)?.post(tap: .cghidEventTap)
}

func tiles(_ command: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-g", "tiles://\(command)"]
    try? p.run()
    p.waitUntilExit()
    settle()
}

var failures = 0
var step = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "PASS" : "FAIL", what)
    if !ok { failures += 1 }
}

/// Screenshot plus window positions after a step, into out/ (picked up by the workflow).
func snapshot(_ name: String) {
    step += 1
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "out/e2e-\(step)-\(name).png"]
    try? p.run()
    p.waitUntilExit()
    print("  windows after \(name):")
    for w in windows() { print("   \(w.owner) #\(w.id) \(Int(w.frame.minX)),\(Int(w.frame.minY)) \(Int(w.frame.width))x\(Int(w.frame.height))") }
}

/// What a title-bar drag does, minus the part the test machine ignores: the mouse button is
/// down while the window moves under the cursor, then it's released over the drop point.
/// (GitHub's machines don't move windows for synthetic title-bar drags; Tiles sees the same events.)
func dragWindow(_ w: Win, to drop: CGPoint, beforeRelease: () -> Void = {}) {
    let grab = titleBar(w)
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: grab, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(150_000)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: grab, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(150_000)
    let app = AXUIElementCreateApplication(w.pid)
    var list: CFTypeRef?
    AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list)
    let element = ((list as? [AXUIElement]) ?? []).first { el in
        var pos: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pos)
        var p = CGPoint.zero
        if let pos { AXValueGetValue(pos as! AXValue, .cgPoint, &p) }
        return abs(p.x - w.frame.minX) < 2 && abs(p.y - w.frame.minY) < 2
    }
    for step in 1...10 {
        let t = Double(step) / 10
        let cursor = CGPoint(x: grab.x + (drop.x - grab.x) * t, y: grab.y + (drop.y - grab.y) * t)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: cursor, mouseButton: .left)?.post(tap: .cghidEventTap)
        var origin = CGPoint(x: cursor.x - (grab.x - w.frame.minX), y: cursor.y - (grab.y - w.frame.minY))
        if let element, let value = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
        }
        usleep(40_000)
    }
    usleep(300_000)
    beforeRelease()
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: drop, mouseButton: .left)?.post(tap: .cghidEventTap)
}

/// Empty title-bar space just right of the traffic lights: always grabs the window itself.
func titleBar(_ w: Win) -> CGPoint { CGPoint(x: w.frame.minX + 90, y: w.frame.minY + 10) }

// The test edits ~/.config/tiles/config.json (stack limit, an app rule, animation).
// Keep the person's own settings and put them back however the test ends.
let configFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/tiles/config.json")
let savedConfig = try? Data(contentsOf: configFile)
let setupsFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Tiles/scenes.json")
let savedSetups = try? Data(contentsOf: setupsFile)
func finish(_ code: Int32) -> Never {
    monitor?.terminate()
    if let savedConfig { try? savedConfig.write(to: configFile, options: .atomic) }
    if let savedSetups { try? savedSetups.write(to: setupsFile, options: .atomic) }
    exit(code)
}
/// The pretend monitor from scripts/virtual-display.m, while it's "plugged in".
var monitor: Process?

// 0. Preflight: stop early with a clear reason instead of a page of FAILs.
func shell(_ command: String) -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", command]
    p.standardOutput = pipe
    try? p.run()
    p.waitUntilExit()
    return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
}
if shell("pgrep -x Tiles").isEmpty {
    print("STOP Tiles isn't running. Open /Applications/Tiles.app, allow it in System Settings → Privacy & Security → Accessibility, then run this again.")
    finish(2)
}
// The app's own account of itself (see `tiles status`): the clearest reason when something's off.
let statusFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Tiles/status.json")
var appStatus: [String: Any] = [:]
for _ in 0..<10 where appStatus.isEmpty {
    appStatus = (try? JSONSerialization.jsonObject(with: Data(contentsOf: statusFile))) as? [String: Any] ?? [:]
    if appStatus.isEmpty { settle(0.5) }
}
if let problem = appStatus["problem"] as? String {
    print("STOP \(problem)")
    finish(2)
}
check(appStatus["phase"] as? String == "running", "tiles status reports Tiles running (\(appStatus["phase"] ?? "no status file"))")
check((appStatus["displays"] as? [[String: Any]])?.isEmpty == false, "tiles status lists the displays")
if windows().count != 4 {
    print("STOP The test needs exactly 3 TextEdit windows and 1 Finder window open (found \(windows().count)). Run scripts/test-on-my-mac.sh, which sets that up for you.")
    finish(2)
}
let untouched = frames()
tiles("layout-columns")
if frames() == untouched {
    tiles("layout-grid")
    if frames() == untouched {
        print("STOP Tiles is running but didn't move any window. Check the menu bar icon: a ⚠︎ triangle means Accessibility isn't allowed")
        print("     (System Settings → Privacy & Security → Accessibility → switch Tiles on, or remove it with − and add it again);")
        print("     a dashed outline means tiling is off (⌃⌥T or the menu turns it on).")
        finish(2)
    }
}

// 1. Master & Stack: every window gets its own tile.
tiles("layout-master-stack")
let start = frames()
check(start.count == 4, "4 test windows on screen (found \(start.count))")
check(Set(start.values.map { "\($0)" }).count == start.count, "every window has its own tile")
snapshot("master-stack")

// 2. Real key presses reach Tiles' global shortcuts.
press(49) // ⌃⌥Space: next layout
settle()
check(frames() != start, "⌃⌥Space switches to the next layout")
press(49, [.maskControl, .maskAlternate, .maskShift]) // ⌃⌥⇧Space: previous layout
settle()
check(frames() == start, "⌃⌥⇧Space goes back to the previous layout")

// 3. Drag a window's title bar onto another: they swap.
let byX = windows().sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
if byX.count >= 2 {
    // A TextEdit window (plain title bar) dropped onto the main window.
    let mover = byX.last { $0.owner == "TextEdit" } ?? byX[byX.count - 1], target = byX[0]
    print("  dragging \(mover.owner) #\(mover.id) from \(titleBar(mover)) onto \(target.owner) #\(target.id)")
    dragWindow(mover, to: CGPoint(x: target.frame.midX, y: target.frame.midY)) {
        snapshot("mid-drag")
        check(frames()[mover.id].map { abs($0.minX - mover.frame.minX) > 20 } ?? false, "the window follows the mouse while dragging")
    }
    settle(2)
    snapshot("after-drag-swap")
    let now = frames()
    check(now[mover.id].map { abs($0.minX - target.frame.minX) < 4 && abs($0.minY - target.frame.minY) < 4 } ?? false,
          "dragging a window onto another swaps them")
    check(now[target.id].map { abs($0.minX - mover.frame.minX) < 4 } ?? false, "the other window takes its place")
}

// 4. Drag the main window's right edge: the split follows.
tiles("layout-master-stack")
if let master = windows().min(by: { $0.frame.minX < $1.frame.minX }) {
    let edge = CGPoint(x: master.frame.maxX - 1, y: master.frame.midY)
    drag(from: edge, to: CGPoint(x: edge.x + 120, y: edge.y))
    settle(2)
    snapshot("after-edge-drag")
    let grown = frames()[master.id]
    check((grown?.width ?? 0) > master.frame.width + 60, "dragging the main window's edge widens it (\(Int(master.frame.width)) → \(Int(grown?.width ?? 0)))")
    let others = windows().filter { $0.id != master.id }
    check(others.allSatisfy { $0.frame.minX >= (grown?.maxX ?? 0) - 1 }, "the stack moves over to make room")
}

// 5. Scrolling: ⌃⌥W widens the focused window.
tiles("layout-scrolling")
let narrow = frames()
press(13) // ⌃⌥W
settle()
let wide = frames()
check(narrow.contains { id, f in (wide[id]?.width ?? 0) > f.width + 50 }, "⌃⌥W widens a window in Scrolling")
snapshot("scrolling-wider")

tiles("layout-dwindle")
snapshot("back-to-dwindle")
let dwindle = frames()
check(Set(frames().values.map { "\($0)" }).count == 4, "switching back to Dwindle gives every window a tile again")
// 6. Opening the dashboard must not change the layout (it used to trigger a scene restore).
let reopen = Process()
reopen.executableURL = URL(fileURLWithPath: "/usr/bin/open")
reopen.arguments = ["/Applications/Tiles.app"]
try? reopen.run()
reopen.waitUntilExit()
settle(4)
snapshot("dashboard-open")
// A few points of slack: apps with a minimum size (Finder) get nudged by macOS.
let afterOpen = frames()
check(dwindle.allSatisfy { id, f in afterOpen[id].map { abs($0.minX - f.minX) <= 4 && abs($0.minY - f.minY) <= 4 } ?? false },
      "opening the dashboard leaves the layout alone")

press(13, .maskCommand) // ⌘W closes the dashboard so it doesn't cover the windows
settle()

/// Changes ~/.config/tiles/config.json the way a person editing it would; Tiles picks it up within a second.
func editConfig(_ change: (inout [String: Any]) -> Void) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/tiles/config.json")
    var config = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
    change(&config)
    try? JSONSerialization.data(withJSONObject: config).write(to: url)
    settle(2.5)
}

func badges() -> [CGRect] {
    let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return info.compactMap { w in
        guard (w[kCGWindowOwnerName as String] as? String) == "Tiles",
              let b = w[kCGWindowBounds as String] as? [String: Double], b["Width"] == 30, b["Height"] == 22 else { return nil }
        return CGRect(x: b["X"]!, y: b["Y"]!, width: 30, height: 22)
    }
}

/// Tab strips: Tiles' own 30-point-high panels above tiles that hold several windows.
func tabStrips() -> [CGRect] {
    let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return info.compactMap { w in
        guard (w[kCGWindowOwnerName as String] as? String) == "Tiles",
              let b = w[kCGWindowBounds as String] as? [String: Double], b["Height"] == 30, (b["Width"] ?? 0) > 100 else { return nil }
        return CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: 30)
    }
}

/// Middle of tab `index` of `count` in a strip (tabs are equal widths with 4-point gaps).
func tab(_ index: Int, of count: Int, in strip: CGRect) -> CGPoint {
    let width = (strip.width - 4 * CGFloat(count + 1)) / CGFloat(count)
    return CGPoint(x: strip.minX + 4 + CGFloat(index) * (width + 4) + width / 2, y: strip.midY)
}

func click(_ p: CGPoint) {
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(80_000)
    }
}

/// The stacked window drawn on top: the first of them in front-to-back order.
func frontOf(_ ids: Set<Int>) -> Int? { windows().first { ids.contains($0.id) }?.id }

// 7. Stacks: with only 2 tiles allowed, 3 windows share the second tile; its badge flips through them.
editConfig { c in
    var layout = c["layout"] as? [String: Any] ?? [:]
    layout["maxTiles"] = 2
    c["layout"] = layout
}
tiles("layout-columns")
let stacked = Set(Dictionary(grouping: windows(), by: { "\($0.frame)" }).values.first { $0.count > 1 }?.map(\.id) ?? [])
check(stacked.count == 3, "extra windows stack on the last tile (\(stacked.count) stacked)")
let shownStrips = tabStrips()
check(shownStrips.count == 1, "a strip of tabs shows on the shared tile (\(shownStrips.count) strips)")
check(badges().isEmpty, "tabs replace the count badge")
snapshot("stack-tabs")
if let strip = shownStrips.first, let before = frontOf(stacked) {
    // Each tab brings its own window forward, including the one from another app (Finder).
    var fronts = Set<Int>()
    for index in [0, 1, 2, 1] {
        click(tab(index, of: 3, in: strip))
        settle()
        if let front = frontOf(stacked) { fronts.insert(front) }
    }
    check(frontOf(stacked) != before || fronts.count > 1, "clicking a tab brings that window forward")
    check(fronts == stacked, "every tab works, across apps (\(fronts.count) of \(stacked.count) windows came forward)")
    snapshot("stack-tab-clicked")
}
// With tabs turned off, the count badge comes back and flips through the windows.
editConfig { c in c["stackTabs"] = false }
let shownBadges = badges()
check(shownBadges.count == 1 && tabStrips().isEmpty, "with tabs off, a badge shows instead (\(shownBadges.count) badges)")
if let badge = shownBadges.first, let before = frontOf(stacked) {
    click(CGPoint(x: badge.midX, y: badge.midY))
    settle()
    check(frontOf(stacked) != before, "clicking the badge brings the next stacked window forward")
}
editConfig { c in c["stackTabs"] = true }
editConfig { c in
    var layout = c["layout"] as? [String: Any] ?? [:]
    layout["maxTiles"] = 0
    c["layout"] = layout
}
check(badges().isEmpty && tabStrips().isEmpty, "the tabs go away when the windows no longer share a tile")

// 8. App rule: new TextEdit windows open in the main tile.
tiles("layout-master-stack")
editConfig { c in
    var rules = c["rules"] as? [[String: Any]] ?? []
    rules.append(["app": "TextEdit", "master": true])
    c["rules"] = rules
}
let known = Set(frames().keys)
let doc = FileManager.default.temporaryDirectory.appendingPathComponent("rule-test.txt")
try? "Opened by a rule test".write(to: doc, atomically: true, encoding: .utf8)
let openDoc = Process()
openDoc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
openDoc.arguments = ["-a", "TextEdit", doc.path]
try? openDoc.run()
openDoc.waitUntilExit()
settle(3)
snapshot("app-rule")
let all = windows()
if let fresh = all.first(where: { !known.contains($0.id) }) {
    let leftmost = all.map(\.frame.minX).min() ?? 0
    check(abs(fresh.frame.minX - leftmost) < 2 && fresh.frame.height > 500, "a rule puts the new TextEdit window in the main tile")
} else {
    check(false, "a new TextEdit window opened")
}

// 9. Workspaces: ⌃⌥⇧2 sends the focused window to workspace 2, ⌃⌥2 / ⌃⌥1 switch.
let screen = CGDisplayBounds(CGMainDisplayID())
func parked(_ f: CGRect) -> Bool { f.minX >= screen.maxX - 2 || f.maxX <= screen.minX + 2 }
tiles("layout-master-stack")
let beforeSend = frames()
press(19, [.maskControl, .maskAlternate, .maskShift]) // ⌃⌥⇧2
settle(2)
snapshot("sent-to-workspace-2")
let afterSend = frames()
let sent = afterSend.filter { parked($0.value) }.map(\.key)
check(sent.count == 1, "⌃⌥⇧2 moves one window off to workspace 2 (\(sent.count) parked)")
check(afterSend.filter { !parked($0.value) }.count == beforeSend.count - 1, "the rest re-tile to fill the gap")
press(19) // ⌃⌥2
settle(2)
snapshot("workspace-2")
let onTwo = frames()
check(sent.allSatisfy { !parked(onTwo[$0] ?? .zero) } && onTwo.filter { !parked($0.value) }.count == sent.count,
      "⌃⌥2 shows workspace 2: only that window is on screen")
press(18) // ⌃⌥1
settle(2)
let onOne = frames()
check(onOne.filter { !parked($0.value) }.count == beforeSend.count - 1, "⌃⌥1 brings workspace 1 back")
// Bring the sent window home: show 2 (which focuses it), send it to 1, show 1.
tiles("workspace-2"); tiles("move-to-workspace-1"); tiles("workspace-1")
check(frames().filter { parked($0.value) }.isEmpty, "every window is back on workspace 1")

// 10. Option-drag a window onto another: they share a tile, with a badge. A plain drag unstacks.
tiles("layout-columns")
func holdOption(_ down: Bool) { down ? hold([(58, .maskAlternate)]) : releaseModifiers() }
/// Holds modifier keys down like a finger does: Tiles only listens to scrolling while ⌥ is held.
func hold(_ keys: [(key: CGKeyCode, flag: CGEventFlags)]) {
    var flags: CGEventFlags = []
    for (key, flag) in keys {
        flags.insert(flag)
        let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
        usleep(80_000)
    }
}
// Two windows in different single-window tiles (the last tile may already hold an overflow stack).
let cols = windows().sorted { $0.frame.minX < $1.frame.minX }
let alone = cols.filter { w in cols.filter { $0.frame == w.frame }.count == 1 }
if alone.count >= 2, let host = alone.first, let mover = alone.dropFirst().first(where: { $0.owner == "TextEdit" }) {
    dragWindow(mover, to: CGPoint(x: host.frame.midX, y: host.frame.midY)) { holdOption(true) }
    settle(1)
    holdOption(false)
    settle(1.5)
    snapshot("option-drag-stack")
    let f = frames()
    check(f[mover.id] != nil && f[mover.id] == f[host.id], "⌥-dragging a window onto another stacks them in one tile")
    check(tabStrips().count == 1, "the shared tile shows a strip of tabs (\(tabStrips().count))")
    // Nested: the two windows split the tile instead of overlapping, then go back to tabs.
    tiles("toggle-nest")
    settle()
    snapshot("nested")
    let n = frames()
    if let a = n[mover.id], let b = n[host.id] {
        check(a != b && !a.intersects(b), "toggle-nest lays the two windows side by side in the tile")
        check(tabStrips().isEmpty, "nested windows need no tabs")
    }
    tiles("toggle-nest")
    settle()
    check(frames()[mover.id] == frames()[host.id], "toggle-nest again goes back to tabs")
    if let now = windows().first(where: { $0.id == mover.id }) {
        dragWindow(now, to: CGPoint(x: now.frame.midX, y: now.frame.midY + 40))
        settle(2)
        snapshot("unstacked")
        let g = frames()
        check(g[mover.id] != g[host.id], "a plain drag takes it back out of the stack")
    }
} else {
    check(false, "found two windows in separate tiles to stack (\(alone.count))")
}

// 10b. Zoom levels: out to an overview where every window has its own tile, in again to the layout,
// in once more to one window filling the display.
tiles("layout-monocle")
settle()
func distinctFrames() -> Int { Set(frames().values.map { "\($0)" }).count }
let inMonocle = distinctFrames()
tiles("zoom-out")
settle()
snapshot("zoom-overview")
check(distinctFrames() > inMonocle, "zoom-out shows every window in its own tile (\(inMonocle) → \(distinctFrames()) frames)")
tiles("zoom-in")
settle()
check(distinctFrames() == inMonocle, "zoom-in goes back to the layout")
tiles("layout-columns")
settle()
let widest = frames().values.map(\.width).max() ?? 0
tiles("zoom-in")
settle()
snapshot("zoom-focus")
check((frames().values.map(\.width).max() ?? 0) > widest + 100, "zoom-in again lets the focused window fill the display")
tiles("zoom-out")
settle()
check(abs((frames().values.map(\.width).max() ?? 0) - widest) < 3, "zoom-out puts it back in its tile")

// 10c. ⌥ + pinch. No test machine has a trackpad, so this posts the gesture events a pinch sends
// (type 29; field 110 = 8 for zoom, field 113 = the amount) and reports what Tiles made of them.
func pinchStatus() -> String {
    let json = (try? JSONSerialization.jsonObject(with: Data(contentsOf: statusFile))) as? [String: Any]
    return json?["pinch"] as? String ?? "no pinch line in status.json"
}
tiles("layout-monocle")
settle()
let beforePinch = distinctFrames()
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: screen.midX, y: screen.midY), mouseButton: .left)?.post(tap: .cghidEventTap)
holdOption(true)
if let kind = CGEventField(rawValue: 110), let amount = CGEventField(rawValue: 113), let gestureType = CGEventType(rawValue: 29) {
    for _ in 0..<6 {
        guard let e = CGEvent(source: nil) else { break }
        e.type = gestureType
        e.setIntegerValueField(kind, value: 8)
        e.setDoubleValueField(amount, value: -0.08)
        e.flags = .maskAlternate
        e.post(tap: .cghidEventTap)
        usleep(30_000)
    }
}
holdOption(false)
settle(2)
tiles("retile")
print("INFO synthetic ⌥-pinch: frames \(beforePinch) → \(distinctFrames()); Tiles saw: \(pinchStatus())")
snapshot("pinch-out")
if distinctFrames() > beforePinch { tiles("zoom-in") }
tiles("layout-columns")
settle()

// 11. Scrolling: ⌃⌥ + scroll slides the strip, and it stays where you left it.
tiles("layout-scrolling")
let strip = frames()
func pan(_ amount: Int32) {
    let mid = CGPoint(x: screen.midX, y: screen.midY)
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: mid, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(100_000)
    hold([(59, .maskControl), (58, .maskAlternate)])
    for _ in 0..<12 {
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: amount, wheel3: 0)
        e?.flags = [.maskControl, .maskAlternate]
        e?.post(tap: .cghidEventTap)
        usleep(30_000)
    }
    releaseModifiers()
    settle(1.5)
}
func moved(_ a: [Int: CGRect], _ b: [Int: CGRect]) -> Bool { a.contains { id, f in abs((b[id]?.minX ?? f.minX) - f.minX) > 100 } }
pan(-60)
if !moved(strip, frames()) { pan(60) }
let panned = frames()
snapshot("scroll-pan")
check(moved(strip, panned), "⌃⌥ + scroll slides the Scrolling strip")
settle(1.5)
check(!moved(panned, frames()), "the strip stays where the scroll left it")

// 12. Animated moves still land exactly on the grid.
tiles("layout-columns")
let columns = frames()
tiles("layout-grid")
editConfig { $0["animateWindows"] = true }
tiles("layout-columns")
let animated = frames()
check(columns.allSatisfy { id, f in animated[id].map { abs($0.minX - f.minX) <= 4 && abs($0.width - f.width) <= 4 } ?? false },
      "with animation on, windows still end up exactly in their tiles")
editConfig { $0["animateWindows"] = false }

/// Tiles' own windows of a given size (the finder, tour and cheat sheet are fixed-size panels).
func tilesWindows(width: Double? = nil, minHeight: Double = 0) -> [CGRect] {
    let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return info.compactMap { w in
        guard (w[kCGWindowOwnerName as String] as? String) == "Tiles", (w[kCGWindowLayer as String] as? Int) ?? 0 >= 0,
              let b = w[kCGWindowBounds as String] as? [String: Double], let wd = b["Width"], let ht = b["Height"],
              width == nil || wd == width, ht >= minHeight, ht > 100 else { return nil }
        return CGRect(x: b["X"]!, y: b["Y"]!, width: wd, height: ht)
    }
}

// 13. Each desktop keeps its own layout: Grid on desktop 2 doesn't change Columns on desktop 1.
tiles("layout-columns")
let deskOne = frames()
press(19) // ⌃⌥2
settle()
tiles("layout-grid")
press(18) // ⌃⌥1
settle(2)
let backOnOne = frames()
check(deskOne.allSatisfy { id, f in backOnOne[id].map { abs($0.minX - f.minX) <= 4 && abs($0.width - f.width) <= 4 } ?? false },
      "desktop 1 keeps Columns after desktop 2 switches to Grid")

// 14. Snap mode: nothing tiles by itself; dragging a window to the left edge snaps it to the left half.
let beforeSnap = frames()
editConfig { $0["mode"] = "snap" }
if let mover = windows().filter({ $0.owner == "TextEdit" }).max(by: { $0.frame.minX < $1.frame.minX }) {
    dragWindow(mover, to: CGPoint(x: screen.minX + 2, y: screen.midY)) { snapshot("snap-preview") }
    settle(2)
    snapshot("snapped-left")
    let f = frames()[mover.id] ?? .zero
    check(f.minX < screen.minX + 24 && abs(f.maxX - screen.midX) < 14 && f.height > screen.height * 0.75,
          "Snap mode: dragging a window to the left edge fills the left half (\(Int(f.minX)),\(Int(f.width))x\(Int(f.height)))")
    // A real keyboard marks arrow keys as function/keypad keys; the shortcut only matches with those.
    press(124, [.maskControl, .maskAlternate, .maskSecondaryFn, .maskNumericPad]) // ⌃⌥→ on the same window
    settle()
    snapshot("snapped-right-by-keyboard")
    let g = frames()[mover.id] ?? .zero
    check(abs(g.minX - screen.midX) < 14 && g.maxX > screen.maxX - 24, "Snap mode: ⌃⌥→ moves it to the right half")
}
editConfig { $0["mode"] = "automatic" }
check(same(beforeSnap, frames()), "back in Automatic, every window returns to its tile")

// 15. Window finder: ⌃⌥G, type a few letters, Return, and that app's window is in front.
NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }?.activate()
settle()
press(5) // ⌃⌥G
settle()
check(tilesWindows(width: 520).count == 1, "⌃⌥G opens the window finder")
for key: CGKeyCode in [17, 14, 7] { press(key, []) } // t e x
settle(1)
snapshot("window-finder")
press(36, []) // Return
settle(1.5)
check(NSWorkspace.shared.frontmostApplication?.localizedName == "TextEdit",
      "typing \"tex\" and Return jumps to TextEdit (front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"))")
check(tilesWindows(width: 520).isEmpty, "the finder closes itself")

// 16. The welcome tour opens, pages through with Return, and closes on Done.
tiles("show-tour")
check(tilesWindows(width: 520, minHeight: 400).count == 1, "the welcome tour opens")
snapshot("tour-1")
press(36, []); settle(0.6)
snapshot("tour-2")
for _ in 0..<6 { press(36, []); settle(0.4) }
check(tilesWindows(width: 520, minHeight: 400).isEmpty, "Return pages through the tour and Done closes it")

// 17. The cheat sheet.
tiles("show-shortcuts")
check(tilesWindows().contains { $0.width >= 420 }, "⌃⌥/ shows the cheat sheet")
snapshot("cheat-sheet")
tiles("show-shortcuts")

// 18. A view you save is the one that comes back.
tiles("layout-columns")
let kept = frames()
tiles("save-scene")
snapshot("setup-saved")
check(tilesWindows(width: 420).contains { $0.minY < screen.minY + 60 }, "a notice at the top of the screen says the setup is saved")
tiles("layout-grid")
tiles("swap-right")
check(!same(kept, frames()), "the windows are somewhere else now")
tiles("restore-scene")
settle()
check(same(kept, frames()), "restore-scene puts every window back as it was saved")

// An empty desktop, and back to where you were by switching to the app.
tiles("workspace-5")
check(!same(kept, frames()), "desktop 5 is empty")
_ = shell("open -a TextEdit")
settle()
check(same(kept, frames()), "switching to an app from an empty desktop shows its desktop again")

// 19. Docking, with a pretend monitor. Unplug: the laptop view is back. Plug in: the desk view is.
func plugIn() -> Bool {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("virtual-display")
    p.standardOutput = pipe
    guard (try? p.run()) != nil else { return false }
    monitor = p
    settle(8)
    return p.isRunning
}
func unplug() {
    monitor?.terminate()
    monitor?.waitUntilExit()
    monitor = nil
    settle(8)
}
func displayCount() -> Int {
    let json = (try? JSONSerialization.jsonObject(with: Data(contentsOf: statusFile))) as? [String: Any]
    return (json?["displays"] as? [Any])?.count ?? 0
}
/// Closes rule-test.txt and opens it again, as when an app restarts: the same document in a new window.
func reopenDocument() -> (old: Int, new: Int)? {
    let before = Set(frames().keys)
    guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.TextEdit" }) else { return nil }
    var list: CFTypeRef?, button: CFTypeRef?
    AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute as CFString, &list)
    guard let window = (list as? [AXUIElement])?.first(where: { w in
        var title: CFTypeRef?
        AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &title)
        return (title as? String)?.hasPrefix("rule-test") == true
    }) else { return nil }
    AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &button)
    guard let button else { return nil }
    AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
    settle(2)
    let closed = before.subtracting(frames().keys)
    _ = shell("open -a TextEdit '\(doc.path)'")
    settle(3)
    let opened = Set(frames().keys).subtracting(before)
    guard closed.count == 1, opened.count == 1 else { return nil }
    return (closed.first!, opened.first!)
}
let laptop = frames()
if plugIn(), displayCount() == 2 {
    snapshot("plugged-in")
    _ = shell("open -a TextEdit '\(doc.path)'") // this one goes to the monitor
    settle()
    tiles("move-to-next-display")
    tiles("focus-left")
    tiles("move-to-next-display")
    settle(4)
    let desk = frames()
    snapshot("desk-view")
    check(!same(laptop, desk), "windows moved over to the second monitor")
    unplug()
    snapshot("unplugged")
    check(displayCount() == 1, "Tiles notices the monitor is gone")
    check(same(laptop, frames()), "unplugging brings the laptop view back")
    check(plugIn() && same(desk, frames()), "plugging in again brings the desk view back")
    snapshot("plugged-in-again")
    unplug()
    check(same(laptop, frames()), "and the laptop view again after that")
    if let (old, new) = reopenDocument() {
        func renumbered(_ frames: [Int: CGRect]) -> [Int: CGRect] {
            Dictionary(uniqueKeysWithValues: frames.map { ($0.key == old ? new : $0.key, $0.value) })
        }
        check(plugIn() && same(renumbered(desk), frames()), "a window closed and opened again on the go returns to its place at the desk")
        snapshot("reopened-at-desk")
        unplug()
        check(same(renumbered(laptop), frames()), "and to its place in the view saved for the laptop")
    } else {
        check(false, "rule-test.txt can be closed and opened again")
    }
} else {
    print("INFO docking not tested: this Mac won't make a pretend monitor (\(displayCount()) display)")
    if monitor != nil { unplug() }
}

// 20. The Setups page: open the dashboard, click "Setups" in the sidebar, take its picture.
func find(_ text: String, in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
    func value(_ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &v)
        return v
    }
    if [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].contains(where: { value($0) as? String == text }) { return element }
    guard depth < 40 else { return nil }
    return (value(kAXChildrenAttribute) as? [AXUIElement] ?? []).lazy.compactMap { find(text, in: $0, depth: depth + 1) }.first
}
func footprint() -> String { // what Activity Monitor calls Memory
    shell("footprint $(pgrep -x Tiles) | grep -o 'Footprint: [0-9.]* [KMG]B' | head -1").trimmingCharacters(in: .whitespacesAndNewlines)
}
print("INFO memory before Settings opens: \(footprint())")
_ = shell("open /Applications/Tiles.app")
settle(2)
if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "io.github.vannaenae.tiles" }) {
    let root = AXUIElementCreateApplication(app.processIdentifier)
    func open(_ page: String) {
        guard let row = find(page, in: root) else { return }
        var position: CFTypeRef?
        AXUIElementCopyAttributeValue(row, kAXPositionAttribute as CFString, &position)
        var p = CGPoint.zero
        if let position { AXValueGetValue(position as! AXValue, .cgPoint, &p) }
        click(CGPoint(x: p.x + 12, y: p.y + 8))
        settle(1.5)
    }
    func pressButton(_ title: String) {
        if let button = find(title, in: root) { AXUIElementPerformAction(button, kAXPressAction as CFString) }
        settle(1.5)
    }
    open("Setups")
    snapshot("setups-page")
    check(find("Save This View", in: root) != nil, "Settings has a Setups page showing this set of screens")

    // Restore All Defaults with a mistake in the file, while Tiles is already running on the defaults.
    func copies() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: configFile.deletingLastPathComponent().path)) ?? []
        return Set(names.filter { $0.hasPrefix("config.broken-") })
    }
    let copiesBefore = copies()
    try? Data("{}".utf8).write(to: configFile)
    settle(2.5)
    try? Data("{ oops".utf8).write(to: configFile)
    settle(2.5)
    open("General")
    pressButton("Restore All Defaults…")
    snapshot("restore-defaults")
    pressButton("Restore Defaults")
    let restored = (try? Data(contentsOf: configFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    check(restored?["configVersion"] != nil, "Restore All Defaults replaces a settings file with a mistake in it")
    let kept = copies().subtracting(copiesBefore)
    check(kept.count == 1, "and keeps a copy of the old file (\(kept.count))")
    for name in kept { try? FileManager.default.removeItem(at: configFile.deletingLastPathComponent().appendingPathComponent(name)) }
    if let savedConfig { try? savedConfig.write(to: configFile, options: .atomic) } // your own settings again
    press(13, .maskCommand) // ⌘W
}

// 21. What Tiles costs when nothing is happening. A pass is under 1% of one core.
func cpuSeconds() -> Double { // ps prints minutes:seconds
    let parts = shell("ps -o time= -p $(pgrep -x Tiles)").trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").compactMap { Double($0) }
    return parts.reduce(0) { $0 * 60 + $1 }
}
settle(5)
let cpuBefore = cpuSeconds()
settle(20)
let idle = (cpuSeconds() - cpuBefore) / 20 * 100
print("INFO memory after closing Settings: \(footprint())")
check(idle < 1, String(format: "Tiles rests when nothing happens (%.2f%% CPU)", idle))

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
finish(failures == 0 ? 0 : 1)
