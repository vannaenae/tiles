import AppKit
import TilesCore

/// Checks GitHub Releases for a newer Tiles and installs it in place.
final class Updater {
    /// Every release is signed by this Apple developer team; anything else is refused.
    static let teamID = "GQ638955FB"
    private static let bundleID = "io.github.vannaenae.tiles"
    private static let repo = "vannaenae/tiles"

    /// The one source of truth; see UpdatePhase for the rules.
    private(set) var phase: UpdatePhase = .idle {
        didSet { if phase != oldValue { onChange?() } }
    }
    var available: String? { phase.installable }
    var status: String { failure ?? phase.message }
    var onChange: (() -> Void)?
    private var timer: Timer?
    private var retry: Timer?
    /// Why the last install didn't happen, when there's something you can do about it.
    private var failure: String?
    /// A copy built with `swift build` has no app bundle to replace.
    private var isApp: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// Leaves nothing on the Mac: no cookies from GitHub and no cache.
    private static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.urlCache = nil
        return URLSession(configuration: settings)
    }()

    init() {
        guard isApp else { return }
        // The download behind an update that just finished, and the cookies and cache kept before 0.11.1.
        let fm = FileManager.default
        let library = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        let temporary = (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        let leftovers = temporary.filter { $0.lastPathComponent.hasPrefix("tiles-update-") }
            + ["Caches/\(Self.bundleID)", "HTTPStorages/\(Self.bundleID)", "HTTPStorages/\(Self.bundleID).binarycookies"]
                .map { library.appendingPathComponent($0) }
        leftovers.forEach { try? fm.removeItem(at: $0) }
    }

    var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// Checks now and then once a day, or stops checking.
    func setAutomatic(_ on: Bool) {
        timer?.invalidate()
        retry?.invalidate()
        timer = nil
        guard on, isApp else { return }
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 60 * 60, repeats: true) { [weak self] _ in self?.check() }
        timer?.tolerance = 60 * 60
    }

    func check() {
        // Never interrupt a check or a download that's already running.
        guard phase.canCheck else { return }
        let known = available
        failure = nil
        phase = .checking
        let url = URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!
        Self.session.dataTask(with: url) { [weak self] data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let latest = (json?["tag_name"] as? String).map { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 }
            DispatchQueue.main.async {
                guard let self, self.phase == .checking else { return }
                self.phase = .checked(latest: latest, current: self.current, known: known)
                // At login Wi-Fi often isn't up yet: look again soon instead of tomorrow.
                guard latest == nil, self.timer != nil else { return }
                self.retry?.invalidate()
                self.retry = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: false) { [weak self] _ in self?.check() }
            }
        }.resume()
    }

    /// Downloads the release, checks its signature, then swaps the app and reopens it.
    func install() {
        // Only from "available" or "failed": a second click while downloading does nothing.
        guard isApp, let version = phase.installable,
              let url = URL(string: "https://github.com/\(Self.repo)/releases/download/v\(version)/Tiles.zip") else { return }
        // Opened straight from Downloads, macOS runs a hidden read-only copy that can't be replaced.
        let app = Bundle.main.bundleURL
        guard !app.path.contains("/AppTranslocation/"),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            failure = NSLocalizedString("Tiles can't update itself here. Move it to your Applications folder, open it from there and try again.", comment: "Update problem")
            phase = .failed(version: version)
            onChange?()
            return
        }
        failure = nil
        phase = .downloading(version: version)
        Self.session.downloadTask(with: url) { [weak self] file, _, _ in
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("tiles-update-\(UUID().uuidString)")
            let zip = dir.appendingPathComponent("Tiles.zip")
            let newApp = dir.appendingPathComponent("Tiles.app")
            let ok = file != nil
                && (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil
                && (try? fm.moveItem(at: file!, to: zip)) != nil
                && Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
                && Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict",
                                                  "-R", "=anchor apple generic and certificate leaf[subject.OU] = \"\(Self.teamID)\" and identifier \"\(Self.bundleID)\"",
                                                  newApp.path])
                // The version that was offered, not an older signed one served in its place.
                && NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String == version
            DispatchQueue.main.async {
                guard let self else { return }
                // Swap the app once this copy has quit, then reopen it. The old one is only moved aside
                // until the new one is in place: if that goes wrong, it comes back.
                let swap = Process()
                swap.executableURL = URL(fileURLWithPath: "/bin/sh")
                swap.arguments = ["-c", """
                    while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
                    rm -rf "$2.old"
                    if mv "$2" "$2.old"; then
                      if mv "$3" "$2"; then rm -rf "$2.old"; xattr -dr com.apple.quarantine "$2"
                      else rm -rf "$2"; mv "$2.old" "$2"; fi
                    fi
                    open "$2"
                    """, "sh", "\(getpid())", app.path, newApp.path]
                guard ok, (try? swap.run()) != nil else {
                    try? fm.removeItem(at: dir)
                    self.phase = .failed(version: version)
                    return
                }
                self.phase = .installing(version: version)
                NSApp.terminate(nil)
            }
        }.resume()
    }

    private static func run(_ tool: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}
