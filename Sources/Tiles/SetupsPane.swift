import AppKit
import SwiftUI
import TilesCore

/// One view for each set of screens: what Tiles brings back when you plug in or unplug.
struct SetupsPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let now = model.scenes.first { $0.id == model.currentSetup }
        let others = model.scenes.filter { $0.id != model.currentSetup }
        Form {
            Section {
                HStack(spacing: 18) {
                    Image(systemName: "laptopcomputer")
                    Image(systemName: "arrow.left.arrow.right").font(.title3)
                    Image(systemName: "display.2")
                }
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(model.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .accessibilityHidden(true)
                Toggle("Bring my windows back when I plug in or unplug", isOn: $model.config.autoRestoreScenes)
            } footer: {
                Footnote("Tiles remembers your windows separately for each set of screens. Unplug and your laptop view comes back. Plug in again and your desk view does.")
            }
            Section {
                if let now {
                    SetupCard(model: model, saved: now).id(now.id) // other screens, other card
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.currentTitle).font(.headline)
                        Text("Nothing remembered yet. Arrange some windows and Tiles picks it up a few seconds later.").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Save This View") { model.saveScene() }
                    Button("Put Windows Back") { model.perform(.restoreScene) }.disabled(now == nil)
                }
            } header: {
                Text("Your screens right now")
            } footer: {
                Footnote("Save This View keeps your windows exactly as they are now, even if you move things around later. Tiles stores which apps go where, never what's in them.")
            }
            if !others.isEmpty {
                Section {
                    ForEach(others) { SetupCard(model: model, saved: $0) }
                } header: {
                    Text("Your other setups")
                }
            }
        }
    }
}

/// One set of screens: a small picture of each, the name, and how it comes back.
private struct SetupCard: View {
    @ObservedObject var model: SettingsModel
    let saved: SettingsModel.SavedScene
    @State private var draft = ""
    @State private var confirming = false
    @FocusState private var editing: Bool

    private var isCurrent: Bool { saved.id == model.currentSetup }

    /// The Mac's own screen first.
    private var screens: [(key: String, value: SceneDisplay)] {
        saved.scene.displays.sorted {
            ($0.value.isBuiltIn == true ? 0 : 1, $0.value.name ?? "", $0.key) < ($1.value.isBuiltIn == true ? 0 : 1, $1.value.name ?? "", $1.key)
        }
    }

    private var apps: [String] {
        var seen = Set<String>()
        return screens.flatMap(\.value.apps).filter { seen.insert($0).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Name", text: $draft, prompt: Text(editing ? saved.scene.title : " "))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(.headline)
                    .focused($editing)
                    .onSubmit { editing = false }
                    // Saved as you type, so nothing is lost if you quit or unplug halfway.
                    .onChange(of: draft) { if editing, $0 != (saved.scene.name ?? "") { model.renameScene(saved.id, to: $0) } }
                    // The automatic name is its name too, so not in grey as if something were missing.
                    .overlay(alignment: .leading) {
                        if draft.isEmpty, !editing { Text(saved.scene.title).font(.headline).allowsHitTesting(false) }
                    }
                    .help("Click to rename")
                if !editing {
                    Button { editing = true } label: { Image(systemName: "pencil") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Rename \(saved.scene.title)")
                }
                Spacer()
                if !isCurrent {
                    Button { confirming = true } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Forget this setup")
                        .accessibilityLabel("Forget \(saved.scene.title)")
                }
            }
            HStack(alignment: .bottom, spacing: 16) {
                ForEach(screens, id: \.key) { _, screen in
                    VStack(spacing: 5) {
                        picture(screen)
                        Text(screen.name ?? NSLocalizedString("Display", comment: "A screen whose name isn't known")).font(.caption).lineLimit(1)
                        Text(LocalizedStringKey(screen.layout.displayName)).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 170)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                ForEach(apps.prefix(12), id: \.self) { id in
                    if let app = AppInfo.find(id) {
                        Image(nsImage: app.icon).resizable().frame(width: 20, height: 20).help(app.name).accessibilityLabel(app.name)
                    }
                }
                if apps.count > 12 { Text(verbatim: "+\(apps.count - 12)").font(.caption).foregroundStyle(.secondary) }
            }
            Picker("Comes back", selection: Binding(
                get: { saved.scene.isLocked == true },
                set: { model.lockScene(saved.id, $0) }
            )) {
                Text("The way I last left it").tag(false)
                Text("The way I saved it").tag(true)
            }
            .fixedSize()
        }
        .padding(.vertical, 6)
        .onAppear { draft = saved.scene.name ?? "" }
        .onChange(of: saved.scene.name) { if !editing { draft = $0 ?? "" } }
        .confirmationDialog("Forget this setup?", isPresented: $confirming) {
            Button("Forget", role: .destructive) { model.deleteScene(saved.id) }
        } message: {
            Text("Your windows stay where they are. Tiles starts over the next time you use these screens.")
        }
    }

    private func picture(_ screen: SceneDisplay) -> some View {
        let area = screen.isBuiltIn == true ? Rect(x: 0, y: 0, width: 1512, height: 945) : Rect(x: 0, y: 0, width: 1920, height: 1080)
        // Tiles on the desktop that was showing; windows sharing a tile count once.
        let count = screen.slots.map { slots in
            slots.filter { $0.sharesTileWith == nil && ($0.workspace ?? 1) == (screen.workspace ?? 1) }.count
        } ?? screen.apps.count
        var parameters = LayoutParameters(innerGap: 24, outerGap: 24, maxTiles: 12)
        parameters.masterRatio = screen.masterRatio
        parameters.masterCount = screen.masterCount
        return LayoutPreview(kind: screen.layout, area: area, count: count, parameters: parameters, accent: model.accent)
            .frame(height: 84)
    }
}

/// An app's name and icon from its bundle ID.
enum AppInfo {
    private static var known: [String: (name: String, icon: NSImage)?] = [:]

    static func find(_ id: String?) -> (name: String, icon: NSImage)? {
        guard let id, !id.isEmpty else { return nil }
        if let hit = known[id] { return hit }
        let found = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { url in
            (name: FileManager.default.displayName(atPath: url.path), icon: NSWorkspace.shared.icon(forFile: url.path))
        }
        known[id] = .some(found)
        return found
    }
}
