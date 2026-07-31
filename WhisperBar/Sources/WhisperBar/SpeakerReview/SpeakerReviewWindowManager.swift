import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class SpeakerReviewWindowManager {
    static let shared = SpeakerReviewWindowManager()

    private var windowController: NSWindowController?

    func open(transcript: Transcript) {
        let recordedURL = URL(fileURLWithPath: transcript.transcriptPath)
        let fallbackURL = AppPaths.live.transcripts
            .appendingPathComponent("\(transcript.sourceDisplayName).txt")
        let sourceURL = FileManager.default.fileExists(atPath: recordedURL.path)
            ? recordedURL
            : fallbackURL
        self.open(fileURL: sourceURL)
    }

    func chooseManuscript() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Transcript to Review"
        panel.message = "Select a transcript JSON file or one of its TXT, SRT, VTT, or TSV companions."
        panel.prompt = "Review Speakers"
        panel.directoryURL = AppPaths.live.transcripts
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [
            .json,
            .plainText,
            UTType(filenameExtension: "srt"),
            UTType(filenameExtension: "vtt"),
            UTType(filenameExtension: "tsv"),
        ].compactMap { $0 }

        guard panel.runModal() == .OK, let url = panel.url else { return }
        self.open(fileURL: url)
    }

    func open(fileURL: URL) {
        do {
            let store = try SpeakerReviewStore(fileURL: fileURL)
            let rootView = SpeakerReviewView(store: store)
            let hostingController = NSHostingController(rootView: rootView)
            let window = NSWindow(contentViewController: hostingController)
            window.title = "Review Speakers — \(store.title)"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.minSize = NSSize(width: 850, height: 560)
            window.setContentSize(NSSize(width: 1080, height: 720))
            window.center()
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("SpeakerReviewWindow")

            self.windowController?.close()
            let windowController = NSWindowController(window: window)
            self.windowController = windowController
            windowController.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
        } catch {
            self.showError(error)
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "This transcript can’t be reviewed"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
