import AppKit
import SwiftUI

/// A short message at the top of the screen that fades by itself: your windows came back, a setup was
/// saved. Never takes clicks or the keyboard, and never shows for ordinary clicking around.
final class Notice {
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(_ title: String, _ text: String = "") {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        hideWork?.cancel()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        // A fixed, see-through space with the message at its top: measuring the text first put it at
        // the wrong height, because macOS answers before the lines have wrapped.
        let size = NSSize(width: 420, height: 180), area = screen.visibleFrame
        let view = NSHostingView(rootView: NoticeView(title: title, text: text).frame(width: size.width, height: size.height, alignment: .top))
        view.sizingOptions = []
        panel.contentView = view
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.maxY - size.height - 10, width: size.width, height: size.height),
                       display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "\(title). \(text)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        let work = DispatchWorkItem { [weak self] in self?.fade() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (text.isEmpty ? 1.8 : 5), execute: work)
    }

    private func fade() {
        guard let panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: { panel.orderOut(nil) })
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .transient, .fullScreenAuxiliary]
        return panel
    }
}

private struct NoticeView: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            if !text.isEmpty {
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 360, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.1)))
        .fixedSize(horizontal: text.isEmpty, vertical: true)
    }
}
