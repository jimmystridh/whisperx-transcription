import AppKit
import Combine
import Foundation
import OSLog

@MainActor
final class NativeTranscriptionStore: ObservableObject {
    static let shared = NativeTranscriptionStore()

    @Published var status: TranscriptionStatus = .idle
    @Published var progress: Double = 0
    @Published var currentFilename: String?
    @Published var currentStage: String?
    @Published var currentDetail: String?
    @Published var queue: [String] = []
    @Published var isReady = false
    @Published var isStopping = false
    @Published var historyRevision = 0
    @Published var warning: String?
    @Published private(set) var preferences = RecordingPreferences.saved
    private let shortcut = RecordingShortcut()
    private let presetWindow = WorkflowWindow()
    private let rulesWindow = WorkflowWindow()
    private let recoveryWindow = WorkflowWindow()
    @Published private(set) var recoveries: [CaptureRecovery] = []
    @Published private(set) var meetingAudioLevels = MeetingAudioLevels.silent
    @Published private(set) var automaticMeetingRecordingEnabled: Bool

    let pipeline: TranscriptionPipeline
    private(set) var fileWatcher: NativeFileWatcher!
    private(set) var meetingCapture: MeetingCaptureCoordinator!
    private(set) var meetingRecorder: MeetingAudioRecorder!
    private(set) var liveMeetingTranscriber: LiveMeetingTranscriber!
    let modelManager: ModelManager
    let calendarService: MeetingCalendarService
    let browserMeetingBridge = BrowserMeetingBridge()
    private let automaticMeetingNotesCoordinator: AutomaticMeetingNotesCoordinator
    private let recordingWorkflow: RecordingWorkflowCoordinator
    private let paths: AppPaths

    private var cancellables = Set<AnyCancellable>()
    private var recordingNotificationReference: TranscriptNoteReference?
    private var activeRecordingTarget: MeetingCaptureTarget?
    private var activeRecordingStartedAt: Date?
    private var appliedMeetingIdentity: MeetingIdentity?
    private let logger = Logger(subsystem: "com.whisperx.whisperbar", category: "lifecycle")

    init(paths: AppPaths = .live) {
        self.paths = paths
        self.recordingWorkflow = paths.projectRoot == AppPaths.live.projectRoot
            ? .shared : RecordingWorkflowCoordinator(paths: paths)
        self.automaticMeetingRecordingEnabled = UserDefaults.standard.object(
            forKey: "automaticMeetingRecordingEnabled"
        ) as? Bool ?? true
        let modelManager = ModelManager(paths: paths)
        let pipeline = TranscriptionPipeline(modelManager: modelManager, paths: paths)
        let calendarService = MeetingCalendarService()
        let automaticMeetingNotesCoordinator = AutomaticMeetingNotesCoordinator(paths: paths)
        self.modelManager = modelManager
        self.pipeline = pipeline
        self.calendarService = calendarService
        self.automaticMeetingNotesCoordinator = automaticMeetingNotesCoordinator
        let liveAudioBuffer = LiveMeetingAudioBuffer()
        let liveMeetingTranscriber = LiveMeetingTranscriber(
            modelManager: modelManager,
            paths: paths,
            audioBuffer: liveAudioBuffer,
            settingsProvider: { [weak pipeline] in
                pipeline?.settings ?? PipelineSettings()
            }
        )
        self.liveMeetingTranscriber = liveMeetingTranscriber

        self.fileWatcher = NativeFileWatcher(directory: paths.incoming) { [weak self] url in
            self?.pipeline.enqueue(url)
        }
        self.pipeline.onFileFinished = { [weak self] url, success in
            if success {
                self?.fileWatcher.markAsProcessed(url)
            } else {
                self?.fileWatcher.markAsFailed(url)
            }
        }
        self.pipeline.onHistoryChanged = { [weak self] in
            self?.historyRevision += 1
        }
        self.pipeline.onFinalTranscript = { [weak self] transcript in
            if self?.paths.projectRoot == AppPaths.live.projectRoot, let reference = Self.noteReference(for: transcript) {
                ObsidianSync.shared.changed(reference.baseName)
            }
            guard let self, self.pipeline.settings.enableAutomaticMeetingNotes else { return }
            if self.pipeline.settings.enableAutomaticRecordingClassification {
                guard let reference = Self.noteReference(for: transcript),
                      TranscriptNoteRepository(paths: self.paths).loadIfExists(baseName: reference.baseName)?
                          .recordingClassification != nil else { return }
            }
            self.automaticMeetingNotesCoordinator.generateIfNeeded(for: transcript)
        }
        self.pipeline.onNewRecordingFinalized = { [weak self] transcript, archive in
            guard let self else { return }
            let classify = self.pipeline.settings.enableAutomaticRecordingClassification
            guard let reference = Self.noteReference(for: transcript) else {
                if classify { self.pipeline.warning = "Recording saved, but Luna needs a structured final transcript." }
                return
            }
            guard let note = try? TranscriptNoteRepository(paths: paths).load(reference: reference),
                  !note.localOnly, classify || note.recordingPreset?.applyRules == true else { return }
            let language = MeetingNotesLanguage.defaultLanguage(forTranscriptLanguage: transcript.language)
            let generateNotes = self.pipeline.settings.enableAutomaticMeetingNotes
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.recordingWorkflow.processNewRecording(
                        reference: reference, archivedURL: archive, language: language,
                        automaticallyGenerateNotes: generateNotes && classify, classify: classify
                    )
                } catch is CancellationError {
                    return
                } catch {
                    self.pipeline.warning = "Recording saved, but its workflow needs attention: \(error.localizedDescription)"
                }
            }
        }
        automaticMeetingNotesCoordinator.onNotesChanged = { [weak self] in
            self?.historyRevision += 1
        }
        automaticMeetingNotesCoordinator.onFailure = { [weak pipeline] message in
            pipeline?.warning = "Transcript ready, but automatic meeting notes failed: \(message)"
        }
        liveMeetingTranscriber.onDraftChanged = { [weak self] in
            self?.historyRevision += 1
        }
        let meetingRecorder = MeetingAudioRecorder(
            paths: paths,
            liveAudioBuffer: liveAudioBuffer,
            liveTranscriber: liveMeetingTranscriber
        )
        let browserMeetingBridge = self.browserMeetingBridge
        meetingRecorder.microphoneStateProvider = { [weak browserMeetingBridge] target in
            MeetingMicrophoneState.forTarget(target, reports: browserMeetingBridge?.reports ?? [])
        }
        self.meetingRecorder = meetingRecorder
        self.meetingCapture = MeetingCaptureCoordinator(
            detector: MeetingDetector(browserReports: { [weak browserMeetingBridge] in
                browserMeetingBridge?.reports ?? []
            }),
            recorder: meetingRecorder
        ) { [weak self] recordingURL in
            self?.pipeline.enqueue(recordingURL)
        }

        self.setupObservers()
    }

    private func setupObservers() {
        Publishers.CombineLatest3(
            self.pipeline.$isProcessing,
            self.pipeline.$currentFile,
            self.pipeline.$error
        )
        .sink { [weak self] isProcessing, currentFile, error in
            guard let self else { return }
            if let meetingName = self.activeMeetingName {
                self.status = .recordingMeeting(meetingName)
                self.currentFilename = nil
            } else if isProcessing, let currentFile {
                self.status = .transcribing(
                    filename: currentFile.lastPathComponent,
                    stage: self.currentStage ?? "loading"
                )
                self.currentFilename = currentFile.lastPathComponent
            } else if let error {
                self.status = .error(error)
                self.currentFilename = nil
            } else if let meetingError = self.meetingCaptureError {
                self.status = .error(meetingError)
                self.currentFilename = nil
            } else {
                self.status = .idle
                self.currentFilename = nil
                self.progress = 0
                self.currentStage = nil
                self.currentDetail = nil
            }
        }
        .store(in: &self.cancellables)

        self.pipeline.$progress
            .sink { [weak self] progress in
                guard let self, let progress else { return }
                self.progress = progress.percent
                self.currentStage = progress.stage
                self.currentDetail = progress.detail
                if let meetingName = self.activeMeetingName {
                    self.status = .recordingMeeting(meetingName)
                } else {
                    self.status = progress.stage == "error"
                        ? .error(progress.detail)
                        : .transcribing(filename: progress.filename, stage: progress.stage)
                }
            }
            .store(in: &self.cancellables)

        self.meetingCapture.$state
            .sink { [weak self] state in
                guard let self else { return }
                self.handleMeetingStateChange(state)
                if let meetingName = Self.activeMeetingName(
                    captureTarget: state.target,
                    meetingName: self.liveMeetingTranscriber.meetingName,
                    calendarTitle: self.liveMeetingTranscriber.calendarContext?.title
                ) {
                    self.status = .recordingMeeting(meetingName)
                } else if self.pipeline.isProcessing, let currentFile = self.pipeline.currentFile {
                    self.status = .transcribing(
                        filename: currentFile.lastPathComponent,
                        stage: self.currentStage ?? "loading"
                    )
                } else if let error = self.pipeline.error {
                    self.status = .error(error)
                } else if case let .error(meetingError) = state {
                    self.status = .error(meetingError)
                } else {
                    self.status = .idle
                }
            }
            .store(in: &self.cancellables)

        self.calendarService.$connectionState
            .sink { [weak self] state in
                guard let self, state.isConnected else { return }
                self.enrichActiveRecording()
            }
            .store(in: &self.cancellables)

        self.pipeline.$processingQueue
            .map { $0.map(\.lastPathComponent) }
            .assign(to: &self.$queue)

        Publishers.CombineLatest(
            self.pipeline.$warning,
            self.meetingCapture.$warning
        )
        .map { pipelineWarning, meetingWarning in
            pipelineWarning ?? meetingWarning
        }
        .assign(to: &self.$warning)

        self.meetingRecorder.$audioLevels
            .assign(to: &self.$meetingAudioLevels)

        self.browserMeetingBridge.$reports
            .sink { [weak self] reports in
                guard let self else { return }
                if let target = self.meetingRecorder.currentTarget {
                    self.meetingRecorder.updateMicrophone(.forTarget(target, reports: reports))
                }
                if let target = self.activeRecordingTarget,
                   self.meetingIdentity(for: target, reports: reports) != self.appliedMeetingIdentity
                {
                    self.enrichActiveRecording(reports: reports)
                }
            }
            .store(in: &self.cancellables)
    }

    func start() {
        guard !self.isReady, !self.isStopping else { return }
        self.logger.notice("Starting native transcription services")
        recoveries = CaptureRecovery.scan(paths: paths)
        do {
            try self.fileWatcher.startWatching()
            self.pipeline.resumeQueue()
            self.isReady = true
            if !shortcut.setEnabled(preferences.shortcutPreset != nil) {
                pipeline.warning = "Could not register ⌃⌥⌘R. Check other apps’ shortcuts."
            }
            self.logger.notice("Incoming file watcher started")
            self.browserMeetingBridge.start()
            if self.automaticMeetingRecordingEnabled {
                self.meetingCapture.startMonitoring()
            }
            Task { await self.calendarService.requestAccessIfNeeded() }
        } catch {
            self.logger.error("Failed to start native services: \(error.localizedDescription, privacy: .public)")
            self.status = .error("Failed to start file watcher: \(error.localizedDescription)")
        }
    }

    func showRecovery() {
        recoveryWindow.show("Recording Recovery") { RecoveryView(store: self) }
    }

    func recover(_ recording: CaptureRecovery) async throws {
        guard recoveries.contains(where: { $0.id == recording.id }) else { return }
        let url = try await recording.recover(paths: paths)
        recoveries.removeAll { $0.id == recording.id }
        pipeline.enqueue(url)
    }

    func openRecordingRules() {
        rulesWindow.show("Recording Rules") {
            RecordingRulesEditor(paths: paths, onClose: rulesWindow.close)
        }
    }

    func openRecordingRulesJSON() {
        do {
            let url = try RecordingRuleSet.prepareFile(paths: self.paths)
            let workspace = NSWorkspace.shared
            if let editor = workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
                workspace.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
                    guard let error else { return }
                    Task { @MainActor in
                        self?.pipeline.warning = "Could not open recording rules: \(error.localizedDescription)"
                    }
                }
            } else if !workspace.open(url) {
                throw CocoaError(.fileReadUnknown)
            }
        } catch {
            self.pipeline.warning = "Could not open recording rules: \(error.localizedDescription)"
        }
    }

    private static func noteReference(for transcript: Transcript) -> TranscriptNoteReference? {
        guard let artifacts = try? TranscriptArtifacts.resolve(
            startingAt: URL(fileURLWithPath: transcript.transcriptPath)
        ) else { return nil }
        return TranscriptNoteReference(transcript: transcript, artifacts: artifacts)
    }

    func stop() async {
        guard !self.isStopping else { return }
        self.isStopping = true
        _ = shortcut.setEnabled(false)
        self.fileWatcher.stopWatching()
        self.browserMeetingBridge.stop()
        await self.meetingCapture.stopMonitoring(deliverRecording: false)
        self.pipeline.suspendQueue()
        self.isReady = false
        await self.pipeline.releaseModelsAfterCurrentJobStops()
        self.isStopping = false
    }

    func cancelCurrent() {
        self.pipeline.cancelCurrent()
    }

    func setAutomaticMeetingRecordingEnabled(_ enabled: Bool) {
        guard self.automaticMeetingRecordingEnabled != enabled else { return }
        self.automaticMeetingRecordingEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "automaticMeetingRecordingEnabled")

        guard self.isReady else { return }
        if enabled {
            self.meetingCapture.startMonitoring()
        } else {
            Task { @MainActor [weak self] in
                await self?.meetingCapture.stopMonitoring()
            }
        }
    }

    func editPresets() {
        presetWindow.show("Recording Presets") {
            RecordingPresetsView(store: self, preferences: preferences, dismiss: presetWindow.close)
        }
    }

    func savePresets(_ value: RecordingPreferences) throws {
        try RecordingPreset.validate(value.presets)
        let data = try JSONEncoder().encode(value)
        guard shortcut.setEnabled(value.shortcutPreset != nil) else {
            throw NSError(domain: "WhisperBar", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Could not register ⌃⌥⌘R. Check other apps’ shortcuts."
            ])
        }
        UserDefaults.standard.set(data, forKey: "recordingPreferences")
        preferences = value
    }

    func togglePresetRecording() {
        guard let preset = preferences.shortcutPreset else { return }
        if case let .recording(target, _) = meetingCapture.state {
            guard target.manualOptions?.preset?.id == preset.id else { NSSound.beep(); return }
            Task { await stopMeetingRecording() }
        } else if meetingCapture.currentTarget == nil {
            startPreset(preset)
        }
    }

    func startPreset(_ preset: RecordingPreset) {
        do {
            try RecordingPreset.validate([preset])
            let mic = try preset.microphone(in: MicrophoneDevices.inputDevices())
            startManualRecording(microphone: mic, includeSystemAudio: preset.includeSystemAudio, preset: preset)
        } catch {
            pipeline.warning = error.localizedDescription
            NSSound.beep()
        }
    }

    func startManualRecording(microphone: MicrophoneDevice?, includeSystemAudio: Bool, preset: RecordingPreset? = nil) {
        guard self.isReady, !self.isStopping else { return }
        Task { @MainActor [weak self] in
            guard let self, self.isReady, !self.isStopping else { return }
            await self.meetingCapture.startManualRecording(
                microphone: microphone,
                includeSystemAudio: includeSystemAudio, preset: preset
            )
        }
    }

    func stopMeetingRecording() async {
        await self.meetingCapture.stopRecording()
    }

    func abortMeetingRecording() async {
        await self.meetingCapture.abortRecording()
    }

    func requestCalendarAccess() async {
        await self.calendarService.requestAccessIfNeeded()
    }

    func requestStatus() async {}

    private var activeMeetingName: String? {
        Self.activeMeetingName(
            captureTarget: self.meetingCapture.currentTarget,
            meetingName: self.liveMeetingTranscriber.meetingName,
            calendarTitle: self.liveMeetingTranscriber.calendarContext?.title
        )
    }

    nonisolated static func activeMeetingName(
        captureTarget: MeetingCaptureTarget?,
        meetingName: String? = nil,
        calendarTitle: String?
    ) -> String? {
        guard let captureTarget else { return nil }
        if captureTarget.isManual { return captureTarget.displayName }
        return [meetingName, calendarTitle]
            .compactMap(\.self)
            .first { !$0.isEmpty }
            ?? captureTarget.displayName
    }

    private var meetingCaptureError: String? {
        if case let .error(message) = self.meetingCapture.state {
            return message
        }
        return nil
    }

    private func handleMeetingStateChange(_ state: MeetingCaptureState) {
        switch state {
        case let .recording(target, startedAt):
            guard self.activeRecordingTarget?.meetingIdentity != target.meetingIdentity
                    || self.activeRecordingStartedAt != startedAt
            else {
                return
            }
            self.activeRecordingTarget = target
            self.activeRecordingStartedAt = startedAt
            CapturePanel.shared.show(recorder: meetingRecorder) { [weak self] in
                Task { await self?.stopMeetingRecording() }
            }
            self.enrichActiveRecording()

        case .finishing, .monitoring, .stopped, .error:
            CapturePanel.shared.hide()
            if case .error = state, !meetingRecorder.isRecording { recoveries = CaptureRecovery.scan(paths: paths) }
            if let reference = self.recordingNotificationReference {
                NotificationManager.shared.dismissRecordingNotification(reference: reference)
            }
            self.recordingNotificationReference = nil
            self.activeRecordingTarget = nil
            self.activeRecordingStartedAt = nil
            self.appliedMeetingIdentity = nil

        case .starting:
            break
        }
    }

    private func meetingIdentity(
        for target: MeetingCaptureTarget,
        reports: [BrowserMeetReport]
    ) -> MeetingIdentity? {
        MeetingIdentity.googleMeet(
            target: target,
            report: BrowserMeetMatcher.callReport(for: target, in: reports)
        )
    }

    private func enrichActiveRecording(reports: [BrowserMeetReport]? = nil) {
        guard let target = self.activeRecordingTarget,
              !target.isManual,
              let startedAt = self.activeRecordingStartedAt,
              let reference = self.liveMeetingTranscriber.noteReference
        else {
            return
        }

        let identity = self.meetingIdentity(for: target, reports: reports ?? self.browserMeetingBridge.reports)
        self.appliedMeetingIdentity = identity
        if let meetingName = identity?.meetingName {
            self.liveMeetingTranscriber.applyMeetingName(meetingName)
        }
        let context = self.calendarService.meetingContext(for: target, at: startedAt, identity: identity)
        if let context {
            self.liveMeetingTranscriber.applyCalendarContext(context)
        }
        let participantNames = context?.participants
            .filter { !$0.isCurrentUser && $0.status != "Declined" }
            .map(\.displayName) ?? []
        NotificationManager.shared.notifyRecordingStarted(
            reference: reference,
            meetingName: identity?.meetingName ?? context?.title ?? target.displayName,
            participantNames: participantNames
        )
        self.recordingNotificationReference = reference
    }
}
