import Foundation
import Testing

@testable import WhisperBar

@Suite(.serialized)
@MainActor
struct TranscriptReprocessingTests {
    @Test
    func interruptedQueueRestoresSettingsAndKeepsCancellationsUntilRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(projectRoot: root, appSupport: root.appendingPathComponent("support"),
                             stateDirectory: root.appendingPathComponent("state"))
        try paths.createRuntimeDirectories()
        try FileManager.default.createDirectory(at: paths.whisperModels.appendingPathComponent(WhisperModel.small.rawValue),
                                                withIntermediateDirectories: true)
        var settings = PipelineSettings()
        settings.modelName = WhisperModel.small.rawValue
        settings.enableDiarization = false
        settings.enableFastDraft = false
        settings.language = .swedish
        let audio = paths.incoming.appendingPathComponent("interrupted.m4a")
        try Data("audio".utf8).write(to: audio)
        var job = ProcessingJob(sourceURL: audio, settings: settings, historyID: "stable")
        job.state = .running
        job.attempts = 1
        let journal = ProcessingJournal(paths: paths)
        try journal.save([job])
        let restored = try #require(journal.restore().first)
        #expect(restored.state == .waiting && restored.settings.language == .swedish)
        let initial = TranscriptionPipeline(modelManager: ModelManager(paths: paths), paths: paths,
                                            engine: ReprocessingTranscriptionEngine())
        initial.suspendQueue()
        initial.enqueue(audio)
        initial.cancel(job.id)
        #expect(try journal.restore().first?.state == .cancelled)
        let engine = ReprocessingTranscriptionEngine()
        let pipeline = TranscriptionPipeline(modelManager: ModelManager(paths: paths), paths: paths, engine: engine)
        pipeline.resumeQueue()
        pipeline.enqueue(audio)
        #expect(pipeline.jobs.count == 1 && pipeline.queueCount == 0)
        pipeline.retry(job.id)
        try await Self.waitUntilReprocessingFinishes(pipeline)
        #expect(await engine.lastRequest?.language == "sv")
        let finished = try #require(journal.restore().first)
        #expect(finished.state == .completed && finished.attempts == 2 && finished.historyID == "stable")
        #expect(finished.baseName == "interrupted")
    }

    @Test
    func recoveryQuarantinesReplacementsAndRejectsOutOfTreePaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(projectRoot: root, appSupport: root.appendingPathComponent("support"),
                             stateDirectory: root.appendingPathComponent("state"))
        try paths.createRuntimeDirectories()
        let journal = ProcessingJournal(paths: paths)
        let source = paths.incoming.appendingPathComponent("old.wav")
        try Data("old".utf8).write(to: source)
        let job = ProcessingJob(sourceURL: source, settings: .init())
        try journal.save([job])
        try Data("changed".utf8).write(to: source)
        #expect(try journal.restore().first?.state == .failed)
        try journal.save([ProcessingJob(sourceURL: root.appendingPathComponent("other.wav"), settings: .init())])
        #expect(throws: CocoaError.self) { try journal.restore() }
        try journal.save([job, job])
        #expect(throws: CocoaError.self) { try journal.restore() }
    }

    @Test
    func captureWithoutLiveDraftRetainsReportAndDiscardsOnlyAfterSuccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(projectRoot: root, appSupport: root.appendingPathComponent("support"),
                             stateDirectory: root.appendingPathComponent("state"))
        try paths.createRuntimeDirectories()
        try FileManager.default.createDirectory(at: paths.whisperModels.appendingPathComponent(WhisperModel.small.rawValue),
                                                withIntermediateDirectories: true)
        let repo = TranscriptNoteRepository(paths: paths)
        let ref = TranscriptNoteReference(documentID: "capture", baseName: "call", originalFilename: "call.m4a", paths: paths)
        var report = CaptureReport(retention: .transcript)
        report.bookmarks = [2.4]
        try repo.update(ref) { $0.captureReport = report }
        let audio = paths.incoming.appendingPathComponent(ref.originalFilename)
        let mix = root.appendingPathComponent("mix")
        try Data("test".utf8).write(to: mix)
        try CaptureLink(reference: ref).publish(mix: mix, destination: audio)
        #expect(FileManager.default.fileExists(atPath: audio.path))
        let model = Personalization(paths: paths)
        model.add(.init(heard: "svensk", replacement: "korrigerad"))
        let pipeline = TranscriptionPipeline(modelManager: ModelManager(paths: paths), paths: paths,
                                             engine: ReprocessingTranscriptionEngine())
        pipeline.settings.modelName = WhisperModel.small.rawValue
        pipeline.settings.enableDiarization = false
        pipeline.settings.enableFastDraft = false
        pipeline.settings.language = .english
        pipeline.enqueue(audio)
        try await Self.waitUntilReprocessingFinishes(pipeline)
        let note = try repo.load(reference: ref)
        #expect(note.discardedOriginal == true && note.captureReport == report)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
        #expect(!FileManager.default.fileExists(atPath: audio.appendingPathExtension("capture").path))
        #expect(try String(contentsOf: ref.textURL, encoding: .utf8).contains("Ny korrigerad text"))
        #expect(TranscriptHistoryIndex.transcript(matchingBaseName: ref.baseName, paths: paths)?.id == "capture")
    }

    @Test
    func queuedLocalDiaryKeepsPresetAcrossCollisionsAndReprocessing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(projectRoot: root, appSupport: root.appendingPathComponent("support"),
                             stateDirectory: root.appendingPathComponent("state"))
        try paths.createRuntimeDirectories()
        try FileManager.default.createDirectory(at: paths.whisperModels.appendingPathComponent(WhisperModel.small.rawValue),
                                                withIntermediateDirectories: true)
        var preset = RecordingPreset.diary
        preset.language = .swedish
        let audio = paths.incoming.appendingPathComponent("LocalOnly-Diary-2.m4a")
        let mix = root.appendingPathComponent("mix.m4a")
        try Data("new".utf8).write(to: mix)
        try Data("existing".utf8).write(to: paths.archive.appendingPathComponent(audio.lastPathComponent))
        let intake = RecordingIntake(preset: preset, baseName: "LocalOnly-Diary", documentID: "stable-id")
        try intake.publish(mix: mix, to: audio, paths: paths)
        let engine = ReprocessingTranscriptionEngine()
        let pipeline = TranscriptionPipeline(modelManager: ModelManager(paths: paths), paths: paths, engine: engine)
        pipeline.settings.modelName = WhisperModel.small.rawValue
        pipeline.settings.enableDiarization = false
        pipeline.settings.enableFastDraft = false
        pipeline.settings.enableAutomaticRecordingClassification = true
        pipeline.settings.language = .english
        pipeline.onNewRecordingFinalized = { _, _ in Issue.record("Private capture reached Luna") }
        pipeline.onFinalTranscript = { _ in Issue.record("Private capture reached automatic notes") }
        pipeline.enqueue(audio)
        try await Self.waitUntilReprocessingFinishes(pipeline)
        #expect(await engine.lastRequest?.language == "sv")
        #expect(!FileManager.default.fileExists(atPath: RecordingIntake.marker(for: audio).path))
        let item = try #require(TranscriptHistoryIndex.transcript(matchingBaseName: intake.baseName, paths: paths))
        #expect(item.id == intake.documentID)
        let detail = TranscriptDetailStore(transcript: item, paths: paths)
        #expect(detail.localOnly && !detail.canGenerateMeetingNotes)
        #expect(detail.audioURL?.lastPathComponent == "LocalOnly-Diary-2-2.m4a")
        try pipeline.reprocess(item, model: .small, language: .english)
        try await Self.waitUntilReprocessingFinishes(pipeline)
        #expect(await engine.lastRequest?.language == "en")
        #expect(try TranscriptNoteRepository(paths: paths).load(reference: detail.reference).localOnly)
    }

    @Test
    func reprocessesInPlaceWithOverridesAndPreservesNotesAndRecording() async throws {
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
                WhisperModel.small.rawValue,
                isDirectory: true
            ),
            withIntermediateDirectories: true
        )

        let recordingURL = paths.archive.appendingPathComponent("Weekly sync.m4a")
        try Data("archived audio".utf8).write(to: recordingURL)
        let transcriptURL = paths.transcripts.appendingPathComponent("Weekly sync.txt")
        try "Old transcript".write(to: transcriptURL, atomically: true, encoding: .utf8)
        let transcript = Transcript(
            id: "meeting-42",
            originalFilename: recordingURL.lastPathComponent,
            transcriptPath: transcriptURL.path,
            completedAt: "2026-07-27T10:00:00Z",
            durationSeconds: 60,
            language: "en",
            speakerCount: 0,
            success: true,
            error: nil,
            modelName: WhisperModel.base.rawValue
        )
        try JSONEncoder().encode(["transcripts": [transcript]])
            .write(to: paths.historyFile, options: .atomic)

        let noteRepository = TranscriptNoteRepository(paths: paths)
        let noteReference = TranscriptNoteReference(
            documentID: transcript.id,
            baseName: "Weekly sync",
            originalFilename: transcript.originalFilename,
            paths: paths
        )
        try noteRepository.save(
            reference: noteReference,
            title: "Customer follow-up",
            notes: "Keep this decision."
        )

        let engine = ReprocessingTranscriptionEngine()
        let pipeline = TranscriptionPipeline(
            modelManager: ModelManager(paths: paths),
            paths: paths,
            modelIdleTimeout: .seconds(60),
            engine: engine
        )
        pipeline.settings.enableDiarization = false
        pipeline.settings.enableFastDraft = true
        pipeline.settings.modelName = WhisperModel.base.rawValue
        pipeline.settings.language = .automatic
        pipeline.settings.outputFormats = [.txt, .json]

        try pipeline.reprocess(
            transcript,
            model: .small,
            language: .swedish
        )
        try await Self.waitUntilReprocessingFinishes(pipeline)

        let request = await engine.lastRequest
        #expect(request?.model == WhisperModel.small.rawValue)
        #expect(request?.language == TranscriptionLanguage.swedish.rawValue)
        #expect(pipeline.settings.modelName == WhisperModel.base.rawValue)
        #expect(pipeline.settings.language == .automatic)

        let historyData = try Data(contentsOf: paths.historyFile)
        let history = try JSONDecoder().decode(
            [String: [Transcript]].self,
            from: historyData
        )
        let updated = try #require(history["transcripts"]?.first)
        #expect(history["transcripts"]?.count == 1)
        #expect(updated.id == transcript.id)
        #expect(updated.originalFilename == transcript.originalFilename)
        #expect(updated.transcriptPath == transcript.transcriptPath)
        #expect(updated.modelName == WhisperModel.small.rawValue)
        #expect(updated.language == TranscriptionLanguage.swedish.rawValue)
        #expect(try String(contentsOf: transcriptURL, encoding: .utf8).contains("Ny svensk text"))

        #expect(FileManager.default.fileExists(atPath: recordingURL.path))
        let archivedRecordings = try FileManager.default.contentsOfDirectory(
            at: paths.archive,
            includingPropertiesForKeys: nil
        )
        #expect(archivedRecordings.map(\.lastPathComponent) == [recordingURL.lastPathComponent])

        let note = try noteRepository.load(reference: noteReference)
        #expect(note.title == "Customer follow-up")
        #expect(note.notes == "Keep this decision.")
    }

    @Test
    func reportsWhenArchivedRecordingIsUnavailable() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = AppPaths(
            projectRoot: root,
            appSupport: root.appendingPathComponent("support", isDirectory: true),
            stateDirectory: root.appendingPathComponent("state", isDirectory: true)
        )
        try paths.createRuntimeDirectories()
        let transcript = Transcript(
            id: "missing-source",
            originalFilename: "Unavailable meeting.m4a",
            transcriptPath: paths.transcripts.appendingPathComponent("Unavailable meeting.txt").path,
            completedAt: "2026-07-27T10:00:00Z",
            durationSeconds: 60,
            language: "en",
            speakerCount: 0,
            success: true,
            error: nil
        )
        let pipeline = TranscriptionPipeline(
            modelManager: ModelManager(paths: paths),
            paths: paths,
            engine: ReprocessingTranscriptionEngine()
        )

        do {
            try pipeline.reprocess(
                transcript,
                model: .small,
                language: .swedish
            )
            Issue.record("Expected reprocessing to require the archived recording")
        } catch {
            #expect(error.localizedDescription.contains("could not be found"))
        }
    }

    private static func waitUntilReprocessingFinishes(
        _ pipeline: TranscriptionPipeline
    ) async throws {
        for _ in 0 ..< 500 {
            if pipeline.queueCount == 0,
               !pipeline.isProcessing,
               pipeline.currentFile == nil,
               pipeline.lastResult?.modelName == WhisperModel.small.rawValue
            {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for reprocessing to finish")
    }
}

private actor ReprocessingTranscriptionEngine: NativeTranscriptionEngine {
    struct Request: Sendable {
        let model: String
        let language: String?
    }

    private var loadedModel: String?
    private(set) var lastRequest: Request?

    func loadModel(
        _ modelName: String,
        computeDevice _: ComputeDevice,
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) {
        self.loadedModel = modelName
        onProgress?(EngineProgress(stage: .loading, percent: 20, detail: "Ready"))
    }

    func transcribe(
        audioURL _: URL,
        language: String?,
        onProgress: (@Sendable (EngineProgress) -> Void)?
    ) throws -> EngineTranscriptionOutput {
        guard let loadedModel else {
            throw ReprocessingTestError.modelNotLoaded
        }
        self.lastRequest = Request(model: loadedModel, language: language)
        onProgress?(EngineProgress(stage: .transcribing, percent: 90, detail: "Transcribing"))
        return EngineTranscriptionOutput(
            result: AppTranscriptionResult(
                segments: [
                    AppTranscriptionSegment(
                        start: 0,
                        end: 3,
                        text: "Ny svensk text"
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
        self.loadedModel = nil
    }
}

private enum ReprocessingTestError: Error {
    case modelNotLoaded
}
