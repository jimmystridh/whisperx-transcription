import Foundation
import XCTest

@testable import WhisperBar

final class NativeLanguageIntegrationTests: XCTestCase {
    @MainActor
    func testKBWhisperSmallTranscribesSwedish() async throws {
        guard ProcessInfo.processInfo.environment[
            "WHISPERBAR_RUN_KB_WHISPER_INTEGRATION"
        ] == "1" else {
            throw XCTSkip(
                "Set WHISPERBAR_RUN_KB_WHISPER_INTEGRATION=1 to validate KB-Whisper Small."
            )
        }

        let runDirectory = Self.makeRunDirectory()
        defer { try? FileManager.default.removeItem(at: runDirectory) }
        try FileManager.default.createDirectory(
            at: runDirectory,
            withIntermediateDirectories: true
        )
        let fixture = SpeechFixture(
            name: "kb-whisper-swedish",
            voice: "Alva",
            expectedLanguage: "sv",
            expectedText: "Hej, det här är ett svenskt transkriberingstest för KB Whisper."
        )
        let audioURL = runDirectory.appendingPathComponent("\(fixture.name).m4a")
        try Self.synthesize(fixture, to: audioURL)

        let modelManager = ModelManager(paths: .live)
        try await modelManager.downloadModel(WhisperModel.kbSmall.rawValue)
        XCTAssertNotNil(modelManager.modelPath(for: WhisperModel.kbSmall.rawValue))

        let engine = WhisperKitEngine(modelManager: modelManager)
        try await engine.loadModel(
            WhisperModel.kbSmall.rawValue,
            computeDevice: .automatic,
            onProgress: nil
        )
        let output = try await engine.transcribe(
            audioURL: audioURL,
            language: TranscriptionLanguage.swedish.rawValue,
            onProgress: nil
        )
        await engine.unloadModel()

        let recognizedText = output.result.segments.map(\.text).joined(separator: " ")
        let wordErrorRate = Self.wordErrorRate(
            expected: fixture.expectedText,
            actual: recognizedText
        )
        print("KB_WHISPER_TRANSCRIPT=\(recognizedText)")
        print("KB_WHISPER_WER=\(String(format: "%.3f", wordErrorRate))")
        XCTAssertEqual(output.result.language, TranscriptionLanguage.swedish.rawValue)
        XCTAssertFalse(recognizedText.isEmpty)
        XCTAssertLessThanOrEqual(
            wordErrorRate,
            0.2,
            "KB-Whisper exceeded the accepted 20% word error rate: \(recognizedText)"
        )
    }

    @MainActor
    func testRepresentativeRecordingLanguage() async throws {
        guard let audioPath = ProcessInfo.processInfo.environment[
            "WHISPERBAR_LANGUAGE_REGRESSION_AUDIO"
        ] else {
            throw XCTSkip(
                "Set WHISPERBAR_LANGUAGE_REGRESSION_AUDIO to validate a representative recording."
            )
        }

        let audioURL = URL(fileURLWithPath: audioPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))
        let engine = WhisperKitEngine(modelManager: ModelManager(paths: .live))
        try await engine.loadModel(
            ProcessInfo.processInfo.environment["WHISPERBAR_LANGUAGE_REGRESSION_MODEL"]
                ?? WhisperModel.largeV3Turbo.rawValue,
            computeDevice: .automatic,
            onProgress: nil
        )

        let decision = try await engine.detectLanguage(audioURL: audioURL)
        for (index, observation) in decision.observations.enumerated() {
            print(
                "LANGUAGE_SAMPLE_\(index + 1)=\(observation.language) "
                    + "confidence=\(String(format: "%.3f", observation.confidence)) "
                    + "sv=\(String(format: "%.3f", observation.probabilities["sv"] ?? 0)) "
                    + "no=\(String(format: "%.3f", observation.probabilities["no"] ?? 0)) "
                    + "en=\(String(format: "%.3f", observation.probabilities["en"] ?? 0))"
            )
        }
        print(
            "LANGUAGE_DECISION=\(decision.language) "
                + "confidence=\(String(format: "%.3f", decision.confidence)) "
                + "votes=\(decision.winningVotes)/\(decision.sampleCount)"
        )

        XCTAssertEqual(
            decision.language,
            ProcessInfo.processInfo.environment["WHISPERBAR_EXPECTED_LANGUAGE"] ?? "sv"
        )
        await engine.unloadModel()
    }

    @MainActor
    func testEnglishAndSwedishEndToEnd() async throws {
        guard ProcessInfo.processInfo.environment["WHISPERBAR_RUN_INTEGRATION_TESTS"] == "1" else {
            throw XCTSkip("Set WHISPERBAR_RUN_INTEGRATION_TESTS=1 to run model-backed language validation.")
        }

        let runDirectory = Self.makeRunDirectory()
        let livePaths = AppPaths.live
        let paths = AppPaths(
            projectRoot: runDirectory,
            appSupport: livePaths.appSupport,
            stateDirectory: runDirectory.appendingPathComponent("state", isDirectory: true)
        )
        try paths.createRuntimeDirectories()

        let modelManager = ModelManager(paths: paths)
        let pipeline = TranscriptionPipeline(modelManager: modelManager, paths: paths)
        var settings = PipelineSettings()
        settings.modelName = ProcessInfo.processInfo.environment["WHISPERBAR_VALIDATION_MODEL"]
            ?? WhisperModel.largeV3Turbo.rawValue
        settings.language = .automatic
        settings.enableDiarization = true
        settings.numberOfSpeakers = 1
        settings.outputFormats = Set(OutputFormat.allCases)
        pipeline.settings = settings

        var watcher: NativeFileWatcher!
        watcher = NativeFileWatcher(
            directory: paths.incoming,
            debounceInterval: 0.1,
            stableInterval: 0.5
        ) { url in
            pipeline.enqueue(url)
        }
        pipeline.onFileFinished = { url, success in
            if success {
                watcher.markAsProcessed(url)
            } else {
                watcher.markAsFailed(url)
            }
        }
        try watcher.startWatching()
        XCTAssertTrue(watcher.isWatching)

        let fixtures = [
            SpeechFixture(
                name: "english-validation",
                voice: "Samantha",
                expectedLanguage: "en",
                expectedText: "Hello, this is an automated transcription test. The quick brown fox jumps over the lazy dog. Today is Thursday, and we are validating accurate English speech recognition on this Macintosh computer. Please record every sentence clearly."
            ),
            SpeechFixture(
                name: "swedish-validation",
                voice: "Alva",
                expectedLanguage: "sv",
                expectedText: "Hej, det här är ett automatiskt transkriberingstest. En snabb brun räv hoppar över den lata hunden. I dag är det torsdag och vi kontrollerar att svensk taligenkänning fungerar korrekt på den här datorn. Varje mening ska skrivas tydligt."
            ),
        ]

        print("VALIDATION_ARTIFACTS=\(runDirectory.path)")
        for fixture in fixtures {
            let sourceURL = paths.incoming.appendingPathComponent("\(fixture.name).m4a")
            try Self.synthesize(fixture, to: sourceURL)

            try await Self.waitForCompletion(of: sourceURL, pipeline: pipeline)

            guard let result = pipeline.lastResult else {
                XCTFail("No result was produced for \(fixture.name).")
                continue
            }

            let transcriptURL = paths.transcripts.appendingPathComponent("\(fixture.name).txt")
            let transcript = try String(contentsOf: transcriptURL, encoding: .utf8)
            let recognizedText = result.segments.map(\.text).joined(separator: " ")
            let wordErrorRate = Self.wordErrorRate(
                expected: fixture.expectedText,
                actual: recognizedText
            )

            print("VALIDATION_LANGUAGE=\(fixture.expectedLanguage)")
            print("VALIDATION_DETECTED_LANGUAGE=\(result.language)")
            print("VALIDATION_WER=\(String(format: "%.3f", wordErrorRate))")
            print("VALIDATION_TRANSCRIPT=\(transcript.replacingOccurrences(of: "\n", with: " "))")

            XCTAssertEqual(result.language, fixture.expectedLanguage)
            XCTAssertGreaterThanOrEqual(result.languageConfidence, 0.9)
            XCTAssertLessThanOrEqual(
                wordErrorRate,
                0.1,
                "\(fixture.name) exceeded the accepted 10% word error rate: \(recognizedText)"
            )
            XCTAssertEqual(Set(result.segments.compactMap(\.speaker)), ["SPEAKER_00"])
            XCTAssertTrue(result.segments.allSatisfy { $0.start < $0.end && !$0.words.isEmpty })
            XCTAssertNil(pipeline.warning, "Diarization warning: \(pipeline.warning ?? "")")
            XCTAssertFalse(FileManager.default.fileExists(atPath: sourceURL.path))
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: paths.archive.appendingPathComponent(sourceURL.lastPathComponent).path
            ))

            for format in OutputFormat.allCases {
                let directory = format == .txt
                    ? paths.transcripts
                    : paths.transcripts.appendingPathComponent("formats", isDirectory: true)
                XCTAssertTrue(FileManager.default.fileExists(
                    atPath: directory.appendingPathComponent("\(fixture.name).\(format.fileExtension)").path
                ))
            }
        }

        let historyData = try Data(contentsOf: paths.historyFile)
        let history = try JSONDecoder().decode([String: [Transcript]].self, from: historyData)
        XCTAssertEqual(history["transcripts"]?.filter(\.success).count, fixtures.count)

        watcher.stopWatching()
        pipeline.cancelAll()
        await pipeline.releaseModelsAfterCurrentJobStops()
    }

    private struct SpeechFixture {
        let name: String
        let voice: String
        let expectedLanguage: String
        let expectedText: String
    }

    private enum IntegrationError: LocalizedError {
        case synthesisFailed(String)
        case pipelineFailed(String)
        case timeout(String)

        var errorDescription: String? {
            switch self {
            case let .synthesisFailed(detail): detail
            case let .pipelineFailed(detail): detail
            case let .timeout(detail): detail
            }
        }
    }

    private static func makeRunDirectory() -> URL {
        let base = ProcessInfo.processInfo.environment["WHISPERBAR_VALIDATION_ROOT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("run-\(UUID().uuidString)", isDirectory: true)
    }

    private static func synthesize(_ fixture: SpeechFixture, to destination: URL) throws {
        let process = Process()
        let standardError = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = [
            "-v", fixture.voice,
            "-r", "165",
            "-o", destination.path,
            fixture.expectedText,
        ]
        process.standardError = standardError
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let data = standardError.fileHandleForReading.readDataToEndOfFile()
            throw IntegrationError.synthesisFailed(
                String(data: data, encoding: .utf8) ?? "say exited with \(process.terminationStatus)"
            )
        }
    }

    @MainActor
    private static func waitForCompletion(
        of sourceURL: URL,
        pipeline: TranscriptionPipeline,
        timeout: Duration = .seconds(900)
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var started = false

        while clock.now < deadline {
            if pipeline.currentFile?.standardizedFileURL == sourceURL.standardizedFileURL {
                started = true
            }
            if started, pipeline.currentFile == nil, !pipeline.isProcessing {
                if let error = pipeline.error {
                    throw IntegrationError.pipelineFailed(error)
                }
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }

        throw IntegrationError.timeout("Timed out processing \(sourceURL.lastPathComponent).")
    }

    private static func wordErrorRate(expected: String, actual: String) -> Double {
        let expectedWords = self.normalizedWords(expected)
        let actualWords = self.normalizedWords(actual)
        guard !expectedWords.isEmpty else { return actualWords.isEmpty ? 0 : 1 }

        var previous = Array(0 ... actualWords.count)
        for (expectedIndex, expectedWord) in expectedWords.enumerated() {
            var current = [expectedIndex + 1]
            for (actualIndex, actualWord) in actualWords.enumerated() {
                let substitution = previous[actualIndex] + (expectedWord == actualWord ? 0 : 1)
                let deletion = previous[actualIndex + 1] + 1
                let insertion = current[actualIndex] + 1
                current.append(min(substitution, deletion, insertion))
            }
            previous = current
        }

        return Double(previous[actualWords.count]) / Double(expectedWords.count)
    }

    private static func normalizedWords(_ text: String) -> [String] {
        let normalizedScalars = text.lowercased().unicodeScalars.map { scalar in
            CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : " "
        }
        return normalizedScalars
            .joined()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }
}
