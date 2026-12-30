import AVFoundation
import Foundation

@MainActor
final class ModelReleaseScheduler {
    private let delay: Duration
    private let release: @MainActor @Sendable () async -> Void
    private var task: Task<Void, Never>?

    init(
        delay: Duration,
        release: @escaping @MainActor @Sendable () async -> Void
    ) {
        self.delay = delay
        self.release = release
    }

    func schedule() {
        self.cancel()
        let delay = self.delay
        let release = self.release

        self.task = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            await release()
            guard !Task.isCancelled else { return }
            self?.task = nil
        }
    }

    func cancel() {
        self.task?.cancel()
        self.task = nil
    }

    func releaseNow() async {
        self.cancel()
        await self.release()
    }

    deinit {
        self.task?.cancel()
    }
}

struct PipelineProgress: Sendable {
    let stage: String
    let percent: Double
    let detail: String
    let filename: String
}

enum TranscriptReprocessingError: LocalizedError {
    case alreadyQueued
    case missingOutputPath
    case sourceRecordingNotFound(String)

    var errorDescription: String? {
        switch self {
        case .alreadyQueued:
            "This meeting is already queued or being transcribed."
        case .missingOutputPath:
            "This meeting does not have a transcript path to replace."
        case let .sourceRecordingNotFound(filename):
            "The archived recording “\(filename)” could not be found."
        }
    }
}

struct PipelineSettings: Codable, Sendable {
    var enableDiarization = true
    var enableFastDraft = true
    var enableAutomaticMeetingNotes = true
    var enableAutomaticRecordingClassification = false
    var outputFormats = Set(OutputFormat.allCases)
    var numberOfSpeakers: Int?
    var computeDevice = ComputeDevice.automatic
    var modelName = WhisperModel.largeV3Turbo.rawValue {
        didSet { self.automaticModelSelection = false }
    }
    var automaticModelSelection = true
    var draftModelName = WhisperModel.base.rawValue
    var language = TranscriptionLanguage.automatic

    enum CodingKeys: String, CodingKey {
        case enableDiarization
        case enableFastDraft
        case enableAutomaticMeetingNotes
        case enableAutomaticRecordingClassification
        case outputFormats
        case numberOfSpeakers
        case computeDevice
        case modelName
        case automaticModelSelection
        case draftModelName
        case language
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.enableDiarization = try container.decodeIfPresent(
            Bool.self,
            forKey: .enableDiarization
        ) ?? true
        self.enableFastDraft = try container.decodeIfPresent(
            Bool.self,
            forKey: .enableFastDraft
        ) ?? true
        self.enableAutomaticMeetingNotes = try container.decodeIfPresent(
            Bool.self,
            forKey: .enableAutomaticMeetingNotes
        ) ?? true
        self.enableAutomaticRecordingClassification = try container.decodeIfPresent(
            Bool.self, forKey: .enableAutomaticRecordingClassification
        ) ?? false
        self.outputFormats = try container.decodeIfPresent(
            Set<OutputFormat>.self,
            forKey: .outputFormats
        ) ?? Set(OutputFormat.allCases)
        self.numberOfSpeakers = try container.decodeIfPresent(
            Int.self,
            forKey: .numberOfSpeakers
        )
        self.computeDevice = try container.decodeIfPresent(
            ComputeDevice.self,
            forKey: .computeDevice
        ) ?? .automatic
        self.modelName = try container.decodeIfPresent(
            String.self,
            forKey: .modelName
        ) ?? WhisperModel.largeV3Turbo.rawValue
        self.automaticModelSelection = try container.decodeIfPresent(
            Bool.self,
            forKey: .automaticModelSelection
        ) ?? true
        self.draftModelName = try container.decodeIfPresent(
            String.self,
            forKey: .draftModelName
        ) ?? WhisperModel.base.rawValue
        self.language = try container.decodeIfPresent(
            TranscriptionLanguage.self,
            forKey: .language
        ) ?? .automatic
    }
}

@MainActor
final class TranscriptionPipeline: ObservableObject {
    static let modelIdleTimeout = Duration.seconds(30)

    @Published var isProcessing = false
    @Published var currentFile: URL?
    @Published var progress: PipelineProgress?
    @Published var lastResult: AppTranscriptionResult?
    @Published var error: String?
    @Published var warning: String?
    @Published private(set) var processingQueue: [URL] = []
    @Published var settings: PipelineSettings {
        didSet { self.persistSettings() }
    }

    var onFileFinished: ((_ url: URL, _ success: Bool) -> Void)?
    var onHistoryChanged: (() -> Void)?
    var onFinalTranscript: ((Transcript) -> Void)?
    var onNewRecordingFinalized: ((Transcript, URL?) -> Void)?

    private let engine: any NativeTranscriptionEngine
    private let diarizationEngine: DiarizationEngine
    private let modelManager: ModelManager
    private let paths: AppPaths
    private let noteRepository: TranscriptNoteRepository
    private let modelReleaseScheduler: ModelReleaseScheduler
    private var queuedJobs: [QueuedTranscriptionJob] = []
    private var queuedPaths = Set<String>()
    private var workerTask: Task<Void, Never>?
    private var currentJobTask: Task<Void, Error>?

    init(
        modelManager: ModelManager,
        paths: AppPaths = .live,
        modelIdleTimeout: Duration = TranscriptionPipeline.modelIdleTimeout,
        engine providedEngine: (any NativeTranscriptionEngine)? = nil
    ) {
        let engine = providedEngine ?? WhisperKitEngine(modelManager: modelManager)
        let diarizationEngine = DiarizationEngine(paths: paths)

        self.modelManager = modelManager
        self.paths = paths
        self.noteRepository = TranscriptNoteRepository(paths: paths)
        self.engine = engine
        self.diarizationEngine = diarizationEngine
        self.modelReleaseScheduler = ModelReleaseScheduler(delay: modelIdleTimeout) {
            await diarizationEngine.unloadModels()
            guard !Task.isCancelled else { return }
            await engine.unloadModel()
        }
        self.settings = Self.loadSettings()
        try? paths.createRuntimeDirectories()
    }

    func enqueue(_ url: URL) {
        _ = self.enqueue(
            QueuedTranscriptionJob(
                sourceURL: url,
                settings: nil,
                historyID: nil,
                baseName: nil,
                originalFilename: nil,
                allowsDraft: true,
                preservesSource: false
            )
        )
    }

    func reprocess(
        _ transcript: Transcript,
        model: WhisperModel,
        language: TranscriptionLanguage
    ) throws {
        let outputURL = URL(fileURLWithPath: transcript.transcriptPath)
        let baseName = outputURL.deletingPathExtension().lastPathComponent
        guard !transcript.transcriptPath.isEmpty, !baseName.isEmpty else {
            throw TranscriptReprocessingError.missingOutputPath
        }

        let sourceURL = try self.archivedRecording(for: transcript)
        var reprocessingSettings = self.settings
        reprocessingSettings.modelName = model.rawValue
        reprocessingSettings.automaticModelSelection = false
        reprocessingSettings.language = language
        reprocessingSettings.enableFastDraft = false

        guard self.enqueue(
            QueuedTranscriptionJob(
                sourceURL: sourceURL,
                settings: reprocessingSettings,
                historyID: transcript.id,
                baseName: baseName,
                originalFilename: transcript.originalFilename,
                allowsDraft: false,
                preservesSource: true
            )
        ) else {
            throw TranscriptReprocessingError.alreadyQueued
        }
    }

    @discardableResult
    private func enqueue(_ job: QueuedTranscriptionJob) -> Bool {
        let normalizedURL = job.sourceURL.standardizedFileURL
        let path = normalizedURL.path
        guard path != self.currentFile?.standardizedFileURL.path,
              !self.queuedPaths.contains(path)
        else {
            return false
        }

        self.modelReleaseScheduler.cancel()
        self.queuedPaths.insert(path)
        self.processingQueue.append(normalizedURL)
        self.queuedJobs.append(job.withSourceURL(normalizedURL))
        self.startWorkerIfNeeded()
        return true
    }

    func enqueue(_ urls: [URL]) {
        urls.forEach(self.enqueue)
    }

    var queueCount: Int {
        self.processingQueue.count
    }

    func cancelCurrent() {
        self.currentJobTask?.cancel()
    }

    func cancelAll() {
        self.processingQueue.removeAll()
        self.queuedJobs.removeAll()
        self.queuedPaths.removeAll()
        self.currentJobTask?.cancel()
    }

    func releaseModelsAfterCurrentJobStops() async {
        _ = await self.currentJobTask?.result
        await self.modelReleaseScheduler.releaseNow()
    }

    private func startWorkerIfNeeded() {
        guard self.workerTask == nil else { return }
        self.workerTask = Task { @MainActor [weak self] in
            await self?.runQueue()
        }
    }

    private func runQueue() async {
        while !self.queuedJobs.isEmpty {
            let queuedJob = self.queuedJobs.removeFirst()
            let url = queuedJob.sourceURL
            if !self.processingQueue.isEmpty {
                self.processingQueue.removeFirst()
            }
            self.queuedPaths.remove(url.standardizedFileURL.path)
            self.isProcessing = true
            self.currentFile = url
            self.error = nil
            self.warning = nil
            var jobSettings = queuedJob.settings ?? self.settings
            let intake: RecordingIntake?
            let capture: CaptureLink?
            do {
                intake = queuedJob.preservesSource ? nil : try RecordingIntake.read(for: url)
                capture = queuedJob.preservesSource || intake != nil ? nil : try CaptureLink.read(for: url, repository: noteRepository)
                if let intake {
                    let reference = TranscriptNoteReference(documentID: intake.documentID, baseName: intake.baseName,
                                                            originalFilename: url.lastPathComponent, paths: paths)
                    let note = try noteRepository.load(reference: reference)
                    guard note.documentID == intake.documentID, note.recordingPreset == intake.preset,
                          note.archivedRecordingPath == nil, note.discardedOriginal == nil else {
                        throw RecordingPreset.PresetError.missingPolicy
                    }
                    jobSettings.language = intake.preset.language
                }
            } catch {
                self.handleFailure(error, sourceURL: url, historyID: UUID().uuidString)
                self.onFileFinished?(url, false)
                self.currentFile = nil
                self.clearProgressFile()
                continue
            }
            let liveDraft = queuedJob.historyID == nil
                ? self.existingLiveDraft(for: url)
                : nil
            let historyID = queuedJob.historyID ?? intake?.documentID ?? capture?.documentID ?? liveDraft?.historyID ?? UUID().uuidString

            let job = Task { @MainActor in
                try await self.process(
                    url,
                    settings: jobSettings,
                    historyID: historyID,
                    liveDraft: liveDraft?.historyID == historyID ? liveDraft : nil,
                    baseNameOverride: queuedJob.baseName ?? intake?.baseName ?? capture?.baseName,
                    originalFilenameOverride: queuedJob.originalFilename,
                    allowsDraft: queuedJob.allowsDraft,
                    preservesSource: queuedJob.preservesSource
                )
            }
            self.currentJobTask = job

            do {
                try await job.value
                if !queuedJob.preservesSource {
                    if intake != nil { try? FileManager.default.removeItem(at: RecordingIntake.marker(for: url)) }
                    if capture != nil { try? FileManager.default.removeItem(at: url.appendingPathExtension("capture")) }
                    self.onFileFinished?(url, true)
                }
            } catch is CancellationError {
                self.recordProcessingIssueIfOutputExists(
                    historyID: historyID,
                    message: "Final transcription was cancelled."
                )
                self.updateProgress(
                    stage: "cancelled",
                    percent: 0,
                    detail: "Cancelled",
                    filename: url.lastPathComponent
                )
                if !queuedJob.preservesSource {
                    self.onFileFinished?(url, false)
                }
            } catch {
                self.handleFailure(error, sourceURL: url, historyID: historyID)
                if !queuedJob.preservesSource {
                    self.onFileFinished?(url, false)
                }
            }

            self.currentJobTask = nil
            self.currentFile = nil
            self.clearProgressFile()
        }

        self.isProcessing = false
        self.progress = nil
        self.workerTask = nil
        self.modelReleaseScheduler.schedule()
    }

    private func process(
        _ url: URL,
        settings: PipelineSettings,
        historyID: String,
        liveDraft: LiveDraftHandoff?,
        baseNameOverride: String?,
        originalFilenameOverride: String?,
        allowsDraft: Bool,
        preservesSource: Bool
    ) async throws {
        let filename = url.lastPathComponent
        let historySourceURL = url.deletingLastPathComponent().appendingPathComponent(
            originalFilenameOverride ?? filename
        )
        self.updateProgress(stage: "loading", percent: 0, detail: "Preparing", filename: filename)
        let asset = AVURLAsset(url: url)
        let duration = try? await asset.load(.duration).seconds
        try Task.checkCancellation()
        let notificationDuration = duration.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
        NotificationManager.shared.notifyStarted(
            filename: filename,
            duration: notificationDuration
        )

        let producesDraft = allowsDraft
            && liveDraft == nil
            && settings.enableFastDraft
            && settings.draftModelName != settings.modelName
        let outputFormats = settings.outputFormats.union([.txt, .json])
        let formatter = OutputFormatter()
        let baseName = baseNameOverride ?? liveDraft?.baseName ?? formatter.availableBaseName(
            preferred: url.deletingPathExtension().lastPathComponent,
            outputDirectory: self.paths.transcripts,
            formats: outputFormats
        )
        var draftWasPublished = liveDraft != nil
        var inferredLanguage: InferredTranscriptionLanguage?
        if let liveLanguage = liveDraft?.language?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !liveLanguage.isEmpty
        {
            inferredLanguage = InferredTranscriptionLanguage(
                code: liveLanguage,
                confidence: liveDraft?.languageConfidence ?? 1
            )
        }

        if producesDraft {
            let draftStartedAt = Date()
            do {
                let draftOutput = try await self.transcribe(
                    url,
                    modelName: settings.draftModelName,
                    languageCode: settings.language.languageCode,
                    computeDevice: settings.computeDevice,
                    pass: .draft,
                    filename: filename,
                    finalStartsAfterDraft: false
                )
                inferredLanguage = InferredTranscriptionLanguage(
                    code: draftOutput.result.language,
                    confidence: draftOutput.result.languageConfidence
                )
                let draftResult = AppTranscriptionResult(
                    segments: draftOutput.result.segments,
                    language: draftOutput.result.language,
                    languageConfidence: draftOutput.result.languageConfidence,
                    audioDuration: draftOutput.result.audioDuration,
                    processingTime: Date().timeIntervalSince(draftStartedAt),
                    transcriptPhase: .draft,
                    modelName: settings.draftModelName
                )

                self.updateProgress(
                    stage: "draft",
                    percent: 38,
                    detail: "Publishing fast draft",
                    filename: filename
                )
                let draftPath = try self.saveTranscription(
                    result: draftResult,
                    baseName: baseName,
                    formats: outputFormats
                )
                try self.updateHistory(
                    id: historyID,
                    result: draftResult,
                    sourceURL: historySourceURL,
                    outputPath: draftPath,
                    success: true,
                    error: nil
                )
                self.lastResult = draftResult
                self.onHistoryChanged?()
                draftWasPublished = true
                NotificationManager.shared.notifyDraftReady(
                    filename: filename,
                    transcriptPath: draftPath.path
                )
                self.updateProgress(
                    stage: "draft_ready",
                    percent: 40,
                    detail: "Draft ready; refining with the final model",
                    filename: filename
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                self.warning = "Fast draft skipped: \(error.localizedDescription)"
                self.updateProgress(
                    stage: "loading",
                    percent: 0,
                    detail: "Draft unavailable; starting final transcription",
                    filename: filename
                )
            }
        }

        let finalPlan = try await self.resolveFinalTranscription(
            for: url,
            settings: settings,
            inferredLanguage: inferredLanguage,
            filename: filename,
            finalStartsAfterDraft: draftWasPublished
        )
        let finalStartedAt = Date()
        let engineOutput = try await self.transcribe(
            url,
            modelName: finalPlan.modelName,
            languageCode: finalPlan.languageCode,
            computeDevice: settings.computeDevice,
            pass: .final,
            filename: filename,
            finalStartsAfterDraft: draftWasPublished
        )
        var result = engineOutput.result
        if let languageConfidence = finalPlan.languageConfidence {
            result = AppTranscriptionResult(
                segments: result.segments,
                language: result.language,
                languageConfidence: languageConfidence,
                audioDuration: result.audioDuration,
                processingTime: result.processingTime
            )
        }

        var embeddings: [String: [Float]] = [:]
        let personalization = paths.appSupport == AppPaths.live.appSupport ? Personalization.shared : Personalization(paths: paths)
        let collectVoices = personalization.enabled
        let filenameDisablesDiarization = url.deletingPathExtension()
            .lastPathComponent
            .localizedCaseInsensitiveContains("-nospeakers")
        if settings.enableDiarization, !filenameDisablesDiarization {
            let diarizationStart = draftWasPublished ? 92.0 : 86.0
            let diarizationSpan = draftWasPublished ? 5.0 : 8.0
            self.updateProgress(
                stage: "diarization",
                percent: diarizationStart,
                detail: "Final pass: identifying speakers",
                filename: filename
            )

            do {
                let diarization = try await self.diarizationEngine.diarize(
                    audioSamples: engineOutput.audioSamples,
                    transcription: engineOutput.whisperResults,
                    numberOfSpeakers: settings.numberOfSpeakers
                ) { [weak self] fraction, detail in
                    Task { @MainActor in
                        self?.updateProgress(
                            stage: "diarization",
                            percent: diarizationStart + fraction * diarizationSpan,
                            detail: "Final pass: \(detail)",
                            filename: filename
                        )
                    }
                }
                if collectVoices { embeddings = diarization.embeddings }
                result = AppTranscriptionResult(
                    segments: diarization.segments,
                    language: result.language,
                    languageConfidence: result.languageConfidence,
                    audioDuration: result.audioDuration,
                    processingTime: result.processingTime
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                self.warning = "Speaker diarization skipped: \(error.localizedDescription)"
                self.updateProgress(
                    stage: "diarization",
                    percent: diarizationStart + diarizationSpan,
                    detail: self.warning!,
                    filename: filename
                )
            }
        }
        try Task.checkCancellation()

        let vocabulary = Vocabulary(personalization.rules)
        result = AppTranscriptionResult(
            segments: result.segments.map(vocabulary.apply),
            language: result.language,
            languageConfidence: result.languageConfidence,
            audioDuration: result.audioDuration,
            processingTime: Date().timeIntervalSince(finalStartedAt),
            transcriptPhase: .final,
            modelName: finalPlan.modelName
        )

        self.updateProgress(
            stage: "saving",
            percent: 98,
            detail: "Replacing draft with final transcript",
            filename: filename
        )
        let outputPath = try self.saveTranscription(
            result: result,
            baseName: baseName,
            formats: outputFormats
        )
        let finalTranscript = try self.updateHistory(
            id: historyID,
            result: result,
            sourceURL: historySourceURL,
            outputPath: outputPath,
            success: true,
            error: nil
        )
        self.lastResult = result
        self.error = nil
        self.onHistoryChanged?()
        let reference = TranscriptNoteReference(
            documentID: historyID, baseName: baseName,
            originalFilename: finalTranscript.originalFilename, paths: self.paths
        )
        personalization.stage(embeddings, for: reference.jsonURL)
        let allowsWorkflow = (try? noteRepository.load(reference: reference).localOnly) == false
        if preservesSource {
            if allowsWorkflow { self.onFinalTranscript?(finalTranscript) }
        } else {
            let note = try? noteRepository.load(reference: reference)
            let discard = note?.documentID == historyID && note?.captureReport?.retention == .transcript
            let archivedURL = try self.handlePostTranscription(sourceURL: url, discard: discard)
            do {
                try self.noteRepository.saveArchivedRecording(reference: reference, url: archivedURL)
            } catch {
                self.warning = "Transcript ready, but the original audio's location could not be saved: \(error.localizedDescription)"
            }
            if allowsWorkflow { self.onNewRecordingFinalized?(finalTranscript, archivedURL) }
            if allowsWorkflow, !self.settings.enableAutomaticRecordingClassification {
                self.onFinalTranscript?(finalTranscript)
            }
        }
        self.updateProgress(stage: "complete", percent: 100, detail: "Final transcript ready", filename: filename)

        let speakerCount = Set(result.segments.compactMap(\.speaker)).count
        NotificationManager.shared.notifyCompleted(
            filename: filename,
            transcriptPath: outputPath.path,
            language: result.language,
            speakerCount: speakerCount
        )
    }

    private func transcribe(
        _ url: URL,
        modelName: String,
        languageCode: String?,
        computeDevice: ComputeDevice,
        pass: TranscriptionPass,
        filename: String,
        finalStartsAfterDraft: Bool
    ) async throws -> EngineTranscriptionOutput {
        try await self.loadModel(
            modelName,
            computeDevice: computeDevice,
            pass: pass,
            filename: filename,
            finalStartsAfterDraft: finalStartsAfterDraft
        )

        return try await self.engine.transcribe(
            audioURL: url,
            language: languageCode,
            onProgress: self.engineProgressHandler(
                filename: filename,
                pass: pass,
                finalStartsAfterDraft: finalStartsAfterDraft
            )
        )
    }

    private func loadModel(
        _ modelName: String,
        computeDevice: ComputeDevice,
        pass: TranscriptionPass,
        filename: String,
        finalStartsAfterDraft: Bool
    ) async throws {
        if self.modelManager.modelPath(for: modelName) == nil {
            try await self.modelManager.downloadModel(modelName) { [weak self] percent, message in
                Task { @MainActor in
                    let mappedPercent = self?.mapProgress(
                        min(4, percent * 0.04),
                        pass: pass,
                        finalStartsAfterDraft: finalStartsAfterDraft
                    ) ?? 0
                    self?.updateProgress(
                        stage: pass.stageName(for: .loading),
                        percent: mappedPercent,
                        detail: pass.detailPrefix + message,
                        filename: filename
                    )
                }
            }
        }
        try Task.checkCancellation()

        try await self.engine.loadModel(
            modelName,
            computeDevice: computeDevice,
            onProgress: self.engineProgressHandler(
                filename: filename,
                pass: pass,
                finalStartsAfterDraft: finalStartsAfterDraft
            )
        )
    }

    private func resolveFinalTranscription(
        for url: URL,
        settings: PipelineSettings,
        inferredLanguage: InferredTranscriptionLanguage?,
        filename: String,
        finalStartsAfterDraft: Bool
    ) async throws -> ResolvedFinalTranscription {
        guard settings.automaticModelSelection else {
            return ResolvedFinalTranscription(
                modelName: settings.modelName,
                languageCode: settings.language.languageCode,
                languageConfidence: settings.language.languageCode == nil ? nil : 1
            )
        }

        let resolvedLanguage: InferredTranscriptionLanguage?
        if let languageCode = settings.language.languageCode {
            resolvedLanguage = InferredTranscriptionLanguage(code: languageCode, confidence: 1)
        } else if let inferredLanguage {
            resolvedLanguage = inferredLanguage
        } else if let detectionEngine = self.engine as? any NativeLanguageDetectionEngine {
            try await self.loadModel(
                settings.draftModelName,
                computeDevice: settings.computeDevice,
                pass: .final,
                filename: filename,
                finalStartsAfterDraft: finalStartsAfterDraft
            )
            let decision = try await detectionEngine.detectLanguage(
                audioURL: url,
                onProgress: self.engineProgressHandler(
                    filename: filename,
                    pass: .final,
                    finalStartsAfterDraft: finalStartsAfterDraft
                )
            )
            resolvedLanguage = InferredTranscriptionLanguage(
                code: decision.language,
                confidence: decision.confidence
            )
        } else {
            resolvedLanguage = nil
        }

        return ResolvedFinalTranscription(
            modelName: TranscriptionModelSelection.finalModelName(
                configuredModelName: settings.modelName,
                usesAutomaticSelection: true,
                languageCode: resolvedLanguage?.code
            ),
            languageCode: resolvedLanguage?.code,
            languageConfidence: resolvedLanguage?.confidence
        )
    }

    private func engineProgressHandler(
        filename: String,
        pass: TranscriptionPass,
        finalStartsAfterDraft: Bool
    ) -> @Sendable (EngineProgress) -> Void {
        { [weak self] engineProgress in
            Task { @MainActor in
                guard let self else { return }
                self.updateProgress(
                    stage: pass.stageName(for: engineProgress.stage),
                    percent: self.mapProgress(
                        engineProgress.percent,
                        pass: pass,
                        finalStartsAfterDraft: finalStartsAfterDraft
                    ),
                    detail: pass.detailPrefix + engineProgress.detail,
                    filename: filename
                )
            }
        }
    }

    private func mapProgress(
        _ rawPercent: Double,
        pass: TranscriptionPass,
        finalStartsAfterDraft: Bool
    ) -> Double {
        switch pass {
        case .draft:
            rawPercent * 0.44
        case .final where finalStartsAfterDraft:
            40 + rawPercent * 0.6
        case .final:
            rawPercent
        }
    }

    private func handleFailure(_ failure: Error, sourceURL: URL, historyID: String) {
        let message = failure.localizedDescription
        self.error = message
        self.updateProgress(
            stage: "error",
            percent: 0,
            detail: message,
            filename: sourceURL.lastPathComponent
        )

        do {
            if !self.recordProcessingIssueIfOutputExists(
                historyID: historyID,
                message: message
            ) {
                try self.updateHistory(
                    id: historyID,
                    result: nil,
                    sourceURL: sourceURL,
                    outputPath: nil,
                    success: false,
                    error: message
                )
            }
            self.onHistoryChanged?()
        } catch {
            self.error = "\(message) History update also failed: \(error.localizedDescription)"
        }

        NotificationManager.shared.notifyFailed(
            filename: sourceURL.lastPathComponent,
            error: message
        )
    }

    private func updateProgress(stage: String, percent: Double, detail: String, filename: String) {
        self.progress = PipelineProgress(
            stage: stage,
            percent: min(100, max(0, percent)),
            detail: detail,
            filename: filename
        )
        self.writeProgressFile(stage: stage, percent: percent, detail: detail, filename: filename)
    }

    private func writeProgressFile(stage: String, percent: Double, detail: String, filename: String) {
        let data: [String: Any] = [
            "filename": filename,
            "stage": stage,
            "percent": min(100, max(0, percent)),
            "detail": detail,
            "timestamp": ISO8601DateFormatter().string(from: Date()),
        ]

        do {
            try FileManager.default.createDirectory(
                at: self.paths.stateDirectory,
                withIntermediateDirectories: true
            )
            let jsonData = try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted])
            try jsonData.write(to: self.paths.progressFile, options: .atomic)
        } catch {
            self.warning = "Could not update progress file: \(error.localizedDescription)"
        }
    }

    private func clearProgressFile() {
        try? FileManager.default.removeItem(at: self.paths.progressFile)
    }

    private func saveTranscription(
        result: AppTranscriptionResult,
        baseName: String,
        formats: Set<OutputFormat>
    ) throws -> URL {
        let formatter = OutputFormatter()
        let savedFiles = try formatter.saveAll(
            result: result,
            baseName: baseName,
            outputDirectory: self.paths.transcripts,
            formats: formats,
            includeSpeakers: result.segments.contains { $0.speaker != nil }
        )

        guard let preferredOutput = savedFiles.first(where: { $0.pathExtension == "txt" })
            ?? savedFiles.first
        else {
            throw PipelineError.noOutputFiles
        }
        return preferredOutput
    }

    private func handlePostTranscription(sourceURL: URL, discard: Bool) throws -> URL? {
        let marker = self.paths.incoming.appendingPathComponent(sourceURL.lastPathComponent + ".noarchive")

        if discard || FileManager.default.fileExists(atPath: marker.path) {
            try FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: marker)
            return nil
        }

        try FileManager.default.createDirectory(at: self.paths.archive, withIntermediateDirectories: true)
        let destination = self.paths.availableURL(
            in: self.paths.archive,
            preferredName: sourceURL.lastPathComponent
        )
        try FileManager.default.moveItem(at: sourceURL, to: destination)
        return destination
    }

    @discardableResult
    private func updateHistory(
        id: String,
        result: AppTranscriptionResult?,
        sourceURL: URL,
        outputPath: URL?,
        success: Bool,
        error: String?
    ) throws -> Transcript {
        let transcript = Transcript(
            id: id,
            originalFilename: sourceURL.lastPathComponent,
            transcriptPath: outputPath?.path ?? "",
            completedAt: ISO8601DateFormatter().string(from: Date()),
            durationSeconds: result?.audioDuration ?? 0,
            language: result?.language ?? "",
            speakerCount: Set(result?.segments.compactMap(\.speaker) ?? []).count,
            success: success,
            error: error,
            transcriptPhase: result?.transcriptPhase ?? .final,
            modelName: result?.modelName
        )

        var transcripts = try self.loadHistoryRecords()
        if let index = transcripts.firstIndex(where: { $0.id == id }) {
            transcripts[index] = transcript
            let updated = transcripts.remove(at: index)
            transcripts.insert(updated, at: 0)
        } else {
            transcripts.insert(transcript, at: 0)
        }

        try self.writeHistoryRecords(transcripts)

        if let outputPath {
            let baseName = outputPath.deletingPathExtension().lastPathComponent
            let reference = TranscriptNoteReference(
                documentID: id,
                baseName: baseName,
                originalFilename: sourceURL.lastPathComponent,
                paths: self.paths
            )
            do {
                try self.noteRepository.prepare(reference: reference)
            } catch {
                self.warning = "Transcript ready, but its meeting note could not be created: \(error.localizedDescription)"
            }
        }
        return transcript
    }

    @discardableResult
    private func recordProcessingIssueIfOutputExists(
        historyID: String,
        message: String
    ) -> Bool {
        do {
            var transcripts = try self.loadHistoryRecords()
            guard let index = transcripts.firstIndex(where: { $0.id == historyID }),
                  transcripts[index].success
            else {
                return false
            }

            let existing = transcripts[index]
            let issuePrefix = existing.isDraft
                ? "Draft available; final transcription failed"
                : "Transcript ready; post-processing failed"
            transcripts[index] = Transcript(
                id: existing.id,
                originalFilename: existing.originalFilename,
                transcriptPath: existing.transcriptPath,
                completedAt: existing.completedAt,
                durationSeconds: existing.durationSeconds,
                language: existing.language,
                speakerCount: existing.speakerCount,
                success: true,
                error: "\(issuePrefix): \(message)",
                transcriptPhase: existing.transcriptPhase,
                modelName: existing.modelName
            )
            try self.writeHistoryRecords(transcripts)
            self.onHistoryChanged?()
            return true
        } catch {
            self.warning = "Could not update draft status: \(error.localizedDescription)"
            return false
        }
    }

    private func writeHistoryRecords(_ transcripts: [Transcript]) throws {
        let encoded = try JSONEncoder().encode(["transcripts": Array(transcripts.prefix(50))])
        try FileManager.default.createDirectory(
            at: self.paths.stateDirectory,
            withIntermediateDirectories: true
        )
        try encoded.write(to: self.paths.historyFile, options: .atomic)
    }

    private func loadHistoryRecords() throws -> [Transcript] {
        guard FileManager.default.fileExists(atPath: self.paths.historyFile.path) else {
            return []
        }

        do {
            let data = try Data(contentsOf: self.paths.historyFile)
            return try JSONDecoder()
                .decode([String: [Transcript]].self, from: data)["transcripts"] ?? []
        } catch {
            let backupName = "history-corrupt-\(Int(Date().timeIntervalSince1970)).json"
            let backup = self.paths.availableURL(
                in: self.paths.stateDirectory,
                preferredName: backupName
            )
            try FileManager.default.moveItem(at: self.paths.historyFile, to: backup)
            self.warning = "Unreadable history was preserved as \(backup.lastPathComponent)."
            return []
        }
    }

    private func existingLiveDraft(for sourceURL: URL) -> LiveDraftHandoff? {
        guard let transcripts = try? self.loadHistoryRecords(),
              let draft = transcripts.first(where: {
                  $0.isDraft
                      && $0.success
                      && $0.originalFilename == sourceURL.lastPathComponent
                      && FileManager.default.fileExists(atPath: $0.transcriptPath)
              })
        else {
            return nil
        }

        let transcriptURL = URL(fileURLWithPath: draft.transcriptPath)
        return LiveDraftHandoff(
            historyID: draft.id,
            baseName: transcriptURL.deletingPathExtension().lastPathComponent,
            transcriptPath: transcriptURL,
            language: draft.language,
            languageConfidence: nil
        )
    }

    private func archivedRecording(for transcript: Transcript) throws -> URL {
        let baseName = URL(fileURLWithPath: transcript.transcriptPath).deletingPathExtension().lastPathComponent
        let note = self.noteRepository.loadIfExists(baseName: baseName)
        let archiveURL = note?.archivedRecordingPath.map { URL(fileURLWithPath: $0) }
            ?? self.paths.archive.appendingPathComponent(transcript.originalFilename).standardizedFileURL
        guard note?.discardedOriginal != true, FileManager.default.fileExists(atPath: archiveURL.path) else {
            throw TranscriptReprocessingError.sourceRecordingNotFound(transcript.originalFilename)
        }
        return archiveURL
    }

    private func persistSettings() {
        guard let data = try? JSONEncoder().encode(self.settings) else { return }
        UserDefaults.standard.set(data, forKey: Self.settingsKey)
    }

    private static func loadSettings() -> PipelineSettings {
        guard let data = UserDefaults.standard.data(forKey: self.settingsKey),
              let settings = try? JSONDecoder().decode(PipelineSettings.self, from: data)
        else {
            return PipelineSettings()
        }
        return settings
    }

    private static let settingsKey = "nativePipelineSettings.v1"
}

private struct QueuedTranscriptionJob {
    let sourceURL: URL
    let settings: PipelineSettings?
    let historyID: String?
    let baseName: String?
    let originalFilename: String?
    let allowsDraft: Bool
    let preservesSource: Bool

    func withSourceURL(_ sourceURL: URL) -> QueuedTranscriptionJob {
        QueuedTranscriptionJob(
            sourceURL: sourceURL,
            settings: self.settings,
            historyID: self.historyID,
            baseName: self.baseName,
            originalFilename: self.originalFilename,
            allowsDraft: self.allowsDraft,
            preservesSource: self.preservesSource
        )
    }
}

private struct InferredTranscriptionLanguage {
    let code: String
    let confidence: Double
}

private struct ResolvedFinalTranscription {
    let modelName: String
    let languageCode: String?
    let languageConfidence: Double?
}

private enum TranscriptionPass: Sendable {
    case draft
    case final

    var detailPrefix: String {
        switch self {
        case .draft: "Fast draft: "
        case .final: "Final pass: "
        }
    }

    func stageName(for stage: TranscriptionStage) -> String {
        switch self {
        case .draft: "draft"
        case .final: stage.rawValue
        }
    }
}

enum PipelineError: LocalizedError {
    case noOutputFiles

    var errorDescription: String? {
        switch self {
        case .noOutputFiles:
            "No transcript output files were produced."
        }
    }
}
