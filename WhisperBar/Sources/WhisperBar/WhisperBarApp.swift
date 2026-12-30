import SwiftUI
import OSLog

@main
struct WhisperBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings: SettingsStore
    @StateObject private var nativeStore: NativeTranscriptionStore
    @StateObject private var historyStore: HistoryStore
    @StateObject private var nagScheduler: MeetingNagScheduler
    @State private var isInserted = true

    init() {
        let settings = SettingsStore()
        TranscriptLibraryWindowManager.shared.settings = settings
        _settings = StateObject(wrappedValue: settings)
        _nativeStore = StateObject(wrappedValue: NativeTranscriptionStore.shared)
        _historyStore = StateObject(wrappedValue: HistoryStore())
        _nagScheduler = StateObject(wrappedValue: MeetingNagScheduler(
            calendarService: NativeTranscriptionStore.shared.calendarService,
            settings: settings
        ))
    }

    var body: some Scene {
        MenuBarExtra(isInserted: self.$isInserted) {
            NativeMenuContent(
                store: self.nativeStore,
                historyStore: self.historyStore,
                settings: self.settings
            )
        } label: {
            IconView(
                status: self.nativeStore.status,
                progress: self.nativeStore.progress,
                showProgress: self.settings.showProgressInIcon
            )
            .help("WhisperBar")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_: Notification) {
        Logger(subsystem: "com.whisperx.whisperbar", category: "lifecycle")
            .notice("WhisperBar finished launching")
        NotificationManager.shared.requestAuthorization()
        NativeTranscriptionStore.shared.start()
    }

    func application(_: NSApplication, open urls: [URL]) {
        guard let transcriptURL = urls.first else { return }
        if let known = TranscriptHistoryIndex.transcript(matching: transcriptURL) {
            TranscriptLibraryWindowManager.shared.open(selecting: known)
        } else {
            TranscriptPreviewWindowManager.shared.open(fileURL: transcriptURL)
        }
    }

}
