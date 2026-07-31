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
    @Published private(set) var meetingAudioLevels = MeetingAudioLevels.silent
    @Published private(set) var automaticMeetingRecordingEnabled: Bool

    let pipeline: TranscriptionPipeline
    private(set) var fileWatcher: NativeFileWatcher!
    private(set) var meetingCapture: MeetingCaptureCoordinator!
    private(set) var meetingRecorder: MeetingAudioRecorder!
    private(set) var liveMeetingTranscriber: LiveMeetingTranscriber!
    let modelManager: ModelManager
    let calendarService: MeetingCalendarService
    private let automaticMeetingNotesCoordinator: AutomaticMeetingNotesCoordinator

    private var cancellables = Set<AnyCancellable>()
    private var recordingNotificationReference: TranscriptNoteReference?
    private var activeRecordingTarget: MeetingCaptureTarget?
    private var activeRecordingStartedAt: Date?
    private let logger = Logger(subsystem: "com.whisperx.whisperbar", category: "lifecycle")

    init(paths: AppPaths = .live) {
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
            guard let self, self.pipeline.settings.enableAutomaticMeetingNotes else { return }
            self.automaticMeetingNotesCoordinator.generateIfNeeded(for: transcript)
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
        self.meetingRecorder = meetingRecorder
        self.meetingCapture = MeetingCaptureCoordinator(
            detector: MeetingDetector(),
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
                if let meetingName = self.activeMeetingName {
                    self.status = .recordingMeeting(meetingName)
                } else if self.pipeline.isProcessing, let currentFile = self.pipeline.currentFile {
                    self.status = .transcribing(
                        filename: currentFile.lastPathComponent,
                        stage: self.currentStage ?? "loading"
                    )
                } else if let error = self.pipeline.error {
                    self.status = .error(error)
                } else if let meetingError = self.meetingCaptureError {
                    self.status = .error(meetingError)
                } else {
                    self.status = .idle
                }
            }
            .store(in: &self.cancellables)

        self.calendarService.$connectionState
            .sink { [weak self] state in
                guard let self, state.isConnected else { return }
                self.enrichActiveRecordingFromCalendar()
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
    }

    func start() {
        guard !self.isReady, !self.isStopping else { return }
        self.logger.notice("Starting native transcription services")
        do {
            try self.fileWatcher.startWatching()
            self.isReady = true
            self.logger.notice("Incoming file watcher started")
            if self.automaticMeetingRecordingEnabled {
                self.meetingCapture.startMonitoring()
            }
            Task { await self.calendarService.requestAccessIfNeeded() }
        } catch {
            self.logger.error("Failed to start native services: \(error.localizedDescription, privacy: .public)")
            self.status = .error("Failed to start file watcher: \(error.localizedDescription)")
        }
    }

    func stop() async {
        guard !self.isStopping else { return }
        self.isStopping = true
        self.fileWatcher.stopWatching()
        await self.meetingCapture.stopMonitoring(deliverRecording: false)
        self.pipeline.cancelAll()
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
        if let title = self.liveMeetingTranscriber.calendarContext?.title,
           !title.isEmpty
        {
            return title
        }
        return switch self.meetingCapture.state {
        case let .starting(target), let .recording(target, _), let .finishing(target):
            target.displayName
        case .stopped, .monitoring, .error:
            nil
        }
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
            self.enrichActiveRecordingFromCalendar()

        case .finishing, .monitoring, .stopped, .error:
            if let reference = self.recordingNotificationReference {
                NotificationManager.shared.dismissRecordingNotification(reference: reference)
            }
            self.recordingNotificationReference = nil
            self.activeRecordingTarget = nil
            self.activeRecordingStartedAt = nil

        case .starting:
            break
        }
    }

    private func enrichActiveRecordingFromCalendar() {
        guard let target = self.activeRecordingTarget,
              let startedAt = self.activeRecordingStartedAt,
              let reference = self.liveMeetingTranscriber.noteReference
        else {
            return
        }

        let context = self.calendarService.meetingContext(for: target, at: startedAt)
        if let context {
            self.liveMeetingTranscriber.applyCalendarContext(context)
        }
        let participantNames = context?.participants
            .filter { !$0.isCurrentUser && $0.status != "Declined" }
            .map(\.displayName) ?? []
        NotificationManager.shared.notifyRecordingStarted(
            reference: reference,
            meetingName: context?.title ?? target.displayName,
            participantNames: participantNames
        )
        self.recordingNotificationReference = reference
    }
}
