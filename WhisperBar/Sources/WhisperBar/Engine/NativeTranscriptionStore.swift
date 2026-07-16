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
    @Published var isReady = false
    @Published var isStopping = false
    @Published var historyRevision = 0
    @Published var warning: String?

    let pipeline: TranscriptionPipeline
    private(set) var fileWatcher: NativeFileWatcher!
    let modelManager: ModelManager

    private var cancellables = Set<AnyCancellable>()

    init(paths: AppPaths = .live) {
        let modelManager = ModelManager(paths: paths)
        self.modelManager = modelManager
        self.pipeline = TranscriptionPipeline(modelManager: modelManager, paths: paths)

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
            if isProcessing, let currentFile {
                self.status = .transcribing(
                    filename: currentFile.lastPathComponent,
                    stage: self.currentStage ?? "loading"
                )
                self.currentFilename = currentFile.lastPathComponent
            } else if let error {
                self.status = .error(error)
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
                self.status = progress.stage == "error"
                    ? .error(progress.detail)
                    : .transcribing(filename: progress.filename, stage: progress.stage)
            }
            .store(in: &self.cancellables)

        self.pipeline.$processingQueue
            .map { $0.map(\.lastPathComponent) }
            .assign(to: &self.$queue)

        self.pipeline.$warning
            .assign(to: &self.$warning)
    }

    func start() async {
        do {
            try self.fileWatcher.startWatching()
            self.isReady = true
        } catch {
            self.status = .error("Failed to start file watcher: \(error.localizedDescription)")
        }
    }

    func stop() async {
        guard !self.isStopping else { return }
        self.isStopping = true
        self.fileWatcher.stopWatching()
        self.pipeline.cancelAll()
        self.isReady = false
        await self.pipeline.releaseModelsAfterCurrentJobStops()
        self.isStopping = false
    }

    func cancelCurrent() {
        self.pipeline.cancelCurrent()
    }

    func requestStatus() async {}
}
