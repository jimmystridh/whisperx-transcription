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
            .filter {
                $0.displayName.localizedCaseInsensitiveContains(self.searchQuery)
                    || $0.originalFilename.localizedCaseInsensitiveContains(self.searchQuery)
                    || $0.manualNotes.localizedCaseInsensitiveContains(self.searchQuery)
            }
            .prefix(self.settings.maxRecentTranscripts)
            .map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AddFilesButton()

            MeetingRecordingSection(
                store: self.store,
                liveTranscriber: self.store.liveMeetingTranscriber
            )

            NativeStatusSection(
                status: self.store.status,
                progress: self.store.progress,
                stage: self.store.currentStage,
                detail: self.store.currentDetail,
                queue: self.store.queue,
                isReady: self.store.isReady,
                warning: self.store.warning,
                audioLevels: self.store.meetingAudioLevels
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
                if !self.historyStore.transcripts.isEmpty {
                    Button("View All") {
                        TranscriptLibraryWindowManager.shared.open()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .help("Browse, read, and edit every transcript")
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

            Button {
                TranscriptLibraryWindowManager.shared.open()
            } label: {
                Label("Transcript Library", systemImage: "books.vertical")
            }
            .buttonStyle(.plain)
            .keyboardShortcut("l", modifiers: [.command])

            if let latest = self.historyStore.transcripts.first, latest.success {
                if latest.speakerCount > 0 {
                    Button {
                        SpeakerReviewWindowManager.shared.open(transcript: latest)
                    } label: {
                        Label("Review Speakers in Latest Transcript", systemImage: "person.wave.2")
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("r", modifiers: [.command])
                }

                Button {
                    self.openLatestTranscript()
                } label: {
                    Label(
                        latest.isDraft ? "Open Latest Live Note" : "Open Latest Meeting Note",
                        systemImage: "note.text"
                    )
                }
                .buttonStyle(.plain)
                .keyboardShortcut("o", modifiers: [.command])
            }

            Button {
                SpeakerReviewWindowManager.shared.chooseManuscript()
            } label: {
                Label("Review a Transcript…", systemImage: "person.text.rectangle")
            }
            .buttonStyle(.plain)
            .keyboardShortcut("r", modifiers: [.command, .shift])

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
                Toggle("Automatically Record Meetings", isOn: Binding(
                    get: { self.store.automaticMeetingRecordingEnabled },
                    set: { self.store.setAutomaticMeetingRecordingEnabled($0) }
                ))
                Toggle("Full-Screen Meeting Alerts", isOn: self.$settings.meetingNagEnabled)

                if self.settings.meetingNagEnabled {
                    Menu("Alert Before Meeting") {
                        ForEach([0, 1, 2, 3, 5, 10], id: \.self) { minutes in
                            Button {
                                self.settings.meetingNagLeadMinutes = minutes
                            } label: {
                                HStack {
                                    Text(
                                        minutes == 0
                                            ? "When the event starts"
                                            : "^[\(minutes) minute](inflect: true) before"
                                    )
                                    if self.settings.meetingNagLeadMinutes == minutes {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }

                CalendarSettingsMenu(
                    store: self.store,
                    service: self.store.calendarService
                )

                Divider()

                Toggle("Speaker Diarization", isOn: Binding(
                    get: { self.store.pipeline.settings.enableDiarization },
                    set: { self.store.pipeline.settings.enableDiarization = $0 }
                ))
                Toggle("Fast Draft Before Final", isOn: Binding(
                    get: { self.store.pipeline.settings.enableFastDraft },
                    set: { self.store.pipeline.settings.enableFastDraft = $0 }
                ))
                Toggle("Automatic Meeting Notes", isOn: Binding(
                    get: { self.store.pipeline.settings.enableAutomaticMeetingNotes },
                    set: { self.store.pipeline.settings.enableAutomaticMeetingNotes = $0 }
                ))

                if self.store.pipeline.settings.enableFastDraft {
                    Menu("Fast Draft Model") {
                        ForEach([WhisperModel.tiny, .base, .small], id: \.self) { model in
                            Button {
                                self.store.pipeline.settings.draftModelName = model.rawValue
                            } label: {
                                HStack {
                                    Text(model.displayName)
                                    if self.store.pipeline.settings.draftModelName == model.rawValue {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }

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
                        Toggle(
                            format == .txt || format == .json
                                ? "\(format.displayName) (Meeting Notes)"
                                : format.displayName,
                            isOn: Binding(
                            get: {
                                format == .txt || format == .json
                                    || self.store.pipeline.settings.outputFormats.contains(format)
                            },
                            set: { enabled in
                                guard format != .txt, format != .json else { return }
                                if enabled {
                                    self.store.pipeline.settings.outputFormats.insert(format)
                                } else if self.store.pipeline.settings.outputFormats.count > 1 {
                                    self.store.pipeline.settings.outputFormats.remove(format)
                                }
                            }
                        ))
                        .disabled(format == .txt || format == .json)
                    }
                }

                Menu("Final Whisper Model") {
                    Button {
                        self.store.pipeline.settings.automaticModelSelection = true
                    } label: {
                        HStack {
                            Text("Automatic (KB-Whisper Small for Swedish)")
                            if self.store.pipeline.settings.automaticModelSelection {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    Divider()

                    ForEach(WhisperModel.allCases, id: \.self) { model in
                        Button {
                            self.store.pipeline.settings.modelName = model.rawValue
                        } label: {
                            HStack {
                                Text(model.displayName)
                                if !self.store.pipeline.settings.automaticModelSelection,
                                   self.store.pipeline.settings.modelName == model.rawValue
                                {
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
        .onReceive(NotificationCenter.default.publisher(for: .transcriptNoteDidChange)) { _ in
            Task { await self.historyStore.refresh() }
        }
    }

    private func openLatestTranscript() {
        guard let latest = self.historyStore.transcripts.first,
              latest.success else { return }
        TranscriptPreviewWindowManager.shared.open(transcript: latest)
    }
}

@MainActor
struct MeetingRecordingSection: View {
    @ObservedObject var store: NativeTranscriptionStore
    @ObservedObject var liveTranscriber: LiveMeetingTranscriber

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch self.store.meetingCapture.state {
            case .stopped:
                Label("Meeting detection off", systemImage: "video.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .monitoring:
                Label("Watching for meetings", systemImage: "video.badge.ellipsis")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case let .starting(target):
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text("Starting \(target.displayName) recording…")
                        .font(.caption)
                }

            case let .recording(target, startedAt):
                HStack {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(.red)
                        .symbolEffect(.pulse)
                    Text("Recording \(target.displayName)")
                        .font(.headline)
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(Self.duration(from: startedAt, to: context.date))
                            .font(.caption)
                            .monospacedDigit()
                    }
                }

                Text(target.windowTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if self.liveTranscriber.draftURL != nil {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.waveform.fill")
                            .foregroundStyle(.orange)
                        Text("Live transcript · \(self.liveTranscriber.excerptCount) excerpts")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Button("Open Note") {
                            if let reference = self.liveTranscriber.noteReference {
                                TranscriptPreviewWindowManager.shared.open(liveReference: reference)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    HStack(spacing: 5) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(self.liveTranscriber.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if self.liveTranscriber.draftURL == nil,
                   let reference = self.liveTranscriber.noteReference
                {
                    Button {
                        TranscriptPreviewWindowManager.shared.open(liveReference: reference)
                    } label: {
                        Label("Take Meeting Notes", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(.plain)
                }

                if let liveError = self.liveTranscriber.lastError {
                    Label(liveError, systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }

                HStack(spacing: 12) {
                    Button {
                        Task { await self.store.stopMeetingRecording() }
                    } label: {
                        Label("Stop and Transcribe", systemImage: "stop.circle.fill")
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        Task { await self.store.abortMeetingRecording() }
                    } label: {
                        Label("Abort", systemImage: "xmark.circle")
                    }
                    .buttonStyle(.plain)
                }

            case let .finishing(target):
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text("Finishing \(target.displayName) recording…")
                        .font(.caption)
                }

            case let .error(message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(3)
                if message.contains("Screen & System Audio") {
                    Button("Open Screen Recording Settings") {
                        Self.openScreenRecordingSettings()
                    }
                    .buttonStyle(.plain)
                }
                Button("Check Permission Now") {
                    self.store.meetingCapture.retryDetection()
                }
                .buttonStyle(.plain)
            }
        }
    }

    private static func duration(from start: Date, to end: Date) -> String {
        let elapsed = max(0, Int(end.timeIntervalSince(start)))
        return String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
    }

    private static func openScreenRecordingSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}

@MainActor
private struct CalendarSettingsMenu: View {
    @ObservedObject var store: NativeTranscriptionStore
    @ObservedObject var service: MeetingCalendarService

    var body: some View {
        Menu("Google Calendar") {
            Label(
                self.service.connectionState.displayText,
                systemImage: self.service.connectionState.isConnected
                    ? "calendar.badge.checkmark"
                    : "calendar.badge.exclamationmark"
            )

            Divider()

            Button("Connect or Refresh") {
                Task { await self.store.requestCalendarAccess() }
            }

            if self.service.connectionState == .denied {
                Button("Open Calendar Privacy Settings") {
                    Self.openCalendarPrivacySettings()
                }
            }

            Button("Open Internet Accounts") {
                Self.openInternetAccounts()
            }
        }
    }

    private static func openCalendarPrivacySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private static func openInternetAccounts() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension"
        ) else { return }
        NSWorkspace.shared.open(url)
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
    var audioLevels = MeetingAudioLevels.silent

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

        case let .recordingMeeting(name):
            HStack {
                Image(systemName: "record.circle.fill")
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse)
                Text("Recording \(name)")
                    .font(.headline)
            }
            Text("Capturing meeting audio and microphone")
                .font(.caption)
                .foregroundStyle(.secondary)
            MeetingAudioLevelMeters(levels: self.audioLevels)
                .padding(.top, 4)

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
        case "draft": "Creating a fast draft..."
        case "draft_ready": "Draft ready; preparing the final transcript..."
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

private struct MeetingAudioLevelMeters: View {
    let levels: MeetingAudioLevels

    var body: some View {
        VStack(spacing: 5) {
            AudioLevelMeter(
                label: "Meeting audio",
                amplitude: self.levels.systemAmplitude,
                color: .green
            )
            AudioLevelMeter(
                label: "Microphone",
                amplitude: self.levels.microphoneAmplitude,
                color: .blue
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Live recording levels")
    }
}

private struct AudioLevelMeter: View {
    let label: String
    let amplitude: Float
    let color: Color

    private var decibels: Double {
        20 * log10(max(Double(self.amplitude), 0.000_001))
    }

    private var normalizedLevel: Double {
        min(1, max(0, (self.decibels + 60) / 60))
    }

    private var levelDescription: String {
        self.normalizedLevel > 0
            ? "\(Int(self.decibels.rounded())) dB"
            : "silent"
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(self.label)
                .font(.caption)
                .frame(width: 88, alignment: .leading)

            ProgressView(value: self.normalizedLevel)
                .progressViewStyle(.linear)
                .tint(self.color)
                .animation(.linear(duration: 0.08), value: self.normalizedLevel)

            Text(self.levelDescription)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 43, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(self.label)
        .accessibilityValue(self.levelDescription)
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
                    self.store.start()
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
