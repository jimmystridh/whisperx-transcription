import SwiftUI

@main
struct WhisperBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings = SettingsStore()
    @StateObject private var nativeStore = NativeTranscriptionStore()
    @StateObject private var historyStore: HistoryStore
    @State private var isInserted = true
    @State private var hasStarted = false

    init() {
        _historyStore = StateObject(wrappedValue: HistoryStore())
    }

    var body: some Scene {
        MenuBarExtra(isInserted: self.$isInserted) {
            NativeMenuContent(
                store: self.nativeStore,
                historyStore: self.historyStore,
                settings: self.settings
            )
            .task {
                await self.startIfNeeded()
            }
        } label: {
            IconView(
                status: self.nativeStore.status,
                progress: self.nativeStore.progress,
                showProgress: self.settings.showProgressInIcon
            )
            .help("WhisperBar")
            .task {
                await self.startIfNeeded()
            }
        }
        .menuBarExtraStyle(.window)
    }

    private func startIfNeeded() async {
        guard !self.hasStarted else { return }
        self.hasStarted = true
        await self.nativeStore.start()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_: Notification) {
        NotificationManager.shared.requestAuthorization()
    }
}
