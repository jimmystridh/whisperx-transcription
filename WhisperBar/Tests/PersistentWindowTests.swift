import AppKit
import Testing

@testable import WhisperBar

@Suite
@MainActor
struct PersistentWindowTests {
    @Test
    func transcriptWindowDoesNotHideOrCapItsHeight() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        _ = PersistentAppWindowController(window: window)

        #expect(!window.hidesOnDeactivate)
        #expect(window.collectionBehavior.contains(.participatesInCycle))
        #expect(window.maxSize.height > 100_000)
    }
}
