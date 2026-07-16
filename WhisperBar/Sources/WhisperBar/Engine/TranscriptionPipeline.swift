import Foundation

struct PipelineProgress: Sendable {
    let stage: String
    let percent: Double
    let detail: String
    let filename: String
}

struct PipelineSettings: Sendable {
    var enableDiarization: Bool = true
    var outputFormats: Set<OutputFormat> = [.txt]
    var minSpeakers: Int? = nil
    var maxSpeakers: Int? = nil
    var computeDevice: ComputeDevice = .automatic
    var modelName: String = WhisperModel.largeV3Turbo.rawValue
}

@MainActor
final class TranscriptionPipeline: ObservableObject {
    @Published var isProcessing: Bool = false
    @Published var currentFile: URL?
    @Published var progress: PipelineProgress?
    @Published var lastResult: AppTranscriptionResult?
    @Published var error: String?
    @Published var settings: PipelineSettings = PipelineSettings()

    private let engine: WhisperKitEngine
    private let diarizationEngine: DiarizationEngine
    private let modelManager: ModelManager
    private let speakerAssigner = SpeakerAssigner()
    @Published private(set) var processingQueue: [URL] = []

    init(modelManager: ModelManager) {
        self.modelManager = modelManager
        self.engine = WhisperKitEngine(modelManager: modelManager)
        self.diarizationEngine = DiarizationEngine()
    }

    func enqueue(_ url: URL) {
        print("[Pipeline] Enqueuing: \(url.lastPathComponent)")
        self.processingQueue.append(url)
        if !self.isProcessing {
            Task { await self.processNext() }
        }
    }

    func enqueue(_ urls: [URL]) {
        self.processingQueue.append(contentsOf: urls)
        if !self.isProcessing {
            Task { await self.processNext() }
        }
    }

    var queueCount: Int {
        self.processingQueue.count
    }

    private func processNext() async {
        guard !self.processingQueue.isEmpty else {
            self.isProcessing = false
            self.currentFile = nil
            self.progress = nil
            return
        }

        self.isProcessing = true
        let url = self.processingQueue.removeFirst()
        self.currentFile = url

        let filename = url.lastPathComponent

        do {
            self.updateProgress(stage: "loading", percent: 0, detail: "Preparing...", filename: filename)

            let modelName = self.settings.modelName
            print("[Pipeline] Using model: \(modelName)")
            if self.modelManager.modelPath(for: modelName) == nil {
                print("[Pipeline] Model not found locally, downloading...")
                try await self.modelManager.downloadModel(modelName) { [weak self] _, message in
                    Task { @MainActor in
                        self?.updateProgress(stage: "loading", percent: 2, detail: message, filename: filename)
                    }
                }
                print("[Pipeline] Model download complete")
            } else {
                print("[Pipeline] Model found locally")
            }

            try await self.engine.loadModel(
                modelName,
                computeUnits: self.settings.computeDevice.mlComputeUnits
            ) { [weak self] engineProgress in
                Task { @MainActor in
                    self?.updateProgress(
                        stage: engineProgress.stage.rawValue,
                        percent: engineProgress.percent,
                        detail: engineProgress.detail,
                        filename: filename
                    )
                }
            }

            var result = try await self.engine.transcribe(audioURL: url) { [weak self] engineProgress in
                Task { @MainActor in
                    self?.updateProgress(
                        stage: engineProgress.stage.rawValue,
                        percent: engineProgress.percent,
                        detail: engineProgress.detail,
                        filename: filename
                    )
                }
            }

            if self.settings.enableDiarization {
                self.updateProgress(stage: "diarization", percent: 85, detail: "Identifying speakers...", filename: filename)

                do {
                    try await self.diarizationEngine.initialize()
                    let diarizationSegments = try await self.diarizationEngine.diarize(
                        audioURL: url,
                        minSpeakers: self.settings.minSpeakers,
                        maxSpeakers: self.settings.maxSpeakers
                    )

                    let segmentsWithSpeakers = self.speakerAssigner.assignSpeakers(
                        to: result.segments,
                        using: diarizationSegments
                    )
                    let normalizedSegments = self.speakerAssigner.normalizedSpeakerLabels(segmentsWithSpeakers)

                    result = AppTranscriptionResult(
                        segments: normalizedSegments,
                        language: result.language,
                        languageConfidence: result.languageConfidence,
                        audioDuration: result.audioDuration,
                        processingTime: result.processingTime
                    )
                } catch {
                    self.updateProgress(stage: "diarization", percent: 88, detail: "Diarization skipped: \(error.localizedDescription)", filename: filename)
                }
            }

            self.lastResult = result
            self.error = nil

            self.updateProgress(stage: "saving", percent: 95, detail: "Saving transcript...", filename: filename)
            await self.saveTranscription(result: result, sourceURL: url)

            self.updateProgress(stage: "complete", percent: 100, detail: "Complete", filename: filename)
            print("[Pipeline] Completed: \(filename)")

            // Small delay to show completion status before clearing
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self.clearProgressFile()

        } catch {
            print("[Pipeline] Error: \(error)")
            self.error = error.localizedDescription
            self.updateProgress(stage: "error", percent: 0, detail: error.localizedDescription, filename: filename)
        }

        await self.processNext()
    }

    private func updateProgress(stage: String, percent: Double, detail: String, filename: String) {
        self.progress = PipelineProgress(
            stage: stage,
            percent: percent,
            detail: detail,
            filename: filename
        )
        self.writeProgressFile(stage: stage, percent: percent, detail: detail)
    }

    private func writeProgressFile(stage: String, percent: Double, detail: String) {
        let progressFile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".whisperx/progress.json")

        let data: [String: Any] = [
            "stage": stage,
            "percent": percent,
            "detail": detail,
            "timestamp": ISO8601DateFormatter().string(from: Date()),
        ]

        do {
            try FileManager.default.createDirectory(
                at: progressFile.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let jsonData = try JSONSerialization.data(withJSONObject: data)
            try jsonData.write(to: progressFile)
        } catch {
            // Ignore progress file errors
        }
    }

    private func clearProgressFile() {
        let progressFile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".whisperx/progress.json")
        try? FileManager.default.removeItem(at: progressFile)
    }

    private func saveTranscription(result: AppTranscriptionResult, sourceURL: URL) async {
        let transcriptsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/whisperx-transcription/transcripts")

        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let formatter = OutputFormatter()

        do {
            let savedFiles = try formatter.saveAll(
                result: result,
                baseName: baseName,
                outputDirectory: transcriptsDir,
                formats: self.settings.outputFormats,
                includeSpeakers: self.settings.enableDiarization
            )

            let txtPath = savedFiles.first { $0.pathExtension == "txt" } ?? savedFiles.first!
            await self.updateHistory(result: result, sourceURL: sourceURL, outputPath: txtPath)

            self.handlePostTranscription(sourceURL: sourceURL)
        } catch {
            self.error = "Failed to save transcript: \(error.localizedDescription)"
        }
    }

    private func handlePostTranscription(sourceURL: URL) {
        let incomingDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/whisperx-transcription/incoming")
        let archiveDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/whisperx-transcription/recording_archive")

        let noarchiveMarker = incomingDir.appendingPathComponent(sourceURL.lastPathComponent + ".noarchive")

        if FileManager.default.fileExists(atPath: noarchiveMarker.path) {
            try? FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: noarchiveMarker)
        } else {
            try? FileManager.default.createDirectory(at: archiveDir, withIntermediateDirectories: true)
            let archivePath = archiveDir.appendingPathComponent(sourceURL.lastPathComponent)
            try? FileManager.default.moveItem(at: sourceURL, to: archivePath)
        }
    }

    private func updateHistory(result: AppTranscriptionResult, sourceURL: URL, outputPath: URL) async {
        let historyFile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".whisperx/history.json")

        let speakerCount = Set(result.segments.compactMap(\.speaker)).count

        let transcript = Transcript(
            id: UUID().uuidString,
            originalFilename: sourceURL.lastPathComponent,
            transcriptPath: outputPath.path,
            completedAt: ISO8601DateFormatter().string(from: Date()),
            durationSeconds: result.audioDuration,
            language: result.language,
            speakerCount: speakerCount,
            success: true,
            error: nil
        )

        var history: [String: [Transcript]] = [:]
        if let data = try? Data(contentsOf: historyFile),
           let decoded = try? JSONDecoder().decode([String: [Transcript]].self, from: data)
        {
            history = decoded
        }

        var transcripts = history["transcripts"] ?? []
        transcripts.insert(transcript, at: 0)
        history["transcripts"] = transcripts

        if let encoded = try? JSONEncoder().encode(history) {
            try? encoded.write(to: historyFile)
        }
    }

    func cancelCurrent() {
        self.processingQueue.removeAll()
    }
}
