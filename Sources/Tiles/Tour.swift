import AppKit
import SwiftUI
import TilesCore

/// The welcome tour: a few short pages shown on first launch, and any time from the menu.
final class Tour: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func show(config: Config, perform: @escaping (Command) -> Void) {
        let view = TourView(accent: Color(nsColor: NSColor(hex: config.theme.hex) ?? .controlAccentColor),
                            pages: TourPage.all(config), perform: perform, close: { [weak self] in self?.window?.close() })
        let window = self.window ?? {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.level = .floating // stays above the windows it's teaching you to arrange
            w.delegate = self
            return w
        }()
        self.window = window
        window.contentViewController = NSHostingController(rootView: view)
        window.setContentSize(NSSize(width: 520, height: 430))
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { self.window = nil } // after macOS is done with it
    }
}

private struct TourPage {
    let symbol: String
    let title: String
    let text: String
    var tryLabel: String?
    var tryCommand: Command?

    /// The keys are the ones set now, not the ones Tiles came with.
    static func all(_ config: Config) -> [TourPage] {
        func text(_ key: String, _ commands: Command...) -> String {
            String(format: NSLocalizedString(key, comment: "Tour"), arguments: commands.map { config.label(for: $0) })
        }
        return [
            TourPage(symbol: "rectangle.split.2x2.fill", title: "Welcome to Tiles",
                     text: text("Tiles arranges your windows for you. Open a few apps and they snap into a tidy grid, with nothing overlapping. Close one and the rest fill the gap.")),
            TourPage(symbol: "rectangle.split.3x1.fill", title: "Change the layout",
                     text: text("Press %@ to flip between layouts: side by side, a grid, one big window in the middle, and more. (⌃ is Control, ⌥ is Option.)", .nextLayout),
                     tryLabel: "Try the next layout", tryCommand: .nextLayout),
            TourPage(symbol: "arrow.left.arrow.right", title: "Move around",
                     text: text("⌃⌥ + an arrow key jumps to the window on that side. Add ⇧ Shift to move the window itself. Or drag one window onto another and they swap.")),
            TourPage(symbol: "display.2", title: "Plug in, unplug, carry on",
                     text: text("Tiles remembers your windows separately for each set of screens. Unplug and your laptop view comes back. Plug in and your desk does. Name them in Tiles → Setups.")),
            TourPage(symbol: "square.stack.3d.up.fill", title: "More room with desktops",
                     text: text("%@ gives you a second, empty desktop for other work, and %@ brings you back. %@ sends the window you're in over there.",
                                .workspace(2), .workspace(1), .moveToWorkspace(2))),
            TourPage(symbol: "rectangle.stack.fill", title: "Tabs and zoom",
                     text: text("Hold ⌥ Option and drop one window onto another: they share a tile, with a tab each. %@ zooms out to show every window, and %@ zooms back in.",
                                .zoomOut, .zoomIn)),
            TourPage(symbol: "checkmark.seal.fill", title: "You're all set",
                     text: text("Forgot a shortcut? Press %@ any time for the list. Would rather place windows yourself? Choose Snap mode in Tiles → General.", .showShortcuts),
                     tryLabel: "Show the shortcuts", tryCommand: .showShortcuts),
        ]
    }
}

private struct TourView: View {
    let accent: Color
    let pages: [TourPage]
    let perform: (Command) -> Void
    let close: () -> Void
    @State private var index = 0

    var body: some View {
        let page = pages[index]
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            Image(systemName: page.symbol)
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 96, height: 96)
                .background(LinearGradient(colors: [accent, accent.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 24))
            Text(LocalizedStringKey(page.title)).font(.title.bold())
            Text(page.text)
                .font(.title3)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 36)
            if let label = page.tryLabel, let command = page.tryCommand {
                Button(LocalizedStringKey(label)) { perform(command) }.controlSize(.large)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Back") { index -= 1 }.opacity(index == 0 ? 0 : 1).disabled(index == 0)
                Spacer()
                HStack(spacing: 7) {
                    ForEach(pages.indices, id: \.self) { i in
                        Circle().fill(i == index ? accent : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                    }
                }
                Spacer()
                if index < pages.count - 1 {
                    Button("Next") { index += 1 }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") { close() }.keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
            .padding(20)
        }
        .frame(width: 520, height: 430)
        .tint(accent)
        .animation(.easeInOut(duration: 0.2), value: index)
    }
}
