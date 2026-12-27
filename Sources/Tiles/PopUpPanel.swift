import AppKit

/// A small floating window that takes the keyboard without making Tiles the active app, so closing it
/// leaves you exactly where you were. It goes away on Esc or a click anywhere else, and takes its
/// contents with it.
final class PopUpPanel: NSPanel {
    var onClose: (() -> Void)?
    private var isClosing = false

    init(size: NSSize? = nil, title: String = "", bare: Bool = false, content: NSViewController) {
        super.init(contentRect: .zero,
                   styleMask: bare ? [.titled, .fullSizeContentView, .nonactivatingPanel]
                                   : [.titled, .closable, .hudWindow, .utilityWindow, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        self.title = title
        if bare {
            titleVisibility = .hidden
            titlebarAppearsTransparent = true
            isMovableByWindowBackground = true
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                standardWindowButton(button)?.isHidden = true
            }
        }
        isFloatingPanel = true
        hidesOnDeactivate = false // Tiles isn't the active app to begin with
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentViewController = content
        setContentSize(size ?? content.view.fittingSize)
        center()
        makeKeyAndOrderFront(nil)
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func resignKey() {
        super.resignKey()
        close()
    }

    override func close() {
        guard !isClosing else { return } // closing also gives up the keyboard
        isClosing = true
        super.close()
        let closed = onClose
        DispatchQueue.main.async { closed?() } // the owner lets go of us, so not while macOS is mid-close
    }
}
