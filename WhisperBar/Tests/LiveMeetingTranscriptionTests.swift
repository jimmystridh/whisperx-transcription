@preconcurrency import AVFoundation
import Foundation
import Testing

@testable import WhisperBar

@Suite(.serialized)
@MainActor
struct LiveMeetingTranscriptionTests {
    @Test
    func publishesSearchableDraftBeforeMeetingEnds() async throws {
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
            at: paths.whisperModels.appendingPathComponent(WhisperModel.base.rawValue),
            withIntermediateDirectories: true
        )

        var settings = PipelineSettings()
        settings.draftModelName = WhisperModel.base.rawValue
        settings.language = .english
        settings.computeDevice = .cpuOnly
        let audioBuffer = LiveMeetingAudioBuffer()
        let engine = FakeLiveTranscriptionEngine()
        let transcriber = LiveMeetingTranscriber(
            modelManager: ModelManager(paths: paths),
            paths: paths,
            audioBuffer: audioBuffer,
            engine: engine,
            chunkDuration: 0.1,
            overlapDuration: 0.02,
            minimumFlushDuration: 0.02,
            pollInterval: .milliseconds(5),
            settingsProvider: { settings }
        )
        let startedAt = Date()
        let target = Self.target()

        transcriber.startSession(target: target, startedAt: startedAt)
        let noteReference = try #require(transcriber.noteReference)
        #expect(transcriber.draftURL == nil)
        try TranscriptNoteRepository(paths: paths).save(
            reference: noteReference,
            title: "Live architecture review",
            notes: "Capture the decision before the transcript is ready."
        )
        let samples = [Float](repeating: 0.25, count: 4_000)
        audioBuffer.appendForTesting(samples, source: .system, capturedAt: startedAt)
        audioBuffer.appendForTesting(samples, source: .microphone, capturedAt: startedAt)

        for _ in 0 ..< 500 where transcriber.draftURL == nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        let draftURL = try #require(transcriber.draftURL)
        #expect(transcriber.isSessionActive)
        #expect(transcriber.excerptCount >= 1)
        #expect(try String(contentsOf: draftURL, encoding: .utf8).contains("Live words"))

        let jsonURL = paths.transcripts
            .appendingPathComponent("formats", isDirectory: true)
            .appendingPathComponent("\(draftURL.deletingPathExtension().lastPathComponent).json")
        let json = try Self.readJSON(jsonURL)
        #expect(json["transcriptPhase"] as? String == TranscriptPhase.draft.rawValue)
        #expect(json["modelName"] as? String == WhisperModel.base.rawValue)

        let history = try Self.readHistory(paths.historyFile)
        let record = try #require(history.first)
        #expect(record.isDraft)
        #expect(record.originalFilename == MeetingAudioRecorder.recordingFilename(
            target: target,
            startedAt: startedAt
        ))
        #expect(record.transcriptPath == draftURL.path)

        let handoff = try #require(await transcriber.finishSession())
        #expect(!transcriber.isSessionActive)
        #expect(handoff.historyID == record.id)
        #expect(handoff.transcriptPath == draftURL)
        #expect(await engine.didUnload)

        try FileManager.default.createDirectory(
            at: paths.whisperModels.appendingPathComponent(WhisperModel.small.rawValue),
            withIntermediateDirectories: true
        )
        let recordingURL = paths.incoming.appendingPathComponent(record.originalFilename)
        try Data("captured meeting audio".utf8).write(to: recordingURL)
        let finalEngine = FinalOnlyTranscriptionEngine()
        let pipeline = TranscriptionPipeline(
            modelManager: ModelManager(paths: paths),
            paths: paths,
            modelIdleTimeout: .seconds(60),
            engine: finalEngine
        )
        pipeline.settings.enableFastDraft = true
        pipeline.settings.draftModelName = WhisperModel.base.rawValue
        pipeline.settings.modelName = WhisperModel.small.rawValue
        pipeline.settings.enableDiarization = false
        pipeline.settings.outputFormats = [.txt]

        pipeline.enqueue(recordingURL)
        for _ in 0 ..< 500 where pipeline.lastResult?.transcriptPhase != .final {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(pipeline.lastResult?.transcriptPhase == .final)
        let finalHistory = try Self.readHistory(paths.historyFile)
        let finalRecord = try #require(finalHistory.first)
        #expect(finalRecord.id == record.id)
        #expect(finalRecord.transcriptPath == record.transcriptPath)
        #expect(!finalRecord.isDraft)
        #expect(try String(contentsOf: draftURL, encoding: .utf8).contains("Accurate final words"))
        #expect(await finalEngine.loadedModels == [WhisperModel.small.rawValue])
        let preservedNote = try TranscriptNoteRepository(paths: paths).load(
            reference: noteReference
        )
        #expect(preservedNote.title == "Live architecture review")
        #expect(preservedNote.notes == "Capture the decision before the transcript is ready.")
    }

    @Test
    func resamplesAndMixesSystemAudioWithMicrophoneAudio() throws {
        let liveBuffer = LiveMeetingAudioBuffer()
        let startedAt = Date()
        liveBuffer.startSession(at: startedAt)

        let system = try Self.audioBuffer(value: 0.6)
        let microphone = try Self.audioBuffer(value: 0.2)
        liveBuffer.append(system, source: .system, capturedAt: startedAt)
        liveBuffer.append(microphone, source: .microphone, capturedAt: startedAt)

        let available = liveBuffer.availableSampleCount
        #expect(available >= 1_200)
        #expect(available <= 1_700)
        let mixed = liveBuffer.mixedSamples(from: 0, to: available)
        #expect(mixed.count == available)
        let settledSamples = mixed.dropFirst(min(300, mixed.count))
        let average = settledSamples.reduce(0, +) / Float(max(1, settledSamples.count))
        #expect(abs(average - 0.4) < 0.05)

        liveBuffer.endSession()
        #expect(liveBuffer.availableSampleCount == 0)
    }

    @Test
    func liveAutomaticLanguageWaitsForThreeIndependentChunksBeforePinning() async throws {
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
            at: paths.whisperModels.appendingPathComponent(WhisperModel.base.rawValue),
            withIntermediateDirectories: true
        )

        var settings = PipelineSettings()
        settings.draftModelName = WhisperModel.base.rawValue
        settings.language = .automatic
        let audioBuffer = LiveMeetingAudioBuffer()
        let engine = FakeLiveTranscriptionEngine(
            automaticLanguages: ["no", "sv", "sv"]
        )
        let transcriber = LiveMeetingTranscriber(
            modelManager: ModelManager(paths: paths),
            paths: paths,
            audioBuffer: audioBuffer,
            engine: engine,
            chunkDuration: 0.05,
            overlapDuration: 0,
            minimumFlushDuration: 0.01,
            pollInterval: .milliseconds(5),
            settingsProvider: { settings }
        )
        let startedAt = Date()
        transcriber.startSession(target: Self.target(), startedAt: startedAt)
        audioBuffer.appendForTesting(
            [Float](repeating: 0.25, count: 3_200),
            source: .system,
            capturedAt: startedAt
        )

        for _ in 0 ..< 500 where await engine.requestedLanguages.count < 4 {
            try await Task.sleep(for: .milliseconds(5))
        }

        let requestedLanguages = await engine.requestedLanguages
        #expect(Array(requestedLanguages.prefix(3)) == [nil, nil, nil])
        #expect(requestedLanguages.count >= 4)
        #expect(requestedLanguages[3] == "sv")
        _ = await transcriber.finishSession()
    }

    private static func target() -> MeetingCaptureTarget {
        MeetingCaptureTarget(
            software: .googleMeet,
            windowID: 42,
            processID: 7,
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            windowTitle: "abc-defg-hij - Google Meet"
        )
    }

    private static func audioBuffer(value: Float) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(
            standardFormatWithSampleRate: 48_000,
            channels: 2
        ))
        let buffer = try #require(AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: 4_800
        ))
        buffer.frameLength = 4_800
        for channel in 0 ..< Int(format.channelCount) {
            let samples = try #require(buffer.floatChannelData?[channel])
            for index in 0 ..< Int(buffer.frameLength) {
                samples[index] = value
            }
        }
        return buffer
    }

    private static func readJSON(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func readHistory(_ url: URL) throws -> [Transcript] {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([String: [Transcript]].self, from: data)["transcripts"] ?? []
    }
}

private actor FakeLiveTranscriptionEngine: LiveDraftTranscriptionEngine {
    private var loadedModel: String?
    private var transcriptionCount = 0
    private(set) var didUnload = false
    private(set) var requestedLanguages: [String?] = []
    private let automaticLanguages: [String]

    init(automaticLanguages: [String] = ["en"]) {
        self.automaticLanguages = automaticLanguages
    }

    func loadModel(
        _ modelName: String,
        computeDevice _: ComputeDevice,
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) {
        self.loadedModel = modelName
        self.didUnload = false
        onProgress?(EngineProgress(stage: .loading, percent: 10, detail: "Model ready"))
    }

    func transcribe(
        audioSamples: [Float],
        language: String?,
        onProgress _: (@Sendable (EngineProgress) -> Void)?
    ) throws -> EngineTranscriptionOutput {
        guard self.loadedModel != nil else { throw FakeLiveEngineError.modelNotLoaded }
        self.requestedLanguages.append(language)
        self.transcriptionCount += 1
        let duration = Double(audioSamples.count) / Double(LiveMeetingAudioBuffer.sampleRate)
        let automaticLanguage = self.automaticLanguages[
            min(self.transcriptionCount - 1, self.automaticLanguages.count - 1)
        ]
        return EngineTranscriptionOutput(
            result: AppTranscriptionResult(
                segments: [
                    AppTranscriptionSegment(
                        start: 0,
                        end: duration,
                        text: "Live words \(self.transcriptionCount)"
                    ),
                ],
                language: language ?? automaticLanguage,
                languageConfidence: 1,
                audioDuration: duration,
                processingTime: 0.01
            ),
            audioSamples: audioSamples,
            whisperResults: []
        )
    }

    func transcribe(
        audioURL _: URL,
        language _: String?,
        onProgress _: (@Sendable (EngineProgress) -> Void)?
    ) throws -> EngineTranscriptionOutput {
        throw FakeLiveEngineError.fileTranscriptionNotExpected
    }

    func unloadModel() {
        self.loadedModel = nil
        self.didUnload = true
    }
}

private enum FakeLiveEngineError: Error {
    case modelNotLoaded
    case fileTranscriptionNotExpected
}

private actor FinalOnlyTranscriptionEngine: NativeTranscriptionEngine {
    private(set) var loadedModels: [String] = []

    func loadModel(
        _ modelName: String,
        computeDevice _: ComputeDevice,
        onProgress _: (@Sendable (EngineProgress) -> Void)?
    ) {
        self.loadedModels.append(modelName)
    }

    func transcribe(
        audioURL _: URL,
        language _: String?,
        onProgress _: (@Sendable (EngineProgress) -> Void)?
    ) -> EngineTranscriptionOutput {
        EngineTranscriptionOutput(
            result: AppTranscriptionResult(
                segments: [
                    AppTranscriptionSegment(start: 0, end: 4, text: "Accurate final words"),
                ],
                language: "en",
                languageConfidence: 1,
                audioDuration: 4,
                processingTime: 0.01
            ),
            audioSamples: [],
            whisperResults: []
        )
    }

    func unloadModel() {}
}
