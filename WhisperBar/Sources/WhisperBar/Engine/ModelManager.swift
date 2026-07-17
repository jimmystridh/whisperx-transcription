import Foundation
import WhisperKit

enum WhisperModel: String, CaseIterable, Codable, Sendable {
    case tiny = "openai_whisper-tiny"
    case base = "openai_whisper-base"
    case small = "openai_whisper-small"
    case medium = "openai_whisper-medium"
    case largeV3 = "openai_whisper-large-v3-v20240930_626MB"
    case largeV3Turbo = "openai_whisper-large-v3-v20240930_turbo_632MB"

    var displayName: String {
        switch self {
        case .tiny: "Tiny (Fastest)"
        case .base: "Base (Fast Draft)"
        case .small: "Small"
        case .medium: "Medium"
        case .largeV3: "Large v3 (Best Accuracy)"
        case .largeV3Turbo: "Large v3 Turbo (Recommended)"
        }
    }

    var isRecommended: Bool {
        self == .largeV3Turbo
    }
}

struct ModelDownloadProgress: Sendable {
    let modelName: String
    let fractionCompleted: Double
}

@MainActor
final class ModelManager: ObservableObject {
    @Published var availableModels: [String] = []
    @Published var downloadedModels: [String] = []
    @Published var downloadProgress: ModelDownloadProgress?
    @Published var isDownloading = false
    @Published var error: String?

    private let paths: AppPaths

    init(paths: AppPaths = .live) {
        self.paths = paths
        try? paths.createRuntimeDirectories()
        self.refreshDownloadedModels()
    }

    func loadAvailableModels() async {
        do {
            self.availableModels = try await WhisperKit.fetchAvailableModels()
            self.error = nil
        } catch {
            self.error = "Failed to fetch available models: \(error.localizedDescription)"
        }
    }

    func refreshDownloadedModels() {
        let modelRepository = self.paths.whisperModels
            .appendingPathComponent("models/argmaxinc/whisperkit-coreml", isDirectory: true)

        self.downloadedModels = (try? FileManager.default.contentsOfDirectory(
            at: modelRepository,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ))?
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
            .sorted() ?? []
    }

    func downloadModel(
        _ modelName: String,
        onProgress: (@Sendable (_ progress: Double, _ message: String) -> Void)? = nil
    ) async throws {
        self.isDownloading = true
        self.error = nil
        self.downloadProgress = ModelDownloadProgress(modelName: modelName, fractionCompleted: 0)
        defer {
            self.isDownloading = false
            self.downloadProgress = nil
        }

        do {
            _ = try await WhisperKit.download(
                variant: modelName,
                downloadBase: self.paths.whisperModels
            ) { progress in
                let fraction = progress.fractionCompleted
                Task { @MainActor [weak self] in
                    self?.downloadProgress = ModelDownloadProgress(
                        modelName: modelName,
                        fractionCompleted: fraction
                    )
                }
                onProgress?(
                    fraction * 100,
                    "Downloading model… \(Int(fraction * 100))%"
                )
            }
            self.refreshDownloadedModels()
            onProgress?(100, "Model download complete")
        } catch {
            self.error = "Failed to download model: \(error.localizedDescription)"
            throw error
        }
    }

    func deleteModel(_ modelName: String) throws {
        guard let path = self.modelPath(for: modelName) else { return }
        try FileManager.default.removeItem(atPath: path)
        self.refreshDownloadedModels()
    }

    func modelPath(for modelName: String) -> String? {
        let repositoryPath = self.paths.whisperModels
            .appendingPathComponent("models/argmaxinc/whisperkit-coreml", isDirectory: true)
            .appendingPathComponent(modelName, isDirectory: true)
        if FileManager.default.fileExists(atPath: repositoryPath.path) {
            return repositoryPath.path
        }

        let directPath = self.paths.whisperModels.appendingPathComponent(modelName, isDirectory: true)
        if FileManager.default.fileExists(atPath: directPath.path) {
            return directPath.path
        }

        return nil
    }

    var whisperKitBaseDirectory: URL {
        self.paths.whisperModels
    }

    var recommendedModelName: String {
        WhisperModel.largeV3Turbo.rawValue
    }
}
