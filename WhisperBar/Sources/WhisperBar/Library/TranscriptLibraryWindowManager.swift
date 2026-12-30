import AppKit
import SwiftUI

@MainActor
final class TranscriptLibraryWindowManager {
    static let shared = TranscriptLibraryWindowManager()

    private var windowController: PersistentAppWindowController?
    private var historyStore: HistoryStore?
    private let selection = TranscriptLibrarySelection()
    var settings: SettingsStore?

    func openWorkspace(_ section: WorkspaceSection = .inbox, prep: UpcomingCalendarEvent? = nil) {
        selection.section = section
        selection.prep = prep
        show()
    }

    func open(selecting transcript: Transcript? = nil) {
        self.open(selectingID: transcript?.id)
    }

    func open(selectingID transcriptID: String?) {
        selection.section = .library
        selection.prep = nil
        if let transcriptID {
            self.selection.focus(transcriptID: transcriptID)
        }
        show()
    }

    private func show() {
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
                rootView: WorkspaceView(
                    historyStore: historyStore,
                    selection: self.selection,
                    settings: settings ?? SettingsStore()
                )
            )
        )
        window.title = "WhisperBar"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.minSize = NSSize(width: 1100, height: 620)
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
