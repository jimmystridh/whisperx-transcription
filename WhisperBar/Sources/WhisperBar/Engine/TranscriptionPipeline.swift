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

struct PipelineSettings: Codable, Sendable {
    var enableDiarization = true
    var outputFormats = Set(OutputFormat.allCases)
    var numberOfSpeakers: Int?
    var computeDevice = ComputeDevice.automatic
    var modelName = WhisperModel.largeV3Turbo.rawValue
    var language = TranscriptionLanguage.automatic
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

    private let engine: WhisperKitEngine
    private let diarizationEngine: DiarizationEngine
    private let modelManager: ModelManager
    private let paths: AppPaths
    private let modelReleaseScheduler: ModelReleaseScheduler
    private var queuedPaths = Set<String>()
    private var workerTask: Task<Void, Never>?
    private var currentJobTask: Task<Void, Error>?

    init(
        modelManager: ModelManager,
        paths: AppPaths = .live,
        modelIdleTimeout: Duration = TranscriptionPipeline.modelIdleTimeout
    ) {
        let engine = WhisperKitEngine(modelManager: modelManager)
        let diarizationEngine = DiarizationEngine(paths: paths)

        self.modelManager = modelManager
        self.paths = paths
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
        let normalizedURL = url.standardizedFileURL
        let path = normalizedURL.path
        guard path != self.currentFile?.standardizedFileURL.path,
              !self.queuedPaths.contains(path)
        else {
            return
        }

        self.modelReleaseScheduler.cancel()
        self.queuedPaths.insert(path)
        self.processingQueue.append(normalizedURL)
        self.startWorkerIfNeeded()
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
        while !self.processingQueue.isEmpty {
            let url = self.processingQueue.removeFirst()
            self.queuedPaths.remove(url.standardizedFileURL.path)
            self.isProcessing = true
            self.currentFile = url
            self.error = nil
            self.warning = nil
            let jobSettings = self.settings

            let job = Task { @MainActor in
                try await self.process(url, settings: jobSettings)
            }
            self.currentJobTask = job

            do {
                try await job.value
                self.onFileFinished?(url, true)
            } catch is CancellationError {
                self.updateProgress(
                    stage: "cancelled",
                    percent: 0,
                    detail: "Cancelled",
                    filename: url.lastPathComponent
                )
                self.onFileFinished?(url, false)
            } catch {
                self.handleFailure(error, sourceURL: url)
                self.onFileFinished?(url, false)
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

    private func process(_ url: URL, settings: PipelineSettings) async throws {
        let startedAt = Date()
        let filename = url.lastPathComponent
        self.updateProgress(stage: "loading", percent: 0, detail: "Preparing", filename: filename)
        let asset = AVURLAsset(url: url)
        let duration = try? await asset.load(.duration).seconds
        try Task.checkCancellation()
        let notificationDuration = duration.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
        NotificationManager.shared.notifyStarted(
            filename: filename,
            duration: notificationDuration
        )

        let modelName = settings.modelName
        if self.modelManager.modelPath(for: modelName) == nil {
            try await self.modelManager.downloadModel(modelName) { [weak self] percent, message in
                Task { @MainActor in
                    self?.updateProgress(
                        stage: "loading",
                        percent: min(4, percent * 0.04),
                        detail: message,
                        filename: filename
                    )
                }
            }
        }
        try Task.checkCancellation()

        try await self.engine.loadModel(
            modelName,
            computeDevice: settings.computeDevice,
            onProgress: self.engineProgressHandler(filename: filename)
        )

        let engineOutput = try await self.engine.transcribe(
            audioURL: url,
            language: settings.language.languageCode,
            onProgress: self.engineProgressHandler(filename: filename)
        )
        var result = engineOutput.result

        let filenameDisablesDiarization = url.deletingPathExtension()
            .lastPathComponent
            .localizedCaseInsensitiveContains("-nospeakers")
        if settings.enableDiarization, !filenameDisablesDiarization {
            self.updateProgress(
                stage: "diarization",
                percent: 86,
                detail: "Identifying speakers",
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
                            percent: 86 + fraction * 8,
                            detail: detail,
                            filename: filename
                        )
                    }
                }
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
                    percent: 94,
                    detail: self.warning!,
                    filename: filename
                )
            }
        }
        try Task.checkCancellation()

        result = AppTranscriptionResult(
            segments: result.segments,
            language: result.language,
            languageConfidence: result.languageConfidence,
            audioDuration: result.audioDuration,
            processingTime: Date().timeIntervalSince(startedAt)
        )

        self.updateProgress(
            stage: "saving",
            percent: 95,
            detail: "Saving transcript",
            filename: filename
        )
        let outputPath = try self.saveTranscription(
            result: result,
            sourceURL: url,
            settings: settings
        )
        try self.handlePostTranscription(sourceURL: url)
        try self.updateHistory(
            result: result,
            sourceURL: url,
            outputPath: outputPath,
            success: true,
            error: nil
        )

        self.lastResult = result
        self.error = nil
        self.onHistoryChanged?()
        self.updateProgress(stage: "complete", percent: 100, detail: "Complete", filename: filename)

        let speakerCount = Set(result.segments.compactMap(\.speaker)).count
        NotificationManager.shared.notifyCompleted(
            filename: filename,
            transcriptPath: outputPath.path,
            language: result.language,
            speakerCount: speakerCount
        )
    }

    private func engineProgressHandler(
        filename: String
    ) -> @Sendable (EngineProgress) -> Void {
        { [weak self] engineProgress in
            Task { @MainActor in
                self?.updateProgress(
                    stage: engineProgress.stage.rawValue,
                    percent: engineProgress.percent,
                    detail: engineProgress.detail,
                    filename: filename
                )
            }
        }
    }

    private func handleFailure(_ failure: Error, sourceURL: URL) {
        let message = failure.localizedDescription
        self.error = message
        self.updateProgress(
            stage: "error",
            percent: 0,
            detail: message,
            filename: sourceURL.lastPathComponent
        )

        do {
            try self.updateHistory(
                result: nil,
                sourceURL: sourceURL,
                outputPath: nil,
                success: false,
                error: message
            )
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
        sourceURL: URL,
        settings: PipelineSettings
    ) throws -> URL {
        let formatter = OutputFormatter()
        let baseName = formatter.availableBaseName(
            preferred: sourceURL.deletingPathExtension().lastPathComponent,
            outputDirectory: self.paths.transcripts,
            formats: settings.outputFormats
        )
        let savedFiles = try formatter.saveAll(
            result: result,
            baseName: baseName,
            outputDirectory: self.paths.transcripts,
            formats: settings.outputFormats,
            includeSpeakers: result.segments.contains { $0.speaker != nil }
        )

        guard let preferredOutput = savedFiles.first(where: { $0.pathExtension == "txt" })
            ?? savedFiles.first
        else {
            throw PipelineError.noOutputFiles
        }
        return preferredOutput
    }

    private func handlePostTranscription(sourceURL: URL) throws {
        let marker = self.paths.incoming.appendingPathComponent(sourceURL.lastPathComponent + ".noarchive")

        if FileManager.default.fileExists(atPath: marker.path) {
            try FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: marker)
            return
        }

        try FileManager.default.createDirectory(at: self.paths.archive, withIntermediateDirectories: true)
        let destination = self.paths.availableURL(
            in: self.paths.archive,
            preferredName: sourceURL.lastPathComponent
        )
        try FileManager.default.moveItem(at: sourceURL, to: destination)
    }

    private func updateHistory(
        result: AppTranscriptionResult?,
        sourceURL: URL,
        outputPath: URL?,
        success: Bool,
        error: String?
    ) throws {
        let transcript = Transcript(
            id: UUID().uuidString,
            originalFilename: sourceURL.lastPathComponent,
            transcriptPath: outputPath?.path ?? "",
            completedAt: ISO8601DateFormatter().string(from: Date()),
            durationSeconds: result?.audioDuration ?? 0,
            language: result?.language ?? "",
            speakerCount: Set(result?.segments.compactMap(\.speaker) ?? []).count,
            success: success,
            error: error
        )

        var transcripts = try self.loadHistoryRecords()
        transcripts.insert(transcript, at: 0)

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

enum PipelineError: LocalizedError {
    case noOutputFiles

    var errorDescription: String? {
        switch self {
        case .noOutputFiles:
            "No transcript output files were produced."
        }
    }
}
