@preconcurrency import AVFoundation
import Foundation
import XCTest

@testable import WhisperBar

final class LiveMeetingCaptureIntegrationTests: XCTestCase {
    @MainActor
    func testRealModelPublishesDraftWhileSessionRemainsActive() async throws {
        guard ProcessInfo.processInfo.environment["WHISPERBAR_RUN_LIVE_DRAFT_MODEL_TESTS"] == "1" else {
            throw XCTSkip("Set WHISPERBAR_RUN_LIVE_DRAFT_MODEL_TESTS=1 to validate live Base-model transcription.")
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhisperBarLiveDraft-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let livePaths = AppPaths.live
        let paths = AppPaths(
            projectRoot: root,
            appSupport: livePaths.appSupport,
            stateDirectory: root.appendingPathComponent("State", isDirectory: true)
        )
        try paths.createRuntimeDirectories()
        let synthesizedURL = root.appendingPathComponent("live-input.aiff")
        try Self.synthesizeLiveSpeech(to: synthesizedURL)
        let audioFile = try AVAudioFile(forReading: synthesizedURL)
        let audio = try XCTUnwrap(AVAudioPCMBuffer(
            pcmFormat: audioFile.processingFormat,
            frameCapacity: AVAudioFrameCount(audioFile.length)
        ))
        try audioFile.read(into: audio)

        var settings = PipelineSettings()
        settings.draftModelName = WhisperModel.base.rawValue
        settings.computeDevice = .cpuAndGPU
        settings.language = .english
        let audioBuffer = LiveMeetingAudioBuffer()
        let transcriber = LiveMeetingTranscriber(
            modelManager: ModelManager(paths: paths),
            paths: paths,
            audioBuffer: audioBuffer,
            chunkDuration: 2,
            overlapDuration: 0.5,
            pollInterval: .milliseconds(50),
            settingsProvider: { settings }
        )
        let startedAt = Date()
        transcriber.startSession(target: Self.integrationTarget(), startedAt: startedAt)
        let noteReference = try XCTUnwrap(transcriber.noteReference)
        try TranscriptNoteRepository(paths: paths).save(
            reference: noteReference,
            title: "Live model validation",
            notes: "This note was entered before the first Base-model excerpt."
        )
        audioBuffer.append(audio, source: .system, capturedAt: startedAt)

        let deadline = Date().addingTimeInterval(180)
        while transcriber.draftURL == nil, transcriber.lastError == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }

        XCTAssertNil(transcriber.lastError)
        let draftURL = try XCTUnwrap(transcriber.draftURL)
        XCTAssertTrue(transcriber.isSessionActive)
        XCTAssertFalse(
            try String(contentsOf: draftURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        )
        let handoff = await transcriber.finishSession()
        XCTAssertNotNil(handoff)
        let note = try TranscriptNoteRepository(paths: paths).load(reference: noteReference)
        XCTAssertEqual(note.title, "Live model validation")
        XCTAssertEqual(note.notes, "This note was entered before the first Base-model excerpt.")
    }

    @MainActor
    func testCapturesDetectedMeetingAudioAndMicrophone() async throws {
        guard ProcessInfo.processInfo.environment["WHISPERBAR_RUN_MEETING_CAPTURE_TESTS"] == "1" else {
            throw XCTSkip("Set WHISPERBAR_RUN_MEETING_CAPTURE_TESTS=1 to record the currently detected meeting.")
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhisperBarLiveMeetingCapture-\(UUID().uuidString)", isDirectory: true)
        let paths = AppPaths(
            projectRoot: root,
            appSupport: root.appendingPathComponent("ApplicationSupport", isDirectory: true),
            stateDirectory: root.appendingPathComponent("State", isDirectory: true)
        )
        try paths.createRuntimeDirectories()

        let detector = MeetingDetector()
        let detectedTarget = try await detector.detectMeeting(activeTarget: nil)
        let target = try XCTUnwrap(
            detectedTarget,
            "No supported active meeting window was detected."
        )
        let recorder = MeetingAudioRecorder(paths: paths)

        try await recorder.start(target: target)
        try await Task.sleep(for: .seconds(5))
        let outputURL = try await recorder.stop()

        let asset = AVURLAsset(url: outputURL)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let duration = try await asset.load(.duration).seconds
        let size = try XCTUnwrap(
            outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
        )

        XCTAssertFalse(tracks.isEmpty)
        XCTAssertGreaterThan(duration, 3)
        XCTAssertGreaterThan(size, 1_024)
        XCTAssertEqual(
            recorder.lastCaptureSummary,
            MeetingAudioCaptureSummary(capturedSystemAudio: true, capturedMicrophone: true)
        )

        if ProcessInfo.processInfo.environment["WHISPERBAR_KEEP_LIVE_CAPTURE"] == "1" {
            print("Live meeting capture retained at \(outputURL.path)")
        } else {
            try? FileManager.default.removeItem(at: root)
        }
    }

    @MainActor
    func testCapturesAndTranscribesDetectedMeeting() async throws {
        guard ProcessInfo.processInfo.environment["WHISPERBAR_RUN_MEETING_TRANSCRIPTION_TESTS"] == "1" else {
            throw XCTSkip("Set WHISPERBAR_RUN_MEETING_TRANSCRIPTION_TESTS=1 to run the live meeting handoff.")
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhisperBarLiveMeetingPipeline-\(UUID().uuidString)", isDirectory: true)
        let livePaths = AppPaths.live
        let paths = AppPaths(
            projectRoot: root,
            appSupport: livePaths.appSupport,
            stateDirectory: root.appendingPathComponent("State", isDirectory: true)
        )
        try paths.createRuntimeDirectories()

        let modelManager = ModelManager(paths: paths)
        let pipeline = TranscriptionPipeline(modelManager: modelManager, paths: paths)
        var settings = PipelineSettings()
        settings.enableDiarization = false
        settings.outputFormats = [.txt]
        settings.computeDevice = .cpuAndGPU
        settings.modelName = ProcessInfo.processInfo.environment["WHISPERBAR_MEETING_TEST_MODEL"]
            ?? "openai_whisper-base"
        settings.language = .english
        pipeline.settings = settings

        let liveAudioBuffer = LiveMeetingAudioBuffer()
        let liveTranscriber = LiveMeetingTranscriber(
            modelManager: modelManager,
            paths: paths,
            audioBuffer: liveAudioBuffer,
            settingsProvider: { pipeline.settings }
        )
        let recorder = MeetingAudioRecorder(
            paths: paths,
            liveAudioBuffer: liveAudioBuffer,
            liveTranscriber: liveTranscriber
        )
        let coordinator = MeetingCaptureCoordinator(
            detector: MeetingDetector(),
            recorder: recorder,
            pollInterval: .milliseconds(250),
            startConfirmationCount: 2,
            endConfirmationCount: 1,
            screenCaptureAccessGranted: { true },
            requestScreenCaptureAccess: { false }
        ) { recordingURL in
            pipeline.enqueue(recordingURL)
        }

        coordinator.startMonitoring()
        try await Self.waitForRecording(coordinator, timeout: 10)
        try await Self.waitForLiveDraft(liveTranscriber, timeout: 90)
        XCTAssertTrue(coordinator.isRecording)
        XCTAssertTrue(liveTranscriber.isSessionActive)
        XCTAssertNotNil(liveTranscriber.draftURL)
        await coordinator.stopRecording()

        if case let .error(message) = coordinator.state {
            XCTFail("Meeting capture failed: \(message)")
            return
        }

        try await Self.waitForPipeline(pipeline, timeout: 300)

        XCTAssertEqual(
            recorder.lastCaptureSummary,
            MeetingAudioCaptureSummary(capturedSystemAudio: true, capturedMicrophone: true)
        )
        XCTAssertNotNil(pipeline.lastResult)
        XCTAssertNil(pipeline.error)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: paths.archive.path)
                .filter { $0.hasSuffix(".m4a") }
                .count,
            1
        )
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: paths.transcripts.path)
                .filter { $0.hasSuffix(".txt") }
                .count,
            1
        )

        await coordinator.stopMonitoring(deliverRecording: false)
        pipeline.cancelAll()
        await pipeline.releaseModelsAfterCurrentJobStops()

        if ProcessInfo.processInfo.environment["WHISPERBAR_KEEP_LIVE_CAPTURE"] == "1" {
            print("Live meeting pipeline artifacts retained at \(root.path)")
        } else {
            try? FileManager.default.removeItem(at: root)
        }
    }

    @MainActor
    private static func waitForRecording(
        _ coordinator: MeetingCaptureCoordinator,
        timeout: TimeInterval
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !coordinator.isRecording {
            if case let .error(message) = coordinator.state {
                throw LiveMeetingIntegrationError.captureFailed(message)
            }
            guard Date() < deadline else {
                throw LiveMeetingIntegrationError.captureTimedOut
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @MainActor
    private static func waitForPipeline(
        _ pipeline: TranscriptionPipeline,
        timeout: TimeInterval
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while pipeline.isProcessing || pipeline.queueCount > 0 || pipeline.lastResult == nil {
            if let error = pipeline.error {
                throw LiveMeetingIntegrationError.pipelineFailed(error)
            }
            guard Date() < deadline else {
                throw LiveMeetingIntegrationError.pipelineTimedOut
            }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    @MainActor
    private static func waitForLiveDraft(
        _ transcriber: LiveMeetingTranscriber,
        timeout: TimeInterval
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while transcriber.draftURL == nil {
            if let error = transcriber.lastError {
                throw LiveMeetingIntegrationError.pipelineFailed(error)
            }
            guard Date() < deadline else {
                throw LiveMeetingIntegrationError.liveDraftTimedOut
            }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    private static func synthesizeLiveSpeech(to destination: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = [
            "-v", "Samantha",
            "-r", "155",
            "-o", destination.path,
            "This sentence is being transcribed while the meeting is still happening. The live transcript should already be readable before anyone ends the call.",
        ]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw LiveMeetingIntegrationError.synthesisFailed
        }
    }

    private static func integrationTarget() -> MeetingCaptureTarget {
        MeetingCaptureTarget(
            software: .googleMeet,
            windowID: 42,
            processID: 7,
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            windowTitle: "Live transcription integration test - Google Meet"
        )
    }
}

private enum LiveMeetingIntegrationError: LocalizedError {
    case captureFailed(String)
    case captureTimedOut
    case liveDraftTimedOut
    case pipelineFailed(String)
    case pipelineTimedOut
    case synthesisFailed

    var errorDescription: String? {
        switch self {
        case let .captureFailed(message):
            "Automatic meeting capture failed: \(message)"
        case .captureTimedOut:
            "Automatic meeting capture did not start within ten seconds."
        case .liveDraftTimedOut:
            "No live draft was published while the meeting was still recording."
        case let .pipelineFailed(message):
            "Native meeting transcription failed: \(message)"
        case .pipelineTimedOut:
            "Native meeting transcription did not finish within five minutes."
        case .synthesisFailed:
            "Speech synthesis failed."
        }
    }
}
