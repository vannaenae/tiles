import CoreServices
import Foundation
import TilesCore

/// Loads `~/.config/tiles/config.json`, creates it on first run, and reloads it
/// whenever it changes on disk.
final class ConfigStore {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/tiles", isDirectory: true)
    static let fileURL = directory.appendingPathComponent("config.json")
    /// The real file, when config.json is a link into a dotfiles folder. Saving through it keeps the link.
    private static var file: URL { fileURL.resolvingSymlinksInPath() }

    private(set) var config: Config = .default
    private(set) var lastError: String?
    var onChange: ((Config) -> Void)?

    /// The file on disk has a mistake in it, so `config` is the last good version.
    private(set) var isBroken = false
    /// A file with a mistake in it was replaced; the copy that was kept has this name.
    var onSetAside: ((String) -> Void)?
    private var lastModified: Date?
    private var stream: FSEventStreamRef?
    private var watched = Set<String>()

    init() {
        ensureFileExists()
        load()
        watch()
    }

    deinit { stopWatching() }

    private func stopWatching() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    func ensureFileExists() {
        guard !FileManager.default.fileExists(atPath: Self.file.path) else { return }
        try? write(.default)
    }

    @discardableResult
    func load() -> Bool {
        lastModified = modificationDate()
        do {
            let data = try Data(contentsOf: Self.file)
            var loaded = try Config.decode(data)
            // A file written by an older Tiles picks up changed defaults once, then is left alone.
            let version = Config.fileVersion(data)
            if version < Config.currentVersion {
                loaded = loaded.migrated(from: version)
                try? write(loaded)
            }
            config = loaded
            lastError = nil
            isBroken = false
            return true
        } catch let error as DecodingError {
            lastError = Self.describe(error)
        } catch {
            lastError = error.localizedDescription
        }
        isBroken = true
        return false
    }

    /// Changes a setting from the menu and writes it back to the file.
    func update(_ change: (inout Config) -> Void) {
        // An edit saved in a text editor a moment ago is picked up, not overwritten.
        if modificationDate() != lastModified { load() }
        var updated = config
        change(&updated)
        config = updated
        do {
            if isBroken { try setAside() }
            try write(config)
            lastError = nil
            isBroken = false
        } catch {
            lastError = error.localizedDescription
        }
        onChange?(config)
    }

    /// Keeps a copy of a file Tiles couldn't read before replacing it: somebody typed that.
    private func setAside() throws {
        guard FileManager.default.fileExists(atPath: Self.file.path) else { return }
        let stamp = Int(Date().timeIntervalSince1970)
        let copy = "config.broken-\(stamp).json"
        try FileManager.default.copyItem(at: Self.file, to: Self.directory.appendingPathComponent(copy))
        onSetAside?(copy)
    }

    private func write(_ config: Config) throws {
        try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try config.encoded().write(to: Self.file, options: .atomic)
        lastModified = modificationDate()
    }

    private func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: Self.file.path))?[.modificationDate] as? Date
    }

    /// macOS tells us when something in the folder changes, so nothing runs in between. Covers editors
    /// that replace the file, editors that write into it, and a file that's really somewhere else.
    private func watch() {
        let folders = Set([Self.directory.resolvingSymlinksInPath(), Self.file.deletingLastPathComponent()].map(\.path))
        guard folders != watched else { return }
        stopWatching()
        watched = folders
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let changed: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<ConfigStore>.fromOpaque(info).takeUnretainedValue().reloadIfChanged()
        }
        stream = FSEventStreamCreate(nil, changed, &context, Array(folders) as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    private func reloadIfChanged() {
        // config.json may have just become a link to somewhere else. Not from inside the watcher's own call.
        DispatchQueue.main.async { [weak self] in self?.watch() }
        guard modificationDate() != lastModified else { return }
        load()
        onChange?(config)
    }

    private static func describe(_ error: DecodingError) -> String {
        func path(_ context: DecodingError.Context) -> String {
            let p = context.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
            return p.isEmpty ? "" : " at \(p)"
        }
        switch error {
        case .dataCorrupted(let c): return "Invalid JSON\(path(c)): \(c.debugDescription)"
        case .keyNotFound(let key, let c): return "Missing \(key.stringValue)\(path(c))"
        case .typeMismatch(_, let c): return "Wrong type\(path(c)): \(c.debugDescription)"
        case .valueNotFound(_, let c): return "Missing value\(path(c))"
        @unknown default: return error.localizedDescription
        }
    }
}
