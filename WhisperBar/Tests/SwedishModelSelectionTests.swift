import Foundation
import Testing

@testable import WhisperBar

@Suite(.serialized)
@MainActor
struct SwedishModelSelectionTests {
    @Test
    func detectedSwedishUsesKBWhisperForTheFinalPass() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(
            projectRoot: root,
            appSupport: root.appendingPathComponent("support", isDirectory: true),
            stateDirectory: root.appendingPathComponent("state", isDirectory: true)
        )
        try paths.createRuntimeDirectories()
        try FileManager.default.createDirectory(
            at: paths.whisperModels.appendingPathComponent(
                WhisperModel.base.rawValue,
                isDirectory: true
            ),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: paths.whisperModels.appendingPathComponent(
                "models/mickekringai/kb-whisper-coreml/small",
                isDirectory: true
            ),
            withIntermediateDirectories: true
        )
        let sourceURL = paths.incoming.appendingPathComponent("swedish-meeting.m4a")
        try Data("fake audio".utf8).write(to: sourceURL)

        let engine = SwedishSelectionTranscriptionEngine()
        let pipeline = TranscriptionPipeline(
            modelManager: ModelManager(paths: paths),
            paths: paths,
            modelIdleTimeout: .seconds(60),
            engine: engine
        )
        pipeline.settings.enableDiarization = false
        pipeline.settings.enableFastDraft = false
        pipeline.settings.modelName = WhisperModel.largeV3Turbo.rawValue
        pipeline.settings.automaticModelSelection = true
        pipeline.settings.draftModelName = WhisperModel.base.rawValue
        pipeline.settings.language = .automatic
        pipeline.settings.outputFormats = [.txt, .json]

        pipeline.enqueue(sourceURL)
        try await Self.waitUntilFinished(pipeline)

        let loadedModels = await engine.loadedModels
        let request = await engine.transcriptionRequest
        #expect(loadedModels == [
            WhisperModel.base.rawValue,
            WhisperModel.kbSmall.rawValue,
        ])
        #expect(request?.modelName == WhisperModel.kbSmall.rawValue)
        #expect(request?.language == TranscriptionLanguage.swedish.rawValue)
        #expect(pipeline.lastResult?.modelName == WhisperModel.kbSmall.rawValue)
        #expect(pipeline.lastResult?.language == TranscriptionLanguage.swedish.rawValue)
        #expect(pipeline.lastResult?.languageConfidence == 0.97)

        let historyData = try Data(contentsOf: paths.historyFile)
        let history = try JSONDecoder().decode(
            [String: [Transcript]].self,
            from: historyData
        )
        #expect(history["transcripts"]?.first?.modelName == WhisperModel.kbSmall.rawValue)

        pipeline.cancelAll()
        await pipeline.releaseModelsAfterCurrentJobStops()
    }

    private static func waitUntilFinished(
        _ pipeline: TranscriptionPipeline
    ) async throws {
        for _ in 0 ..< 500 {
            if !pipeline.isProcessing,
               pipeline.currentFile == nil,
               pipeline.lastResult != nil
            {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for Swedish transcription")
    }
}

private actor SwedishSelectionTranscriptionEngine: NativeLanguageDetectionEngine {
    struct Request: Sendable {
        let modelName: String
        let language: String?
    }

    private var currentModel: String?
    private(set) var loadedModels: [String] = []
    private(set) var transcriptionRequest: Request?

    func loadModel(
        _ modelName: String,
        computeDevice _: ComputeDevice,
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) {
        self.currentModel = modelName
        self.loadedModels.append(modelName)
        onProgress?(EngineProgress(stage: .loading, percent: 10, detail: "Model ready"))
    }

    func detectLanguage(
        audioURL _: URL,
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) throws -> LanguageDetectionDecision {
        onProgress?(EngineProgress(stage: .detecting, percent: 20, detail: "Swedish detected"))
        let observation = LanguageDetectionObservation(
            language: "sv",
            confidence: 0.97,
            probabilities: ["sv": 0.97, "en": 0.03]
        )
        return LanguageDetectionDecision(
            language: "sv",
            confidence: 0.97,
            winningVotes: 3,
            sampleCount: 3,
            observations: [observation, observation, observation]
        )
    }

    func transcribe(
        audioURL _: URL,
        language: String?,
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) throws -> EngineTranscriptionOutput {
        guard let currentModel else {
            throw SwedishSelectionTestError.modelNotLoaded
        }
        self.transcriptionRequest = Request(modelName: currentModel, language: language)
        onProgress?(EngineProgress(stage: .transcribing, percent: 90, detail: "Transcribing"))
        return EngineTranscriptionOutput(
            result: AppTranscriptionResult(
                segments: [
                    AppTranscriptionSegment(
                        start: 0,
                        end: 3,
                        text: "Det här är svensk text."
                    ),
                ],
                language: language ?? "en",
                languageConfidence: 1,
                audioDuration: 3,
                processingTime: 0.01
            ),
            audioSamples: [],
            whisperResults: []
        )
    }

    func unloadModel() {
        self.currentModel = nil
    }
}

private enum SwedishSelectionTestError: Error {
    case modelNotLoaded
}
