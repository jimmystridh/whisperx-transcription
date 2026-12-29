import AppKit
import SwiftUI

@MainActor
final class TranscriptLibraryWindowManager {
    static let shared = TranscriptLibraryWindowManager()

    private var windowController: PersistentAppWindowController?
    private var historyStore: HistoryStore?
    private let selection = TranscriptLibrarySelection()

    func open(selecting transcript: Transcript? = nil) {
        self.open(selectingID: transcript?.id)
    }

    func open(selectingID transcriptID: String?) {
        if let transcriptID {
            self.selection.focus(transcriptID: transcriptID)
        }

        if let windowController {
            if let historyStore = self.historyStore {
                Task { await historyStore.refresh() }
            }
            windowController.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let historyStore = self.historyStore ?? HistoryStore(includeArchive: true)
        self.historyStore = historyStore

        let window = NSWindow(
            contentViewController: NSHostingController(
                rootView: TranscriptLibraryView(
                    historyStore: historyStore,
                    selection: self.selection,
                    pipeline: NativeTranscriptionStore.shared.pipeline
                )
            )
        )
        window.title = "Transcript Library"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.minSize = NSSize(width: 980, height: 620)
        window.setContentSize(NSSize(width: 1240, height: 780))
        window.center()
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("TranscriptLibraryWindow")

        let windowController = PersistentAppWindowController(window: window)
        self.windowController = windowController
        windowController.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
