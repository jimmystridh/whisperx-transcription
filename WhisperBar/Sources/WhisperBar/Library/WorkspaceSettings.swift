import SwiftUI

struct WorkspaceSettings: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var historyStore: HistoryStore
    @ObservedObject var store: NativeTranscriptionStore
    @ObservedObject var pipeline: TranscriptionPipeline
    @AppStorage("capture.showPanel") private var showPanel = true
    @State private var editingWorkflows = false

    var body: some View {
        Form {
            Section("AI workflows") {
                Button("Edit Prompts & Markdown Templates…") { editingWorkflows = true }
                    .sheet(isPresented: $editingWorkflows) { NoteWorkflowEditor() }
                Text("Choose defaults for meetings, diary entries and other recordings, or set a workflow on a recording preset.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Recording") {
                Toggle("Show floating recording controls", isOn: $showPanel)
                ForEach(RecordingKind.allCases) { kind in
                    RetentionPicker(kind: kind)
                }
                Text("Applies to new captures by preset type. Automatic calls use Meeting; manual recordings without a preset use Other. Transcript only removes audio after successful transcription, so playback and reprocessing won’t be available.").font(.caption).foregroundStyle(.secondary)
                Button("Edit Recording Presets…") { store.editPresets() }
                Button("Edit Recording Rules…") { store.openRecordingRules() }
            }
            Section("General & Calendar") {
                Toggle("Notifications", isOn: self.$settings.notificationsEnabled)
                Toggle("Show Progress in Icon", isOn: self.$settings.showProgressInIcon)
                Toggle("Launch at Login", isOn: self.$settings.launchAtLogin)
                Toggle("Automatically Record Meetings", isOn: Binding(
                    get: { self.store.automaticMeetingRecordingEnabled },
                    set: { self.store.setAutomaticMeetingRecordingEnabled($0) }
                ))
                Toggle("Full-Screen Meeting Alerts", isOn: self.$settings.meetingNagEnabled)
                Toggle("Prepare meeting briefings locally", isOn: $settings.briefingsEnabled)
                if settings.briefingsEnabled {
                    Picker("Prepare before start", selection: $settings.briefingMinutes) {
                        ForEach([5, 15, 30, 60, 120], id: \.self) { Text("\($0) minutes").tag($0) }
                    }
                    Text("Uses previous notes and open actions. Briefing content stays inside the workspace.").font(.caption)
                }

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

            }
            Section("Transcription") {
                Toggle("Speaker Diarization", isOn: Binding(
                    get: { self.pipeline.settings.enableDiarization },
                    set: { self.pipeline.settings.enableDiarization = $0 }
                ))
                Toggle("Fast Draft Before Final", isOn: Binding(
                    get: { self.pipeline.settings.enableFastDraft },
                    set: { self.pipeline.settings.enableFastDraft = $0 }
                ))
                Toggle("Automatic Meeting Notes", isOn: Binding(
                    get: { self.pipeline.settings.enableAutomaticMeetingNotes },
                    set: { self.pipeline.settings.enableAutomaticMeetingNotes = $0 }
                ))
                Menu("Recording Workflow") {
                    Button("Recording Presets…") { self.store.editPresets() }
                    Toggle("Automatic Luna Titles & Classification", isOn: Binding(
                        get: { self.pipeline.settings.enableAutomaticRecordingClassification },
                        set: { self.pipeline.settings.enableAutomaticRecordingClassification = $0 }
                    ))
                    Text("Sends new final transcripts to the configured Codex provider and applies matching rules.")
                    Divider()
                    Button("Edit Recording Rules…") {
                        self.store.openRecordingRules()
                    }
                    Button("Edit Rules JSON…") { store.openRecordingRulesJSON() }
                }

                if self.pipeline.settings.enableFastDraft {
                    Menu("Fast Draft Model") {
                        ForEach([WhisperModel.tiny, .base, .small], id: \.self) { model in
                            Button {
                                self.pipeline.settings.draftModelName = model.rawValue
                            } label: {
                                HStack {
                                    Text(model.displayName)
                                    if self.pipeline.settings.draftModelName == model.rawValue {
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
                            self.pipeline.settings.language = language
                        } label: {
                            HStack {
                                Text(language.displayName)
                                if self.pipeline.settings.language == language {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                if self.pipeline.settings.enableDiarization {
                    Menu("Speaker Count") {
                        Button {
                            self.pipeline.settings.numberOfSpeakers = nil
                        } label: {
                            HStack {
                                Text("Automatic")
                                if self.pipeline.settings.numberOfSpeakers == nil {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }

                        ForEach(1 ... 8, id: \.self) { count in
                            Button {
                                self.pipeline.settings.numberOfSpeakers = count
                            } label: {
                                HStack {
                                    Text("\(count)")
                                    if self.pipeline.settings.numberOfSpeakers == count {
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
                                    || self.pipeline.settings.outputFormats.contains(format)
                            },
                            set: { enabled in
                                guard format != .txt, format != .json else { return }
                                if enabled {
                                    self.pipeline.settings.outputFormats.insert(format)
                                } else if self.pipeline.settings.outputFormats.count > 1 {
                                    self.pipeline.settings.outputFormats.remove(format)
                                }
                            }
                        ))
                        .disabled(format == .txt || format == .json)
                    }
                }

                Menu("Final Whisper Model") {
                    Button {
                        self.pipeline.settings.automaticModelSelection = true
                    } label: {
                        HStack {
                            Text("Automatic (KB-Whisper Small for Swedish)")
                            if self.pipeline.settings.automaticModelSelection {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    Divider()

                    ForEach(WhisperModel.allCases, id: \.self) { model in
                        Button {
                            self.pipeline.settings.modelName = model.rawValue
                        } label: {
                            HStack {
                                Text(model.displayName)
                                if !self.pipeline.settings.automaticModelSelection,
                                   self.pipeline.settings.modelName == model.rawValue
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
                            self.pipeline.settings.computeDevice = device
                        } label: {
                            HStack {
                                Text(device.displayName)
                                if self.pipeline.settings.computeDevice == device {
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
            ObsidianSettings()
            PersonalizationSettings()
            Section("Tools") {
                EngineStatusSection(store: store)
                Button("Review a Transcript…") { SpeakerReviewWindowManager.shared.chooseManuscript() }
                Button("Open Transcripts Folder") { NSWorkspace.shared.open(historyStore.transcriptsFolder) }
                Button("Open Incoming Folder") { NSWorkspace.shared.open(historyStore.incomingFolder) }
            }
        }.formStyle(.grouped)
    }
}

private struct RetentionPicker: View {
    let kind: RecordingKind
    @AppStorage private var policy: AudioRetention

    init(kind: RecordingKind) {
        self.kind = kind
        _policy = AppStorage(wrappedValue: .mix, AudioRetention.key(kind))
    }

    var body: some View {
        Picker(kind.displayName, selection: $policy) {
            ForEach(AudioRetention.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
    }
}
