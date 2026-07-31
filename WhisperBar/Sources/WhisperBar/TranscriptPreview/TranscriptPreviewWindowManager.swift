import AppKit
import SwiftUI

@MainActor
final class TranscriptPreviewWindowManager {
    static let shared = TranscriptPreviewWindowManager()

    private var windowController: PersistentAppWindowController?

    func open(transcript: Transcript) {
        do {
            try self.open(store: TranscriptPreviewStore(transcript: transcript))
        } catch {
            self.showError(error)
        }
    }

    func open(fileURL: URL) {
        do {
            try self.open(store: TranscriptPreviewStore(fileURL: fileURL))
        } catch {
            self.showError(error)
        }
    }

    func open(liveReference: TranscriptNoteReference) {
        do {
            try self.open(store: TranscriptPreviewStore(liveReference: liveReference))
        } catch {
            self.showError(error)
        }
    }

    private func open(store: TranscriptPreviewStore) throws {
        let window = NSWindow(
            contentViewController: NSHostingController(
                rootView: TranscriptPreviewView(store: store)
            )
        )
        window.title = "Meeting Note — \(store.title)"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.minSize = NSSize(width: 900, height: 600)
        window.setContentSize(NSSize(width: 1120, height: 760))
        window.center()
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("TranscriptPreviewWindow")

        self.windowController?.close()
        let windowController = PersistentAppWindowController(window: window)
        self.windowController = windowController
        windowController.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "This meeting note can’t be opened"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}
