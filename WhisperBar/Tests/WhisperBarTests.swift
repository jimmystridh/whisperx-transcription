import Foundation
import Testing

@testable import WhisperBar

@Suite
struct ModelTests {
    @MainActor
    @Test
    func modelReleaseSchedulerReleasesAfterIdleDelay() async throws {
        var releaseCount = 0
        let scheduler = ModelReleaseScheduler(delay: .milliseconds(10)) {
            releaseCount += 1
        }

        scheduler.schedule()
        for _ in 0 ..< 100 where releaseCount == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(releaseCount == 1)
    }

    @MainActor
    @Test
    func modelReleaseSchedulerCancelsReleaseWhenWorkResumes() async throws {
        var releaseCount = 0
        let scheduler = ModelReleaseScheduler(delay: .milliseconds(20)) {
            releaseCount += 1
        }

        scheduler.schedule()
        scheduler.cancel()
        try await Task.sleep(for: .milliseconds(50))

        #expect(releaseCount == 0)
    }

    @Test
    func transcriptDisplayName() {
        let transcript = Transcript(
            id: "abc123",
            originalFilename: "meeting-2024-01-15.m4a",
            transcriptPath: "/path/to/transcripts/meeting-2024-01-15.txt",
            completedAt: "2024-01-15T10:30:00Z",
            durationSeconds: 3600,
            language: "sv",
            speakerCount: 3,
            success: true,
            error: nil)

        #expect(transcript.displayName == "meeting-2024-01-15")
    }

    @Test
    func transcriptFormattedDuration() {
        let transcript = Transcript(
            id: "abc123",
            originalFilename: "test.m4a",
            transcriptPath: "/path/to/test.txt",
            completedAt: "2024-01-15T10:30:00Z",
            durationSeconds: 125,
            language: "en",
            speakerCount: 1,
            success: true,
            error: nil)

        #expect(transcript.formattedDuration == "2m 5s")
    }

    @Test
    func transcriptLanguageFlag() {
        let swedish = Transcript(
            id: "1",
            originalFilename: "a.m4a",
            transcriptPath: "/a.txt",
            completedAt: "2024-01-15T10:30:00Z",
            durationSeconds: 60,
            language: "sv",
            speakerCount: 1,
            success: true,
            error: nil)

        let english = Transcript(
            id: "2",
            originalFilename: "b.m4a",
            transcriptPath: "/b.txt",
            completedAt: "2024-01-15T10:30:00Z",
            durationSeconds: 60,
            language: "en",
            speakerCount: 1,
            success: true,
            error: nil)

        #expect(swedish.languageFlag == "🇸🇪")
        #expect(english.languageFlag == "🇺🇸")
    }

    @Test
    func pipelineSettingsRoundTrip() throws {
        var settings = PipelineSettings()
        settings.language = .swedish
        settings.numberOfSpeakers = 3
        settings.outputFormats = [.txt, .srt, .json]
        settings.enableFastDraft = true
        settings.enableAutomaticMeetingNotes = false
        settings.draftModelName = WhisperModel.base.rawValue

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(PipelineSettings.self, from: encoded)

        #expect(decoded.language == .swedish)
        #expect(decoded.numberOfSpeakers == 3)
        #expect(decoded.outputFormats == [.txt, .srt, .json])
        #expect(decoded.enableFastDraft)
        #expect(!decoded.enableAutomaticMeetingNotes)
        #expect(decoded.draftModelName == WhisperModel.base.rawValue)
        #expect(decoded.automaticModelSelection)
        #expect(PipelineSettings().outputFormats == Set(OutputFormat.allCases))
        #expect(PipelineSettings().enableFastDraft)
        #expect(PipelineSettings().enableAutomaticMeetingNotes)
        #expect(PipelineSettings().automaticModelSelection)
    }

    @Test
    func legacyPipelineSettingsEnableFastDraftByDefault() throws {
        let legacyData = Data(
            """
            {
              "enableDiarization": true,
              "outputFormats": ["txt", "json"],
              "computeDevice": "auto",
              "modelName": "openai_whisper-large-v3-v20240930_turbo_632MB",
              "language": "automatic"
            }
            """.utf8
        )

        let settings = try JSONDecoder().decode(PipelineSettings.self, from: legacyData)

        #expect(settings.enableFastDraft)
        #expect(settings.enableAutomaticMeetingNotes)
        #expect(settings.draftModelName == WhisperModel.base.rawValue)
        #expect(settings.automaticModelSelection)
    }

    @Test
    func selectingAnExplicitFinalModelDisablesAutomaticSelection() {
        var settings = PipelineSettings()

        settings.modelName = WhisperModel.medium.rawValue

        #expect(!settings.automaticModelSelection)
        #expect(settings.modelName == WhisperModel.medium.rawValue)
    }

    @Test
    func automaticModelSelectionUsesKBWhisperOnlyForSwedish() {
        #expect(
            TranscriptionModelSelection.finalModelName(
                configuredModelName: WhisperModel.largeV3Turbo.rawValue,
                usesAutomaticSelection: true,
                languageCode: "sv"
            ) == WhisperModel.kbSmall.rawValue
        )
        #expect(
            TranscriptionModelSelection.finalModelName(
                configuredModelName: WhisperModel.largeV3Turbo.rawValue,
                usesAutomaticSelection: true,
                languageCode: "sv-SE"
            ) == WhisperModel.kbSmall.rawValue
        )
        #expect(
            TranscriptionModelSelection.finalModelName(
                configuredModelName: WhisperModel.largeV3Turbo.rawValue,
                usesAutomaticSelection: true,
                languageCode: "en"
            ) == WhisperModel.largeV3Turbo.rawValue
        )
        #expect(
            TranscriptionModelSelection.finalModelName(
                configuredModelName: WhisperModel.largeV3Turbo.rawValue,
                usesAutomaticSelection: false,
                languageCode: "sv"
            ) == WhisperModel.largeV3Turbo.rawValue
        )
    }

    @MainActor
    @Test
    func modelManagerFindsKBWhisperInItsCustomRepositoryCache() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(
            projectRoot: root,
            appSupport: root.appendingPathComponent("support", isDirectory: true),
            stateDirectory: root.appendingPathComponent("state", isDirectory: true)
        )
        let expectedPath = paths.whisperModels
            .appendingPathComponent("models/mickekringai/kb-whisper-coreml/small")
        try FileManager.default.createDirectory(
            at: expectedPath,
            withIntermediateDirectories: true
        )

        let manager = ModelManager(paths: paths)

        #expect(manager.modelPath(for: WhisperModel.kbSmall.rawValue) == expectedPath.path)
        #expect(manager.downloadedModels.contains(WhisperModel.kbSmall.rawValue))
    }

    @Test
    func outputFormatterWritesPythonCompatibleFormatsWithoutOverwriting() throws {
        let outputDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: outputDirectory) }

        let result = AppTranscriptionResult(
            segments: [
                AppTranscriptionSegment(
                    start: 1.25,
                    end: 3.5,
                    text: "Hello world",
                    words: [
                        AppWordTiming(
                            word: " Hello",
                            start: 1.25,
                            end: 2,
                            speaker: "SPEAKER_00"
                        ),
                    ],
                    speaker: "SPEAKER_00"
                ),
            ],
            language: "en",
            languageConfidence: 0.95,
            audioDuration: 3.5,
            processingTime: 1.2
        )
        let formatter = OutputFormatter()
        let files = try formatter.saveAll(
            result: result,
            baseName: "meeting",
            outputDirectory: outputDirectory,
            formats: Set(OutputFormat.allCases)
        )

        #expect(Set(files.map(\.pathExtension)) == Set(OutputFormat.allCases.map(\.rawValue)))
        #expect(try String(contentsOf: outputDirectory.appendingPathComponent("meeting.txt")) == "[SPEAKER_00] Hello world\n")
        #expect(
            try String(contentsOf: outputDirectory.appendingPathComponent("formats/meeting.srt"))
                .contains("00:00:01,250 --> 00:00:03,500")
        )

        let jsonData = try Data(contentsOf: outputDirectory.appendingPathComponent("formats/meeting.json"))
        let json = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        #expect(json?["language"] as? String == "en")
        #expect(
            formatter.availableBaseName(
                preferred: "meeting",
                outputDirectory: outputDirectory,
                formats: Set(OutputFormat.allCases)
            ) == "meeting-2"
        )
    }

    @Test
    func appPathsSelectsCollisionSafeArchiveNames() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let paths = AppPaths(projectRoot: root, appSupport: root, stateDirectory: root)
        let first = paths.availableURL(in: root, preferredName: "recording.m4a")
        #expect(first.lastPathComponent == "recording.m4a")
        try Data().write(to: first)

        let second = paths.availableURL(in: root, preferredName: "recording.m4a")
        #expect(second.lastPathComponent == "recording-2.m4a")
    }
}
