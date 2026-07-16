import AVFoundation
import CoreML
import Foundation
@preconcurrency import WhisperKit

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
}

enum TranscriptionStage: String, Sendable {
    case loading = "loading"
    case detecting = "detecting"
    case transcribing = "transcribing"
    case postProcessing = "post_processing"
    case complete = "complete"

    var displayName: String {
        switch self {
        case .loading: "Loading audio"
        case .detecting: "Detecting language"
        case .transcribing: "Transcribing"
        case .postProcessing: "Post-processing"
        case .complete: "Complete"
        }
    }
}

struct EngineProgress: Sendable {
    let stage: TranscriptionStage
    let percent: Double
    let detail: String
}

enum ComputeDevice: String, CaseIterable, Sendable {
    case automatic = "auto"
    case cpuOnly = "cpu"
    case cpuAndGPU = "cpu_gpu"
    case cpuAndNeuralEngine = "cpu_ane"
    case all = "all"

    var displayName: String {
        switch self {
        case .automatic: "Automatic (Recommended)"
        case .cpuOnly: "CPU Only"
        case .cpuAndGPU: "CPU + GPU"
        case .cpuAndNeuralEngine: "CPU + Neural Engine"
        case .all: "All Units"
        }
    }

    var mlComputeUnits: MLComputeUnits {
        switch self {
        case .automatic: .all
        case .cpuOnly: .cpuOnly
        case .cpuAndGPU: .cpuAndGPU
        case .cpuAndNeuralEngine: .cpuAndNeuralEngine
        case .all: .all
        }
    }
}

actor WhisperKitEngine {
    private var whisperKit: WhisperKit?
    private var currentModelName: String?
    private let modelManager: ModelManager

    init(modelManager: ModelManager) {
        self.modelManager = modelManager
    }

    func loadModel(
        _ modelName: String,
        computeUnits: MLComputeUnits = .cpuAndNeuralEngine,
        onProgress: (@Sendable (EngineProgress) -> Void)? = nil
    ) async throws {
        if self.currentModelName == modelName, self.whisperKit != nil {
            print("[WhisperKitEngine] Model \(modelName) already loaded")
            return
        }

        onProgress?(EngineProgress(stage: .loading, percent: 5, detail: "Loading \(modelName) model"))

        let modelPath = await self.modelManager.modelPath(for: modelName)
        let downloadBaseURL = await URL(fileURLWithPath: self.modelManager.whisperKitBaseDirectory)

        print("[WhisperKitEngine] Model path: \(modelPath ?? "nil")")
        print("[WhisperKitEngine] Download base: \(downloadBaseURL.path)")

        let config = WhisperKitConfig(
            model: modelName,
            downloadBase: modelPath == nil ? downloadBaseURL : nil,
            modelFolder: modelPath,
            computeOptions: ModelComputeOptions(
                audioEncoderCompute: computeUnits,
                textDecoderCompute: computeUnits
            ),
            verbose: true,
            prewarm: true
        )

        print("[WhisperKitEngine] Initializing WhisperKit...")
        self.whisperKit = try await WhisperKit(config)
        self.currentModelName = modelName

        print("[WhisperKitEngine] Model loaded successfully")
        onProgress?(EngineProgress(stage: .loading, percent: 10, detail: "Model loaded"))
    }

    func transcribe(
        audioURL: URL,
        language: String? = nil,
        onProgress: (@Sendable (EngineProgress) -> Void)? = nil
    ) async throws -> AppTranscriptionResult {
        guard let whisperKit = self.whisperKit else {
            throw WhisperKitEngineError.modelNotLoaded
        }

        let startTime = Date()

        onProgress?(EngineProgress(stage: .loading, percent: 5, detail: "Loading audio file"))

        let audioSamples = try await self.loadAudio(from: audioURL)
        let audioDuration = Double(audioSamples.count) / 16000.0

        onProgress?(EngineProgress(stage: .loading, percent: 10, detail: "Audio loaded (\(String(format: "%.1f", audioDuration))s)"))

        var detectedLanguage = language
        var languageConfidence: Double = 1.0

        if language == nil {
            onProgress?(EngineProgress(stage: .detecting, percent: 15, detail: "Detecting language"))
            let detection = try await self.detectLanguage(from: audioSamples, whisperKit: whisperKit)
            detectedLanguage = detection.language
            languageConfidence = detection.confidence
            onProgress?(EngineProgress(stage: .detecting, percent: 20, detail: "Detected: \(detection.language.uppercased())"))
        }

        onProgress?(EngineProgress(stage: .transcribing, percent: 25, detail: "Starting transcription"))

        let options = DecodingOptions(
            language: detectedLanguage,
            temperature: 0.0,
            temperatureFallbackCount: 3,
            sampleLength: 224,
            usePrefillPrompt: true,
            usePrefillCache: true,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: true,
            clipTimestamps: [],
            noSpeechThreshold: 0.6,
            compressionRatioThreshold: 2.4,
            logProbThreshold: -1.0
        )

        var lastProgress: Double = 25

        let results = try await whisperKit.transcribe(
            audioArray: audioSamples,
            decodeOptions: options,
            callback: { progress in
                let percent = 25 + min(65.0, 65.0 * (progress.timings.decodingLoop / max(0.001, audioDuration)))
                if percent > lastProgress + 1 {
                    lastProgress = percent
                    onProgress?(EngineProgress(
                        stage: .transcribing,
                        percent: percent,
                        detail: "Transcribing..."
                    ))
                }
                return nil
            }
        )

        onProgress?(EngineProgress(stage: .postProcessing, percent: 90, detail: "Processing results"))

        let segments = self.convertToSegments(results)

        let processingTime = Date().timeIntervalSince(startTime)

        onProgress?(EngineProgress(stage: .complete, percent: 100, detail: "Complete"))

        return AppTranscriptionResult(
            segments: segments,
            language: detectedLanguage ?? "en",
            languageConfidence: languageConfidence,
            audioDuration: audioDuration,
            processingTime: processingTime
        )
    }

    private func loadAudio(from url: URL) async throws -> [Float] {
        let audioFile = try AVAudioFile(forReading: url)
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        )!

        let frameCount = AVAudioFrameCount(audioFile.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: audioFile.processingFormat, frameCapacity: frameCount) else {
            throw WhisperKitEngineError.audioLoadFailed
        }

        try audioFile.read(into: buffer)

        let converter = AVAudioConverter(from: audioFile.processingFormat, to: format)!
        let ratio = 16000.0 / audioFile.processingFormat.sampleRate
        let outputFrameCount = AVAudioFrameCount(Double(frameCount) * ratio)
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: outputFrameCount) else {
            throw WhisperKitEngineError.audioLoadFailed
        }

        var error: NSError?
        converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            outStatus.pointee = .haveData
            return buffer
        }

        if let error = error {
            throw error
        }

        guard let floatData = outputBuffer.floatChannelData else {
            throw WhisperKitEngineError.audioLoadFailed
        }

        return Array(UnsafeBufferPointer(start: floatData[0], count: Int(outputBuffer.frameLength)))
    }

    private func detectLanguage(
        from samples: [Float],
        whisperKit: WhisperKit
    ) async throws -> (language: String, confidence: Double) {
        let samplePositions: [(start: Int, end: Int)] = {
            let totalSamples = samples.count
            let sampleRate = 16000

            if totalSamples > sampleRate * 120 {
                return [
                    (30 * sampleRate, 90 * sampleRate),
                    (totalSamples / 2 - 30 * sampleRate, totalSamples / 2 + 30 * sampleRate),
                ]
            } else if totalSamples > sampleRate * 60 {
                return [
                    (10 * sampleRate, 50 * sampleRate),
                    (totalSamples / 2, min(totalSamples - 10 * sampleRate, totalSamples / 2 + 40 * sampleRate)),
                ]
            } else {
                return [(5 * sampleRate, min(totalSamples - 5 * sampleRate, 55 * sampleRate))]
            }
        }()

        var languageVotes: [String: Int] = [:]

        for (start, end) in samplePositions {
            let clampedStart = max(0, min(start, samples.count - 1000))
            let clampedEnd = min(samples.count, max(clampedStart + 1000, end))
            let sampleSlice = Array(samples[clampedStart..<clampedEnd])

            let result = try await whisperKit.transcribe(
                audioArray: sampleSlice,
                decodeOptions: DecodingOptions(sampleLength: 32)
            )

            if let detected = result.first?.language {
                languageVotes[detected, default: 0] += 1
            }
        }

        let bestLanguage = languageVotes.max(by: { $0.value < $1.value })?.key ?? "en"
        let confidence = Double(languageVotes[bestLanguage] ?? 0) / Double(max(1, samplePositions.count))

        return (bestLanguage, confidence)
    }

    private func convertToSegments(_ results: [TranscriptionResult]) -> [AppTranscriptionSegment] {
        var segments: [AppTranscriptionSegment] = []

        for result in results {
            for segment in result.segments {
                let words = segment.words?.map { word in
                    AppWordTiming(
                        word: word.word,
                        start: Double(word.start),
                        end: Double(word.end),
                        speaker: nil
                    )
                } ?? []

                segments.append(AppTranscriptionSegment(
                    start: Double(segment.start),
                    end: Double(segment.end),
                    text: segment.text.trimmingCharacters(in: .whitespaces),
                    words: words,
                    speaker: nil
                ))
            }
        }

        return segments
    }

    func unloadModel() {
        self.whisperKit = nil
        self.currentModelName = nil
    }
}

enum WhisperKitEngineError: LocalizedError {
    case modelNotLoaded
    case audioLoadFailed
    case transcriptionFailed(String)

    var errorDescription: String? {
        switch self {
        case .modelNotLoaded:
            "No model is loaded. Please load a model first."
        case .audioLoadFailed:
            "Failed to load audio file."
        case let .transcriptionFailed(reason):
            "Transcription failed: \(reason)"
        }
    }
}
