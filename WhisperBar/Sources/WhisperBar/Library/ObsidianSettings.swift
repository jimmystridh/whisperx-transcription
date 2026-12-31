import SwiftUI

@MainActor
final class ObsidianSync: ObservableObject {
    static let shared = ObsidianSync()
    @Published private(set) var settings = VaultSettings()
    @Published private(set) var status: String?
    private let file = AppPaths.live.appSupport.appendingPathComponent("Obsidian.json")
    private let publisher = ObsidianPublisher()
    private var pending: [String: Task<Void, Never>] = [:]

    private init() {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let loaded = try JSONDecoder().decode(VaultSettings.self, from: Data(contentsOf: file))
            try loaded.validate()
            settings = loaded
        } catch { status = error.localizedDescription }
    }

    func configure(_ scope: RecordingPrivacy, destination: VaultSettings.Destination?) {
        var next = settings
        next[scope] = destination
        do {
            try next.validate()
            if let destination { _ = try VaultSettings.vault(destination.url) }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
            pending.values.forEach { $0.cancel() }
            pending.removeAll()
            settings = next
            status = nil
        } catch { status = error.localizedDescription }
    }

    func changed(_ name: String) {
        guard settings.work?.automatic == true || settings.personal?.automatic == true else { return }
        pending[name]?.cancel()
        pending[name] = Task {
            do {
                try await Task.sleep(for: .seconds(1))
                if try await publisher.publish(name, settings: settings, manual: false) != nil {
                    status = "Updated Obsidian at \(Date.now.formatted(date: .omitted, time: .shortened))"
                }
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
            if !Task.isCancelled { pending[name] = nil }
        }
    }

    func publish(_ name: String, to scope: RecordingPrivacy, destination: VaultSettings.Destination) async throws {
        guard settings[scope] == destination else { throw VaultError.invalidVault }
        var confirmed = VaultSettings()
        confirmed[scope] = destination
        pending.removeValue(forKey: name)?.cancel()
        _ = try await publisher.publish(name, settings: confirmed, manual: true)
    }
}

struct ObsidianSettings: View {
    @ObservedObject private var sync = ObsidianSync.shared

    var body: some View {
        Section("Obsidian") {
            ForEach([RecordingPrivacy.work, .private]) { scope in
                HStack {
                    Text(scope.displayName)
                    Spacer()
                    if let destination = sync.settings[scope] {
                        Text(destination.url.lastPathComponent).help(destination.url.path)
                        Toggle("Auto-publish", isOn: Binding(get: { destination.automatic }, set: {
                            sync.configure(scope, destination: .init(url: destination.url, automatic: $0))
                        }))
                        Button("Disconnect") { sync.configure(scope, destination: nil) }
                    } else {
                        Button("Choose Vault…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.allowsMultipleSelection = false
                            panel.message = "Select the \(scope.displayName) Obsidian vault"
                            if panel.runModal() == .OK, let url = panel.url {
                                sync.configure(scope, destination: .init(url: url.resolvingSymlinksInPath()))
                            }
                        }
                    }
                }
            }
            Text("Publishes saved notes, people, decisions and daily entries under WhisperBar/ in separate vaults. Auto-publish starts with future changes. Audio, raw transcripts, local-only and unclassified recordings are excluded. Disconnecting leaves existing pages intact.")
                .font(.caption).foregroundStyle(.secondary)
            if let status = sync.status { Text(status).font(.caption) }
        }
    }
}

struct ObsidianPublishButton: View {
    @ObservedObject var store: TranscriptDetailStore
    @ObservedObject private var sync = ObsidianSync.shared
    @State private var confirming = false
    @State private var message: String?

    var body: some View {
        if let scope = store.recordingClassification?.privacy, let destination = sync.settings[scope] {
            Button { confirming = true } label: {
                Label("Publish to Obsidian", systemImage: "book.closed").labelStyle(.iconOnly)
            }
            .help("Publish to the \(scope.displayName) Obsidian vault")
            .disabled(store.localOnly || store.isDraft || (store.notes.isEmpty && store.generatedMeetingNotes.isEmpty))
            .confirmationDialog("Publish notes and linked pages to \(scope.displayName) — \(destination.url.path)?",
                                isPresented: $confirming, titleVisibility: .visible) {
                Button("Publish to Obsidian") {
                    store.saveNoteNow()
                    if let error = store.noteSaveError { message = error; return }
                    Task {
                        do {
                            try await sync.publish(store.reference.baseName, to: scope, destination: destination)
                            message = "Published to \(destination.url.lastPathComponent)/WhisperBar."
                        } catch { message = error.localizedDescription }
                    }
                }
            }
            .alert("Obsidian", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(message ?? "") }
        }
    }
}
