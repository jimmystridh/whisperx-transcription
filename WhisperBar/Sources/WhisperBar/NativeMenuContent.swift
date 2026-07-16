import AppKit
import SwiftUI

@MainActor
struct NativeMenuContent: View {
    @ObservedObject var store: NativeTranscriptionStore
    @ObservedObject var historyStore: HistoryStore
    @ObservedObject var settings: SettingsStore

    @State private var searchQuery = ""

    private var filteredTranscripts: [Transcript] {
        guard !self.searchQuery.isEmpty else {
            return Array(self.historyStore.transcripts.prefix(self.settings.maxRecentTranscripts))
        }
        return self.historyStore.transcripts
            .filter { $0.originalFilename.localizedCaseInsensitiveContains(self.searchQuery) }
            .prefix(self.settings.maxRecentTranscripts)
            .map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AddFilesButton()

            NativeStatusSection(
                status: self.store.status,
                progress: self.store.progress,
                stage: self.store.currentStage,
                detail: self.store.currentDetail,
                queue: self.store.queue,
                isReady: self.store.isReady,
                warning: self.store.warning
            )

            Divider()

            HStack {
                Text("Recent Transcripts")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
                if self.historyStore.transcripts.count > 3 {
                    Text("\(self.historyStore.transcripts.count)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6)
                        .background(Capsule().fill(.quaternary))
                }
            }

            if self.historyStore.transcripts.count > 3 {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    TextField("Search transcripts...", text: self.$searchQuery)
                        .textFieldStyle(.plain)
                        .font(.caption)
                    if !self.searchQuery.isEmpty {
                        Button {
                            self.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 4).fill(.quaternary))
            }

            if self.historyStore.transcripts.isEmpty {
                Text("No transcripts yet")
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 4)
            } else if self.filteredTranscripts.isEmpty {
                Text("No matching transcripts")
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 4)
            } else {
                ForEach(self.filteredTranscripts) { transcript in
                    TranscriptRow(transcript: transcript)
                }
            }

            Divider()

            EngineStatusSection(store: self.store)

            Divider()

            if let latest = self.historyStore.transcripts.first, latest.success {
                Button {
                    self.openLatestTranscript()
                } label: {
                    Label("Open Latest Transcript", systemImage: "doc.text")
                }
                .buttonStyle(.plain)
                .keyboardShortcut("o", modifiers: [.command])
            }

            Button {
                NSWorkspace.shared.open(self.historyStore.transcriptsFolder)
            } label: {
                Label("Open Transcripts Folder", systemImage: "folder")
            }
            .buttonStyle(.plain)
            .keyboardShortcut("t", modifiers: [.command, .shift])

            Button {
                NSWorkspace.shared.open(self.historyStore.incomingFolder)
            } label: {
                Label("Open Incoming Folder", systemImage: "tray.and.arrow.down")
            }
            .buttonStyle(.plain)
            .keyboardShortcut("i", modifiers: [.command, .shift])

            Divider()

            Menu("Settings") {
                Toggle("Notifications", isOn: self.$settings.notificationsEnabled)
                Toggle("Show Progress in Icon", isOn: self.$settings.showProgressInIcon)
                Toggle("Launch at Login", isOn: self.$settings.launchAtLogin)

                Divider()

                Toggle("Speaker Diarization", isOn: Binding(
                    get: { self.store.pipeline.settings.enableDiarization },
                    set: { self.store.pipeline.settings.enableDiarization = $0 }
                ))

                Menu("Language") {
                    ForEach(TranscriptionLanguage.allCases, id: \.self) { language in
                        Button {
                            self.store.pipeline.settings.language = language
                        } label: {
                            HStack {
                                Text(language.displayName)
                                if self.store.pipeline.settings.language == language {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                if self.store.pipeline.settings.enableDiarization {
                    Menu("Speaker Count") {
                        Button {
                            self.store.pipeline.settings.numberOfSpeakers = nil
                        } label: {
                            HStack {
                                Text("Automatic")
                                if self.store.pipeline.settings.numberOfSpeakers == nil {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }

                        ForEach(1 ... 8, id: \.self) { count in
                            Button {
                                self.store.pipeline.settings.numberOfSpeakers = count
                            } label: {
                                HStack {
                                    Text("\(count)")
                                    if self.store.pipeline.settings.numberOfSpeakers == count {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }

                Menu("Output Formats") {
                    ForEach(OutputFormat.allCases, id: \.self) { format in
                        Toggle(format.displayName, isOn: Binding(
                            get: { self.store.pipeline.settings.outputFormats.contains(format) },
                            set: { enabled in
                                if enabled {
                                    self.store.pipeline.settings.outputFormats.insert(format)
                                } else if self.store.pipeline.settings.outputFormats.count > 1 {
                                    self.store.pipeline.settings.outputFormats.remove(format)
                                }
                            }
                        ))
                    }
                }

                Menu("Whisper Model") {
                    ForEach(WhisperModel.allCases, id: \.self) { model in
                        Button {
                            self.store.pipeline.settings.modelName = model.rawValue
                        } label: {
                            HStack {
                                Text(model.displayName)
                                if self.store.pipeline.settings.modelName == model.rawValue {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Menu("Compute Device") {
                    ForEach(ComputeDevice.allCases, id: \.self) { device in
                        Button {
                            self.store.pipeline.settings.computeDevice = device
                        } label: {
                            HStack {
                                Text(device.displayName)
                                if self.store.pipeline.settings.computeDevice == device {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                if self.settings.debugMenuEnabled {
                    Divider()
                    Button("Reload History") {
                        Task { await self.historyStore.refresh() }
                    }
                }
            }
            .buttonStyle(.plain)

            Button("Quit WhisperBar") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minWidth: 300, alignment: .leading)
        .foregroundStyle(.primary)
        .onChange(of: self.store.historyRevision) {
            Task { await self.historyStore.refresh() }
        }
    }

    private func openLatestTranscript() {
        guard let latest = self.historyStore.transcripts.first,
              latest.success else { return }

        let transcriptURL = URL(fileURLWithPath: latest.transcriptPath)
        NSWorkspace.shared.open(transcriptURL)
    }
}

@MainActor
struct NativeStatusSection: View {
    let status: TranscriptionStatus
    let progress: Double
    let stage: String?
    let detail: String?
    let queue: [String]
    var isReady: Bool = true
    let warning: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !self.isReady {
                HStack {
                    Image(systemName: "gear.badge.xmark")
                        .foregroundStyle(.orange)
                    Text("Engine Initializing...")
                        .font(.headline)
                }
                Text("Loading transcription models")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                self.statusContent
            }

            if !self.queue.isEmpty {
                Divider()
                NativeQueueSection(queue: self.queue)
            }

            if let warning, !warning.isEmpty {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(3)
            }
        }
    }

    @ViewBuilder
    private var statusContent: some View {
        switch self.status {
        case .idle, .disconnected:
            HStack {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Ready")
                    .font(.headline)
            }
            Text("Drop audio files into incoming folder")
                .font(.caption)
                .foregroundStyle(.secondary)

        case let .transcribing(filename, stage):
            HStack {
                Image(systemName: "waveform")
                    .symbolEffect(.variableColor.iterative.reversing)
                    .foregroundStyle(.blue)
                Text("Transcribing")
                    .font(.headline)
            }

            Text(filename)
                .lineLimit(1)
                .truncationMode(.middle)

            HStack {
                ProgressView(value: self.progress, total: 100)
                    .progressViewStyle(.linear)
                    .animation(nil, value: self.progress)

                Text("\(Int(self.progress))%")
                    .font(.caption)
                    .monospacedDigit()
                    .contentTransition(.identity)
            }

            if let detail = self.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(self.stageDescription(stage))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case let .error(message):
            HStack {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Error")
                    .font(.headline)
            }
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
    }

    private func stageDescription(_ stage: String) -> String {
        switch stage {
        case "loading": "Loading audio..."
        case "detecting": "Detecting language..."
        case "transcribing": "Transcribing speech..."
        case "post_processing": "Processing results..."
        case "diarization": "Identifying speakers..."
        case "saving": "Saving output..."
        case "cancelled": "Cancelled"
        default: stage.capitalized
        }
    }
}

@MainActor
struct EngineStatusSection: View {
    @ObservedObject var store: NativeTranscriptionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: self.store.isReady ? "circle.fill" : "circle")
                    .foregroundStyle(self.store.isReady ? .green : .secondary)
                    .font(.caption)
                Text(self.store.isReady ? "Native Engine Active" : "Engine Inactive")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if self.store.isReady {
                HStack(spacing: 12) {
                    if self.store.pipeline.isProcessing {
                        Button {
                            self.store.cancelCurrent()
                        } label: {
                            Label("Cancel Current", systemImage: "xmark.circle")
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        Task { await self.store.stop() }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(.plain)
                }
            } else if self.store.isStopping {
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text("Stopping engine…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button {
                    Task { await self.store.start() }
                } label: {
                    Label("Start Engine", systemImage: "play.fill")
                }
                .buttonStyle(.plain)
            }
        }
    }
}

@MainActor
struct NativeQueueSection: View {
    let queue: [String]
    @State private var isExpanded: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    self.isExpanded.toggle()
                }
            } label: {
                HStack {
                    Image(systemName: "list.bullet")
                        .foregroundStyle(.blue)
                    Text("Queue")
                        .font(.caption)
                    Text("\(self.queue.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .background(Capsule().fill(.quaternary))
                    Spacer()
                    Image(systemName: self.isExpanded ? "chevron.up" : "chevron.down")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
            }
            .buttonStyle(.plain)

            if self.isExpanded {
                ForEach(Array(self.queue.prefix(5).enumerated()), id: \.offset) { index, filename in
                    HStack {
                        Text("\(index + 1).")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .frame(width: 16, alignment: .trailing)
                        Text(filename)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                    }
                    .padding(.leading, 4)
                }

                if self.queue.count > 5 {
                    Text("... and \(self.queue.count - 5) more")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 20)
                }
            }
        }
    }
}
