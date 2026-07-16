import Foundation
@preconcurrency import WhisperKit

enum WhisperModel: String, CaseIterable, Sendable {
    case tiny = "openai_whisper-tiny"
    case base = "openai_whisper-base"
    case small = "openai_whisper-small"
    case medium = "openai_whisper-medium"
    case largeV3 = "openai_whisper-large-v3"
    case largeV3Turbo = "openai_whisper-large-v3_turbo"
    case distilLargeV3 = "distil-whisper_distil-large-v3"

    var displayName: String {
        switch self {
        case .tiny: "Tiny (39M)"
        case .base: "Base (74M)"
        case .small: "Small (244M)"
        case .medium: "Medium (769M)"
        case .largeV3: "Large v3 (1.5B)"
        case .largeV3Turbo: "Large v3 Turbo (809M)"
        case .distilLargeV3: "Distil Large v3 (594M)"
        }
    }

    var isRecommended: Bool {
        self == .largeV3Turbo
    }
}

struct ModelDownloadProgress: Sendable {
    let modelName: String
    let fractionCompleted: Double
    let downloadedBytes: Int64
    let totalBytes: Int64
}

@MainActor
final class ModelManager: ObservableObject {
    @Published var availableModels: [String] = []
    @Published var downloadedModels: [String] = []
    @Published var downloadProgress: ModelDownloadProgress?
    @Published var isDownloading: Bool = false
    @Published var error: String?

    private let modelsDirectory: URL

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.modelsDirectory = appSupport.appendingPathComponent("WhisperBar/Models")
        try? FileManager.default.createDirectory(at: self.modelsDirectory, withIntermediateDirectories: true)
    }

    func loadAvailableModels() async {
        do {
            let models = try await WhisperKit.fetchAvailableModels()
            self.availableModels = models
        } catch {
            self.error = "Failed to fetch available models: \(error.localizedDescription)"
        }
    }

    func refreshDownloadedModels() {
        // WhisperKit downloads to: base/models/argmaxinc/whisperkit-coreml/<modelName>/
        let whisperKitDir = self.modelsDirectory
            .appendingPathComponent("models/argmaxinc/whisperkit-coreml")

        do {
            let contents = try FileManager.default.contentsOfDirectory(
                at: whisperKitDir,
                includingPropertiesForKeys: [.isDirectoryKey]
            )
            self.downloadedModels = contents
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .filter { !$0.lastPathComponent.hasPrefix(".") }
                .map(\.lastPathComponent)
            print("[ModelManager] Found downloaded models: \(self.downloadedModels)")
        } catch {
            // Also try direct directory (for manually placed models)
            do {
                let contents = try FileManager.default.contentsOfDirectory(
                    at: self.modelsDirectory,
                    includingPropertiesForKeys: [.isDirectoryKey]
                )
                self.downloadedModels = contents
                    .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                    .filter { !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "models" }
                    .map(\.lastPathComponent)
            } catch {
                self.downloadedModels = []
            }
        }
    }

    func downloadModel(
        _ modelName: String,
        onProgress: (@Sendable (_ progress: Double, _ message: String) -> Void)? = nil
    ) async throws {
        self.isDownloading = true
        self.error = nil
        defer { self.isDownloading = false }

        print("[ModelManager] Starting download of \(modelName)")
        onProgress?(0, "Starting download...")

        // Start a background task to monitor download progress
        let cacheDir = self.modelsDirectory
            .appendingPathComponent("models/argmaxinc/whisperkit-coreml/.cache/huggingface/download")
            .appendingPathComponent(modelName)

        let monitorTask = Task.detached {
            var lastReportedSize: Int64 = 0

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000) // 0.5 seconds

                // Calculate total size of files in cache directory
                let totalSize = Self.calculateDirectorySizeSync(at: cacheDir)

                if totalSize > lastReportedSize {
                    lastReportedSize = totalSize
                    let sizeMB = Double(totalSize) / 1_000_000.0
                    let message = String(format: "Downloading... %.1f MB", sizeMB)
                    onProgress?(0, message)
                }
            }
        }

        do {
            _ = try await WhisperKit.download(
                variant: modelName,
                downloadBase: self.modelsDirectory
            )
            monitorTask.cancel()
            onProgress?(100, "Download complete")
            print("[ModelManager] Download complete for \(modelName)")
            self.refreshDownloadedModels()
        } catch {
            monitorTask.cancel()
            self.error = "Failed to download model: \(error.localizedDescription)"
            throw error
        }
    }

    func deleteModel(_ modelName: String) throws {
        let modelPath = self.modelsDirectory.appendingPathComponent(modelName)
        try FileManager.default.removeItem(at: modelPath)
        self.refreshDownloadedModels()
    }

    func modelPath(for modelName: String) -> String? {
        // WhisperKit downloads to: base/models/argmaxinc/whisperkit-coreml/<modelName>/
        let whisperKitPath = self.modelsDirectory
            .appendingPathComponent("models/argmaxinc/whisperkit-coreml")
            .appendingPathComponent(modelName)

        if FileManager.default.fileExists(atPath: whisperKitPath.path) {
            return whisperKitPath.path
        }

        // Also check direct path (for manually placed models)
        let directPath = self.modelsDirectory.appendingPathComponent(modelName)
        if FileManager.default.fileExists(atPath: directPath.path) {
            return directPath.path
        }

        return nil
    }

    var whisperKitBaseDirectory: String {
        self.modelsDirectory.path
    }

    var recommendedModelName: String {
        WhisperModel.largeV3Turbo.rawValue
    }

    private nonisolated static func calculateDirectorySizeSync(at url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var totalSize: Int64 = 0
        while let fileURL = enumerator.nextObject() as? URL {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                totalSize += Int64(size)
            }
        }
        return totalSize
    }
}
