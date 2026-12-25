import AppKit

/// Something else on this Mac that moves windows too, so people don't blame Tiles (or themselves) when
/// the two pull in different directions.
struct Conflict: Identifiable, Equatable {
    let id: String
    let title: String
    let text: String
    let isMacOSSetting: Bool

    /// System Settings → Desktop & Dock, where macOS keeps Stage Manager and its own window tiling.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")!

    private static let otherManagers = [
        "com.knollsoft.Rectangle", "com.knollsoft.Hookshot", "com.crowdcafe.windowmagnet", "com.hegenberg.BetterSnapTool",
        "com.manytricks.Moom", "com.amethyst.Amethyst", "bobko.aerospace",
    ]

    static func current() -> [Conflict] {
        var found: [Conflict] = []
        let windowManager = UserDefaults(suiteName: "com.apple.WindowManager")
        if windowManager?.bool(forKey: "GloballyEnabled") == true {
            found.append(Conflict(id: "stage-manager", title: NSLocalizedString("Stage Manager is on", comment: "Conflict"),
                                  text: NSLocalizedString("It moves and hides windows by itself, so tiles end up in the wrong place. Use one or the other.", comment: "Conflict"),
                                  isMacOSSetting: true))
        }
        // On by default since macOS 15.
        if #available(macOS 15, *), ["EnableTilingByEdgeDrag", "EnableTopTilingByEdgeDrag", "EnableTilingOptionAccelerator"]
            .contains(where: { windowManager?.object(forKey: $0) as? Bool ?? true }) {
            found.append(Conflict(id: "macos-tiling", title: NSLocalizedString("macOS is tiling windows too", comment: "Conflict"),
                                  text: NSLocalizedString("When you drag a window, macOS tries to place it as well. Switch off “Drag windows to screen edges to tile”, “Drag windows to menu bar to fill screen” and “Hold ⌥ key while dragging windows to tile” under Windows.", comment: "Conflict"),
                                  isMacOSSetting: true))
        }
        for app in NSWorkspace.shared.runningApplications where otherManagers.contains(app.bundleIdentifier ?? "") {
            let name = app.localizedName ?? ""
            found.append(Conflict(id: app.bundleIdentifier ?? name,
                                  title: String(format: NSLocalizedString("%@ is running too", comment: "Conflict: another window manager"), name),
                                  text: NSLocalizedString("Two apps arranging your windows get in each other's way. Quit one of them.", comment: "Conflict"),
                                  isMacOSSetting: false))
        }
        let hidden = UserDefaults.standard.stringArray(forKey: "hiddenConflicts") ?? []
        return found.filter { !hidden.contains($0.id) }
    }

    /// "Hide": you know, and you're fine with it.
    func hide() {
        let hidden = UserDefaults.standard.stringArray(forKey: "hiddenConflicts") ?? []
        UserDefaults.standard.set(hidden + [id], forKey: "hiddenConflicts")
    }
}
