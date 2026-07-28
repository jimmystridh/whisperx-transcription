import CoreML
import Foundation
import WhisperKit

struct AppTranscriptionSegment: Sendable, Identifiable {
    let id: UUID
    let start: Double
    let end: Double
    let text: String
    let words: [AppWordTiming]
    var speaker: String?

    init(
        start: Double,
        end: Double,
        text: String,
        words: [AppWordTiming] = [],
        speaker: String? = nil
    ) {
        self.id = UUID()
        self.start = start
        self.end = end
        self.text = text
        self.words = words
        self.speaker = speaker
    }
}

struct AppWordTiming: Sendable {
    let word: String
    let start: Double
    let end: Double
    var speaker: String?
}

struct AppTranscriptionResult: Sendable {
    let segments: [AppTranscriptionSegment]
    let language: String
    let languageConfidence: Double
    let audioDuration: Double
    let processingTime: Double
    let transcriptPhase: TranscriptPhase
    let modelName: String?

    init(
        segments: [AppTranscriptionSegment],
        language: String,
        languageConfidence: Double,
        audioDuration: Double,
        processingTime: Double,
        transcriptPhase: TranscriptPhase = .final,
        modelName: String? = nil
    ) {
        self.segments = segments
        self.language = language
        self.languageConfidence = languageConfidence
        self.audioDuration = audioDuration
        self.processingTime = processingTime
        self.transcriptPhase = transcriptPhase
        self.modelName = modelName
    }
}

struct EngineTranscriptionOutput: Sendable {
    let result: AppTranscriptionResult
    let audioSamples: [Float]
    let whisperResults: [TranscriptionResult]
}

enum TranscriptionStage: String, Sendable {
    case loading
    case detecting
    case transcribing
    case postProcessing = "post_processing"
    case complete
}

struct EngineProgress: Sendable {
    let stage: TranscriptionStage
    let percent: Double
    let detail: String
}

protocol NativeTranscriptionEngine: Sendable {
    func loadModel(
        _ modelName: String,
        computeDevice: ComputeDevice,
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) async throws

    func transcribe(
        audioURL: URL,
        language: String?,
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) async throws -> EngineTranscriptionOutput

    func unloadModel() async
}

protocol LiveDraftTranscriptionEngine: NativeTranscriptionEngine {
    func transcribe(
        audioSamples: [Float],
        language: String?,
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) async throws -> EngineTranscriptionOutput
}

protocol NativeLanguageDetectionEngine: NativeTranscriptionEngine {
    func detectLanguage(
        audioURL: URL,
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) async throws -> LanguageDetectionDecision
}

enum TranscriptionLanguage: String, CaseIterable, Codable, Sendable {
    case automatic
    case swedish = "sv"
    case english = "en"

    var displayName: String {
        switch self {
        case .automatic: "Automatic"
        case .swedish: "Swedish"
        case .english: "English"
        }
    }

    var languageCode: String? {
        self == .automatic ? nil : self.rawValue
    }
}

enum ComputeDevice: String, CaseIterable, Codable, Sendable {
    case automatic = "auto"
    case cpuOnly = "cpu"
    case cpuAndGPU = "cpu_gpu"
    case cpuAndNeuralEngine = "cpu_ane"
    case all

    var displayName: String {
        switch self {
        case .automatic: "Automatic (Recommended)"
        case .cpuOnly: "CPU Only"
        case .cpuAndGPU: "CPU + GPU"
        case .cpuAndNeuralEngine: "CPU + Neural Engine"
        case .all: "All Units"
        }
    }

    var modelComputeOptions: ModelComputeOptions? {
        guard self != .automatic else { return nil }

        let computeUnits: MLComputeUnits = switch self {
        case .automatic: .all
        case .cpuOnly: .cpuOnly
        case .cpuAndGPU: .cpuAndGPU
        case .cpuAndNeuralEngine: .cpuAndNeuralEngine
        case .all: .all
        }

        return ModelComputeOptions(
            melCompute: computeUnits,
            audioEncoderCompute: computeUnits,
            textDecoderCompute: computeUnits
        )
    }
}

actor WhisperKitEngine {
    private var whisperKit: WhisperKit?
    private var currentModelName: String?
    private var currentComputeDevice: ComputeDevice?
    private let modelManager: ModelManager

    init(modelManager: ModelManager) {
        self.modelManager = modelManager
    }

    func loadModel(
        _ modelName: String,
        computeDevice: ComputeDevice = .automatic,
        onProgress: (@Sendable (EngineProgress) -> Void)? = nil
    ) async throws {
        if self.currentModelName == modelName,
           self.currentComputeDevice == computeDevice,
           self.whisperKit != nil
        {
            return
        }

        if let whisperKit = self.whisperKit {
            await whisperKit.unloadModels()
            self.whisperKit = nil
            self.currentModelName = nil
            self.currentComputeDevice = nil
        }

        onProgress?(EngineProgress(
            stage: .loading,
            percent: 5,
            detail: "Loading model; first use may optimize it for this Mac"
        ))

        let modelPath = await self.modelManager.modelPath(for: modelName)
        let downloadBase = await self.modelManager.whisperKitBaseDirectory
        let model = WhisperModel(rawValue: modelName)
        let config = WhisperKitConfig(
            model: model?.downloadVariant ?? modelName,
            downloadBase: modelPath == nil ? downloadBase : nil,
            modelRepo: model?.downloadRepository,
            modelFolder: modelPath,
            computeOptions: computeDevice.modelComputeOptions,
            verbose: false,
            prewarm: false,
            load: true,
            download: true
        )

        self.whisperKit = try await WhisperKit(config)
        self.currentModelName = modelName
        self.currentComputeDevice = computeDevice

        onProgress?(EngineProgress(stage: .loading, percent: 10, detail: "Model ready"))
    }

    func transcribe(
        audioURL: URL,
        language: String? = nil,
        onProgress: (@Sendable (EngineProgress) -> Void)? = nil
    ) async throws -> EngineTranscriptionOutput {
        guard self.whisperKit != nil else {
            throw WhisperKitEngineError.modelNotLoaded
        }

        let startTime = Date()
        onProgress?(EngineProgress(stage: .loading, percent: 12, detail: "Loading audio"))

        let audioSamples = try AudioProcessor.loadAudioAsFloatArray(fromPath: audioURL.path)
        try Task.checkCancellation()

        guard !audioSamples.isEmpty else {
            throw WhisperKitEngineError.emptyAudio
        }

        return try await self.transcribe(
            audioSamples: audioSamples,
            language: language,
            onProgress: onProgress,
            startedAt: startTime
        )
    }

    func transcribe(
        audioSamples: [Float],
        language: String? = nil,
        onProgress: (@Sendable (EngineProgress) -> Void)? = nil
    ) async throws -> EngineTranscriptionOutput {
        guard self.whisperKit != nil else {
            throw WhisperKitEngineError.modelNotLoaded
        }
        guard !audioSamples.isEmpty else {
            throw WhisperKitEngineError.emptyAudio
        }

        return try await self.transcribe(
            audioSamples: audioSamples,
            language: language,
            onProgress: onProgress,
            startedAt: Date()
        )
    }

    func detectLanguage(
        audioURL: URL,
        onProgress: (@Sendable (EngineProgress) -> Void)? = nil
    ) async throws -> LanguageDetectionDecision {
        guard self.whisperKit != nil else {
            throw WhisperKitEngineError.modelNotLoaded
        }

        let audioSamples = try AudioProcessor.loadAudioAsFloatArray(fromPath: audioURL.path)
        try Task.checkCancellation()
        guard !audioSamples.isEmpty else {
            throw WhisperKitEngineError.emptyAudio
        }
        return try await self.detectLanguage(
            audioSamples: audioSamples,
            onProgress: onProgress
        )
    }

    private func transcribe(
        audioSamples: [Float],
        language: String?,
        onProgress: (@Sendable (EngineProgress) -> Void)?,
        startedAt startTime: Date
    ) async throws -> EngineTranscriptionOutput {
        guard let whisperKit = self.whisperKit else {
            throw WhisperKitEngineError.modelNotLoaded
        }

        let audioDuration = Double(audioSamples.count) / Double(WhisperKit.sampleRate)
        onProgress?(EngineProgress(
            stage: .loading,
            percent: 15,
            detail: "Audio loaded (\(Self.durationDescription(audioDuration)))"
        ))

        let detectedLanguage: String
        let languageConfidence: Double
        if let language {
            detectedLanguage = language
            languageConfidence = 1
        } else {
            let detection = try await self.detectLanguage(
                audioSamples: audioSamples,
                onProgress: onProgress
            )
            detectedLanguage = detection.language
            languageConfidence = detection.confidence
            onProgress?(EngineProgress(
                stage: .detecting,
                percent: 20,
                detail: "Detected \(detectedLanguage.uppercased()) "
                    + "(\(detection.winningVotes)/\(detection.sampleCount) samples)"
            ))
        }

        let options = DecodingOptions(
            language: detectedLanguage,
            temperature: 0,
            temperatureIncrementOnFallback: 0.2,
            temperatureFallbackCount: 5,
            usePrefillPrompt: true,
            detectLanguage: false,
            skipSpecialTokens: true,
            wordTimestamps: true,
            compressionRatioThreshold: 2.4,
            logProbThreshold: -1,
            firstTokenLogProbThreshold: -1.5,
            noSpeechThreshold: 0.6,
            chunkingStrategy: .vad
        )

        onProgress?(EngineProgress(stage: .transcribing, percent: 22, detail: "Transcribing speech"))
        let results = try await whisperKit.transcribe(
            audioArray: audioSamples,
            decodeOptions: options
        ) { progress in
            let processedSeconds = Double(progress.windowId + 1) * 30
            let completed = processedSeconds / max(30, audioDuration)
            let percent = 22 + min(63, max(0, completed * 63))
            onProgress?(EngineProgress(
                stage: .transcribing,
                percent: percent,
                detail: progress.text.isEmpty ? "Transcribing speech" : "Transcribing speech…"
            ))
            return !Task.isCancelled
        }
        try Task.checkCancellation()

        onProgress?(EngineProgress(
            stage: .postProcessing,
            percent: 85,
            detail: "Preparing word timestamps"
        ))

        let processingTime = Date().timeIntervalSince(startTime)
        let result = AppTranscriptionResult(
            segments: Self.convertToSegments(results),
            language: detectedLanguage,
            languageConfidence: languageConfidence,
            audioDuration: audioDuration,
            processingTime: processingTime
        )

        return EngineTranscriptionOutput(
            result: result,
            audioSamples: audioSamples,
            whisperResults: results
        )
    }

    private func detectLanguage(
        audioSamples: [Float],
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) async throws -> LanguageDetectionDecision {
        guard let whisperKit = self.whisperKit else {
            throw WhisperKitEngineError.modelNotLoaded
        }

        let ranges = LanguageDetectionStrategy.sampleRanges(
            sampleCount: audioSamples.count,
            sampleRate: WhisperKit.sampleRate
        )
        var observations: [LanguageDetectionObservation] = []

        for (index, range) in ranges.enumerated() {
            onProgress?(EngineProgress(
                stage: .detecting,
                percent: 17 + 3 * Double(index) / Double(max(1, ranges.count)),
                detail: "Detecting language sample \(index + 1) of \(ranges.count)"
            ))
            let detection = try await whisperKit.detectLangauge(
                audioArray: Array(audioSamples[range])
            )
            try Task.checkCancellation()
            let probabilities = detection.langProbs.mapValues {
                min(1, max(0, exp(Double($0))))
            }
            observations.append(LanguageDetectionObservation(
                language: detection.language,
                confidence: probabilities[detection.language] ?? 0,
                probabilities: probabilities
            ))
        }

        guard let decision = LanguageDetectionStrategy.decide(from: observations) else {
            throw WhisperKitEngineError.emptyAudio
        }
        return decision
    }

    func unloadModel() async {
        await self.whisperKit?.unloadModels()
        self.whisperKit = nil
        self.currentModelName = nil
        self.currentComputeDevice = nil
    }

    private static func convertToSegments(_ results: [TranscriptionResult]) -> [AppTranscriptionSegment] {
        results.flatMap { result in
            result.segments.map { segment in
                let words = segment.words?.map { word in
                    AppWordTiming(
                        word: word.word,
                        start: Double(word.start),
                        end: Double(word.end),
                        speaker: nil
                    )
                } ?? []

                return AppTranscriptionSegment(
                    start: Double(segment.start),
                    end: Double(segment.end),
                    text: segment.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    words: words
                )
            }
        }
    }

    private static func durationDescription(_ duration: Double) -> String {
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        return minutes > 0 ? "\(minutes)m \(seconds)s" : "\(seconds)s"
    }
}

extension WhisperKitEngine: LiveDraftTranscriptionEngine, NativeLanguageDetectionEngine {}

enum WhisperKitEngineError: LocalizedError {
    case modelNotLoaded
    case emptyAudio

    var errorDescription: String? {
        switch self {
        case .modelNotLoaded:
            "No transcription model is loaded."
        case .emptyAudio:
            "The selected audio file contains no samples."
        }
    }
}
