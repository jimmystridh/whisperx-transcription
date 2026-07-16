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
        let connection = DaemonConnection()
        _historyStore = StateObject(wrappedValue: HistoryStore(connection: connection))
    }

    var body: some Scene {
        MenuBarExtra("WB", isInserted: self.$isInserted) {
            NativeMenuContent(
                store: self.nativeStore,
                historyStore: self.historyStore,
                settings: self.settings
            )
            .task {
                guard !self.hasStarted else { return }
                self.hasStarted = true
                print("[WhisperBarApp] Starting native transcription store...")
                await self.nativeStore.start()
                print("[WhisperBarApp] Native store started, isReady: \(self.nativeStore.isReady)")
            }
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarIconView: View {
    @ObservedObject var store: NativeTranscriptionStore
    @State private var hasTriggeredStart = false

    var body: some View {
        Label("WhisperBar", systemImage: "waveform")
            .labelStyle(.iconOnly)
            .task {
                guard !self.hasTriggeredStart else { return }
                self.hasTriggeredStart = true
                print("[MenuBarIconView] Icon appeared, starting store...")
                await self.store.start()
                print("[MenuBarIconView] Store started, isReady: \(self.store.isReady)")
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_: Notification) {
        NotificationManager.shared.requestAuthorization()
    }
}
