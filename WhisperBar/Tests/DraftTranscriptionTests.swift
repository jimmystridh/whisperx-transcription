import Foundation
import Testing

@testable import WhisperBar

@Suite(.serialized)
@MainActor
struct DraftTranscriptionTests {
    @Test
    func publishesDraftThenReplacesItWithFinalTranscriptAtStablePaths() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = AppPaths(
            projectRoot: root,
            appSupport: root.appendingPathComponent("support", isDirectory: true),
            stateDirectory: root.appendingPathComponent("state", isDirectory: true)
        )
        try paths.createRuntimeDirectories()
        for model in [WhisperModel.base.rawValue, WhisperModel.small.rawValue] {
            try FileManager.default.createDirectory(
                at: paths.whisperModels.appendingPathComponent(model, isDirectory: true),
                withIntermediateDirectories: true
            )
        }

        let sourceURL = paths.incoming.appendingPathComponent("meeting.m4a")
        try Data("fake audio".utf8).write(to: sourceURL)
        let engine = DraftGateTranscriptionEngine(
            draftModel: WhisperModel.base.rawValue,
            finalModel: WhisperModel.small.rawValue
        )
        let modelManager = ModelManager(paths: paths)
        let pipeline = TranscriptionPipeline(
            modelManager: modelManager,
            paths: paths,
            modelIdleTimeout: .seconds(60),
            engine: engine
        )
        pipeline.settings.enableFastDraft = true
        pipeline.settings.draftModelName = WhisperModel.base.rawValue
        pipeline.settings.modelName = WhisperModel.small.rawValue
        pipeline.settings.enableDiarization = false
        pipeline.settings.outputFormats = [.srt]

        pipeline.enqueue(sourceURL)

        let draftHistory = try await Self.waitForHistory(
            at: paths.historyFile,
            phase: .draft
        )
        #expect(draftHistory.count == 1)
        let draftRecord = try #require(draftHistory.first)
        #expect(draftRecord.modelName == WhisperModel.base.rawValue)
        #expect(draftRecord.success)
        var finalIsWaiting = await engine.isFinalWaiting
        for _ in 0 ..< 100 where !finalIsWaiting {
            try await Task.sleep(for: .milliseconds(10))
            finalIsWaiting = await engine.isFinalWaiting
        }
        #expect(finalIsWaiting)

        let outputURL = URL(fileURLWithPath: draftRecord.transcriptPath)
        #expect(try String(contentsOf: outputURL, encoding: .utf8).contains("Fast draft text"))
        let jsonURL = paths.transcripts.appendingPathComponent("formats/meeting.json")
        let srtURL = paths.transcripts.appendingPathComponent("formats/meeting.srt")
        #expect(FileManager.default.fileExists(atPath: srtURL.path))
        let draftJSON = try Self.readJSON(jsonURL)
        #expect(draftJSON["transcriptPhase"] as? String == TranscriptPhase.draft.rawValue)
        #expect(draftJSON["modelName"] as? String == WhisperModel.base.rawValue)

        await engine.releaseFinalPass()

        let finalHistory = try await Self.waitForHistory(
            at: paths.historyFile,
            phase: .final
        )
        #expect(finalHistory.count == 1)
        let finalRecord = try #require(finalHistory.first)
        #expect(finalRecord.id == draftRecord.id)
        #expect(finalRecord.transcriptPath == draftRecord.transcriptPath)
        #expect(finalRecord.modelName == WhisperModel.small.rawValue)
        #expect(try String(contentsOf: outputURL, encoding: .utf8).contains("Accurate final text"))

        let finalJSON = try Self.readJSON(jsonURL)
        #expect(finalJSON["transcriptPhase"] as? String == TranscriptPhase.final.rawValue)
        #expect(finalJSON["modelName"] as? String == WhisperModel.small.rawValue)
        #expect(!FileManager.default.fileExists(atPath: sourceURL.path))
        #expect(FileManager.default.fileExists(
            atPath: paths.archive.appendingPathComponent(sourceURL.lastPathComponent).path
        ))
    }

    @Test
    func legacyHistoryWithoutPhaseDecodesAsFinal() throws {
        let data = Data(
            """
            {
              "id": "legacy",
              "original_filename": "meeting.m4a",
              "transcript_path": "/tmp/meeting.txt",
              "completed_at": "2026-07-16T12:00:00Z",
              "duration_seconds": 60,
              "language": "sv",
              "speaker_count": 2,
              "success": true,
              "error": null
            }
            """.utf8
        )

        let transcript = try JSONDecoder().decode(Transcript.self, from: data)

        #expect(transcript.transcriptPhase == .final)
        #expect(!transcript.isDraft)
        #expect(transcript.modelName == nil)
    }

    @Test
    func previewLoadsSearchableDraftWithoutSpeakersAndRefreshesToFinal() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let paths = AppPaths(
            projectRoot: directory,
            appSupport: directory.appendingPathComponent("support", isDirectory: true),
            stateDirectory: directory.appendingPathComponent("state", isDirectory: true)
        )
        try paths.createRuntimeDirectories()
        let jsonURL = directory.appendingPathComponent("meeting.json")
        try Self.previewJSON(
            phase: .draft,
            model: WhisperModel.base.rawValue,
            text: "An early searchable thought"
        ).write(to: jsonURL)
        let store = try TranscriptPreviewStore(fileURL: jsonURL, paths: paths)

        #expect(store.isDraft)
        #expect(store.excerpts(matching: "searchable").count == 1)
        #expect(store.excerpts(matching: "absent").isEmpty)

        try Self.previewJSON(
            phase: .final,
            model: WhisperModel.largeV3Turbo.rawValue,
            text: "The accurate final thought"
        ).write(to: jsonURL, options: .atomic)
        store.refresh()

        #expect(!store.isDraft)
        #expect(store.snapshot.modelName == WhisperModel.largeV3Turbo.rawValue)
        #expect(store.excerpts(matching: "accurate").first?.text == "The accurate final thought")
    }

    @Test
    func finalFailureKeepsSuccessfulDraftAvailableAndMarkedForReview() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(
            projectRoot: root,
            appSupport: root.appendingPathComponent("support", isDirectory: true),
            stateDirectory: root.appendingPathComponent("state", isDirectory: true)
        )
        try paths.createRuntimeDirectories()
        for model in [WhisperModel.base.rawValue, WhisperModel.small.rawValue] {
            try FileManager.default.createDirectory(
                at: paths.whisperModels.appendingPathComponent(model, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        let sourceURL = paths.incoming.appendingPathComponent("failure.m4a")
        try Data("fake audio".utf8).write(to: sourceURL)
        let pipeline = TranscriptionPipeline(
            modelManager: ModelManager(paths: paths),
            paths: paths,
            modelIdleTimeout: .seconds(60),
            engine: FinalFailureTranscriptionEngine()
        )
        pipeline.settings.enableFastDraft = true
        pipeline.settings.draftModelName = WhisperModel.base.rawValue
        pipeline.settings.modelName = WhisperModel.small.rawValue
        pipeline.settings.enableDiarization = false
        pipeline.settings.outputFormats = [.txt, .json]

        pipeline.enqueue(sourceURL)
        try await Self.waitUntilIdle(pipeline)

        let data = try Data(contentsOf: paths.historyFile)
        let history = try JSONDecoder().decode([String: [Transcript]].self, from: data)
        let record = try #require(history["transcripts"]?.first)
        #expect(record.isDraft)
        #expect(record.success)
        #expect(record.error?.contains("Draft available") == true)
        #expect(FileManager.default.fileExists(atPath: record.transcriptPath))
        #expect(try String(contentsOfFile: record.transcriptPath).contains("Fast draft survives"))
        #expect(FileManager.default.fileExists(atPath: sourceURL.path))
    }

    private static func waitForHistory(
        at historyURL: URL,
        phase: TranscriptPhase
    ) async throws -> [Transcript] {
        for _ in 0 ..< 500 {
            if let data = try? Data(contentsOf: historyURL),
               let history = try? JSONDecoder().decode([String: [Transcript]].self, from: data),
               history["transcripts"]?.first?.transcriptPhase == phase
            {
                return history["transcripts"] ?? []
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for \(phase.rawValue) history")
        return []
    }

    private static func readJSON(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func waitUntilIdle(_ pipeline: TranscriptionPipeline) async throws {
        for _ in 0 ..< 500 {
            if !pipeline.isProcessing,
               pipeline.currentFile == nil,
               pipeline.error != nil
            {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for the pipeline to become idle")
    }

    private static func previewJSON(
        phase: TranscriptPhase,
        model: String,
        text: String
    ) -> Data {
        Data(
            """
            {
              "language": "en",
              "modelName": "\(model)",
              "processingTime": 1.0,
              "transcriptPhase": "\(phase.rawValue)",
              "segments": [
                {"start": 0.0, "end": 3.0, "text": "\(text)"}
              ]
            }
            """.utf8
        )
    }
}

private actor DraftGateTranscriptionEngine: NativeTranscriptionEngine {
    private let draftModel: String
    private let finalModel: String
    private var currentModel: String?
    private var finalContinuation: CheckedContinuation<Void, Never>?
    private(set) var isFinalWaiting = false
    private var finalReleased = false

    init(draftModel: String, finalModel: String) {
        self.draftModel = draftModel
        self.finalModel = finalModel
    }

    func loadModel(
        _ modelName: String,
        computeDevice _: ComputeDevice,
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) async throws {
        self.currentModel = modelName
        onProgress?(EngineProgress(stage: .loading, percent: 10, detail: "Model ready"))
    }

    func transcribe(
        audioURL _: URL,
        language _: String?,
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) async throws -> EngineTranscriptionOutput {
        guard let model = self.currentModel else {
            throw DraftGateError.modelNotLoaded
        }
        if model == self.finalModel, !self.finalReleased {
            self.isFinalWaiting = true
            await withCheckedContinuation { continuation in
                self.finalContinuation = continuation
            }
        }

        let text = model == self.draftModel ? "Fast draft text" : "Accurate final text"
        onProgress?(EngineProgress(stage: .transcribing, percent: 85, detail: text))
        let result = AppTranscriptionResult(
            segments: [
                AppTranscriptionSegment(start: 0, end: 4, text: text),
            ],
            language: "en",
            languageConfidence: 0.99,
            audioDuration: 4,
            processingTime: 0.01
        )
        return EngineTranscriptionOutput(
            result: result,
            audioSamples: [],
            whisperResults: []
        )
    }

    func releaseFinalPass() {
        self.finalReleased = true
        self.isFinalWaiting = false
        self.finalContinuation?.resume()
        self.finalContinuation = nil
    }

    func unloadModel() {
        self.currentModel = nil
    }
}

private enum DraftGateError: Error {
    case modelNotLoaded
}

private actor FinalFailureTranscriptionEngine: NativeTranscriptionEngine {
    private var currentModel: String?

    func loadModel(
        _ modelName: String,
        computeDevice _: ComputeDevice,
        onProgress _: (@Sendable (EngineProgress) -> Void)?
    ) {
        self.currentModel = modelName
    }

    func transcribe(
        audioURL _: URL,
        language _: String?,
        onProgress _: (@Sendable (EngineProgress) -> Void)?
    ) throws -> EngineTranscriptionOutput {
        guard self.currentModel == WhisperModel.base.rawValue else {
            throw FinalFailureError.expectedFailure
        }
        return EngineTranscriptionOutput(
            result: AppTranscriptionResult(
                segments: [AppTranscriptionSegment(start: 0, end: 2, text: "Fast draft survives")],
                language: "en",
                languageConfidence: 0.9,
                audioDuration: 2,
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

private enum FinalFailureError: LocalizedError {
    case expectedFailure

    var errorDescription: String? {
        "The final model failed intentionally"
    }
}
