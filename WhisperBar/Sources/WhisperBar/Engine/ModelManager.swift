import Foundation
import WhisperKit

enum WhisperModel: String, CaseIterable, Codable, Sendable {
    case tiny = "openai_whisper-tiny"
    case base = "openai_whisper-base"
    case small = "openai_whisper-small"
    case medium = "openai_whisper-medium"
    case largeV3 = "openai_whisper-large-v3-v20240930_626MB"
    case largeV3Turbo = "openai_whisper-large-v3-v20240930_turbo_632MB"
    case kbBase = "KBLab/kb-whisper-base"
    case kbSmall = "KBLab/kb-whisper-small"
    case kbMedium = "KBLab/kb-whisper-medium"
    case kbLarge = "KBLab/kb-whisper-large"

    var displayName: String {
        switch self {
        case .tiny: "Tiny (Fastest)"
        case .base: "Base (Fast Draft)"
        case .small: "Small"
        case .medium: "Medium"
        case .largeV3: "Large v3 (Best Accuracy)"
        case .largeV3Turbo: "Large v3 Turbo (Recommended)"
        case .kbBase: "KB-Whisper Base (Swedish)"
        case .kbSmall: "KB-Whisper Small (Swedish Default)"
        case .kbMedium: "KB-Whisper Medium (Swedish)"
        case .kbLarge: "KB-Whisper Large (Best Swedish Accuracy)"
        }
    }

    var isRecommended: Bool {
        self == .largeV3Turbo
    }

    var downloadRepository: String {
        self.isKBWhisper
            ? "mickekringai/kb-whisper-coreml"
            : "argmaxinc/whisperkit-coreml"
    }

    var downloadVariant: String {
        switch self {
        case .kbBase: "base"
        case .kbSmall: "small"
        case .kbMedium: "medium"
        case .kbLarge: "large"
        default: self.rawValue
        }
    }

    var isKBWhisper: Bool {
        switch self {
        case .kbBase, .kbSmall, .kbMedium, .kbLarge: true
        default: false
        }
    }
}

enum TranscriptionModelSelection {
    static let defaultSwedishModel = WhisperModel.kbSmall

    static func finalModelName(
        configuredModelName: String,
        usesAutomaticSelection: Bool,
        languageCode: String?
    ) -> String {
        guard usesAutomaticSelection,
              languageCode?
              .lowercased()
              .split(separator: "-", maxSplits: 1)
              .first == "sv"
        else {
            return configuredModelName
        }

        return self.defaultSwedishModel.rawValue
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

        var downloadedModels = (try? FileManager.default.contentsOfDirectory(
            at: modelRepository,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ))?
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
            .sorted() ?? []

        downloadedModels.append(contentsOf: WhisperModel.allCases
            .filter(\.isKBWhisper)
            .filter { self.modelPath(for: $0.rawValue) != nil }
            .map(\.rawValue))
        self.downloadedModels = Array(Set(downloadedModels)).sorted()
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
            let model = WhisperModel(rawValue: modelName)
            _ = try await WhisperKit.download(
                variant: model?.downloadVariant ?? modelName,
                downloadBase: self.paths.whisperModels,
                from: model?.downloadRepository ?? "argmaxinc/whisperkit-coreml"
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
        let model = WhisperModel(rawValue: modelName)
        let repository = model?.downloadRepository ?? "argmaxinc/whisperkit-coreml"
        let variant = model?.downloadVariant ?? modelName
        let repositoryPath = self.paths.whisperModels
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(repository, isDirectory: true)
            .appendingPathComponent(variant, isDirectory: true)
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
