import AppKit

@MainActor
final class PersistentAppWindowController: NSWindowController, NSWindowDelegate {
    private var isPresented = false

    override init(window: NSWindow?) {
        super.init(window: window)
        window?.delegate = self
        window?.hidesOnDeactivate = false
        window?.collectionBehavior.insert(.participatesInCycle)
        window?.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("PersistentAppWindowController does not support coder initialization")
    }

    override func showWindow(_ sender: Any?) {
        if !self.isPresented {
            self.isPresented = true
            PersistentAppWindowLifecycle.windowDidOpen()
        }
        super.showWindow(sender)
        self.window?.makeKeyAndOrderFront(sender)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_: Notification) {
        guard self.isPresented else { return }
        self.isPresented = false
        PersistentAppWindowLifecycle.windowDidClose()
    }
}

@MainActor
private enum PersistentAppWindowLifecycle {
    private static var openWindowCount = 0

    static func windowDidOpen() {
        if self.openWindowCount == 0 {
            NSApp.setActivationPolicy(.regular)
        }
        self.openWindowCount += 1
    }

    static func windowDidClose() {
        self.openWindowCount = max(0, self.openWindowCount - 1)
        if self.openWindowCount == 0 {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
