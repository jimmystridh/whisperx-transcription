import Combine
import Foundation

@MainActor
final class NativeTranscriptionStore: ObservableObject {
    @Published var status: TranscriptionStatus = .idle
    @Published var progress: Double = 0
    @Published var currentFilename: String?
    @Published var currentStage: String?
    @Published var currentDetail: String?
    @Published var queue: [String] = []
    @Published var isReady: Bool = false

    let pipeline: TranscriptionPipeline
    private(set) var fileWatcher: NativeFileWatcher!
    let modelManager: ModelManager

    private var pipelineCancellable: AnyCancellable?
    private var progressCancellable: AnyCancellable?

    init() {
        let modelManager = ModelManager()
        self.modelManager = modelManager
        self.pipeline = TranscriptionPipeline(modelManager: modelManager)

        let incomingDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/whisperx-transcription/incoming")

        self.fileWatcher = NativeFileWatcher(directory: incomingDir) { [weak self] url in
            Task { @MainActor in
                self?.pipeline.enqueue(url)
            }
        }

        self.setupObservers()
    }

    private func setupObservers() {
        self.pipelineCancellable = self.pipeline.$isProcessing
            .combineLatest(self.pipeline.$currentFile)
            .sink { [weak self] isProcessing, currentFile in
                guard let self = self else { return }
                if isProcessing, let file = currentFile {
                    self.status = .transcribing(filename: file.lastPathComponent, stage: self.currentStage ?? "loading")
                    self.currentFilename = file.lastPathComponent
                } else {
                    self.status = .idle
                    self.currentFilename = nil
                    self.progress = 0
                }
            }

        self.progressCancellable = self.pipeline.$progress
            .sink { [weak self] progress in
                guard let self = self, let progress = progress else { return }
                self.progress = progress.percent
                self.currentStage = progress.stage
                self.currentDetail = progress.detail
                self.status = .transcribing(filename: progress.filename, stage: progress.stage)
                self.queue = self.pipeline.processingQueue.map(\.lastPathComponent)
            }
    }

    func start() async {
        do {
            try self.fileWatcher.startWatching()
            self.isReady = true
        } catch {
            self.status = .error("Failed to start file watcher: \(error.localizedDescription)")
        }
    }

    func stop() {
        self.fileWatcher.stopWatching()
        self.isReady = false
    }

    func requestStatus() async {
        // Native implementation - status is always up to date via publishers
    }
}
