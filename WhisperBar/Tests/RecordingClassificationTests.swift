import Foundation
import Testing

@testable import WhisperBar

@Suite
@MainActor
struct RecordingClassificationTests {
    @Test
    func savesTheGeneratedDisplayTitleAndClassification() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let service = RecordingClassificationService(classifier: StubClassifier { transcript, language, title in
            #expect(transcript == "Today I took a walk and wrote in my journal.")
            #expect(language == "en")
            #expect(title == nil)
            return RecordingClassification(title: "  Evening\n walk  ", privacy: .private, kind: .diary)
        })

        let saved = try await service.classify(reference: fixture.reference, repository: fixture.repository)

        #expect(saved.title == "Evening walk")
        #expect(saved.recordingClassification?.privacy == .private)
        #expect(saved.recordingClassification?.kind == .diary)
        let reloaded = try fixture.repository.load(reference: fixture.reference)
        #expect(reloaded.title == saved.title)
        #expect(reloaded.recordingClassification == saved.recordingClassification)
        let markdown = try String(
            contentsOf: fixture.repository.markdownURL(baseName: fixture.reference.baseName),
            encoding: .utf8
        )
        #expect(markdown.hasPrefix("# Evening walk\n"))
        #expect(markdown.contains("Private · Diary"))
    }

    @Test(arguments: [false, true])
    func retainsCalendarAndUserTitles(useManualTitle: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try fixture.repository.enrich(reference: fixture.reference, calendarContext: CalendarMeetingContext(
            eventIdentifier: "synthetic-event",
            title: "Scheduled review",
            startDate: start,
            endDate: start.addingTimeInterval(1_800),
            calendarName: "Example Calendar",
            accountName: "Example Account",
            providerName: "Example Provider",
            organizer: nil,
            participants: [],
            meetingURL: nil,
            location: nil
        ))
        if useManualTitle {
            try fixture.repository.save(reference: fixture.reference, title: "My own title", notes: "Handwritten note")
        }
        let service = RecordingClassificationService(classifier: StubClassifier { _, _, calendarTitle in
            #expect(calendarTitle == "Scheduled review")
            return RecordingClassification(title: "Suggested title", privacy: .work, kind: .meeting)
        })

        let saved = try await service.classify(reference: fixture.reference, repository: fixture.repository)

        #expect(saved.title == (useManualTitle ? "My own title" : "Scheduled review"))
        #expect(saved.notes == (useManualTitle ? "Handwritten note" : ""))
        #expect(saved.recordingClassification?.title == "Suggested title")
    }

    @Test
    func preservesManualPrivacyAndKindOnReclassification() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let service = RecordingClassificationService(classifier: StubClassifier { _, _, _ in
            RecordingClassification(title: "Planning discussion", privacy: .work, kind: .meeting)
        })
        let initiallyClassified = try await service.classify(reference: fixture.reference, repository: fixture.repository)
        #expect(initiallyClassified.recordingClassification?.privacy == .work)
        #expect(initiallyClassified.recordingClassification?.kind == .meeting)

        _ = try fixture.repository.saveRecordingClassification(
            reference: fixture.reference,
            classification: RecordingClassification(title: initiallyClassified.title, privacy: .private, kind: .diary),
            manual: true
        )

        let saved = try await service.classify(reference: fixture.reference, repository: fixture.repository)

        #expect(saved.recordingClassificationWasEdited == true)
        #expect(saved.recordingClassification?.privacy == .private)
        #expect(saved.recordingClassification?.kind == .diary)
    }

    @Test
    func rejectsResultsAfterTheFinalTranscriptChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let transcriptURL = fixture.reference.jsonURL
        let service = RecordingClassificationService(classifier: StubClassifier { _, _, _ in
            var replacement = try Data(contentsOf: transcriptURL)
            replacement.append(0x0A)
            try replacement.write(to: transcriptURL, options: .atomic)
            return RecordingClassification(title: "Stale title", privacy: .work, kind: .meeting)
        })

        await #expect(throws: MeetingNotesGenerationError.self) {
            try await service.classify(reference: fixture.reference, repository: fixture.repository)
        }
        let saved = try fixture.repository.load(reference: fixture.reference)
        #expect(saved.title == fixture.reference.baseName)
        #expect(saved.recordingClassification == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WHISPERBAR_RUN_LUNA_INTEGRATION_TESTS"] == "1"))
    func classifiesASyntheticSwedishDiaryWithLuna() async throws {
        let classification = try await LunaRecordingClassifier().classify(
            transcript: """
            Kära dagbok. I dag gick jag en promenad i parken och såg de första vårblommorna.
            Sedan lagade jag middag hemma och läste min bok. Jag vill gärna minnas hur lugn jag kände mig.
            """,
            language: "sv",
            calendarTitle: nil
        )

        #expect(classification.privacy == .private)
        #expect(classification.kind == .diary)
        #expect(!classification.title.isEmpty)
    }

    private struct Fixture {
        let root: URL
        let reference: TranscriptNoteReference
        let repository: TranscriptNoteRepository

        init() throws {
            self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let paths = AppPaths(
                projectRoot: self.root,
                appSupport: self.root.appendingPathComponent("support"),
                stateDirectory: self.root.appendingPathComponent("state")
            )
            self.reference = TranscriptNoteReference(
                documentID: "recording-classification-test",
                baseName: "Manual Recording 2026-01-01",
                originalFilename: "Manual Recording 2026-01-01.m4a",
                paths: paths
            )
            self.repository = TranscriptNoteRepository(paths: paths)
            try paths.createRuntimeDirectories()
            try FileManager.default.createDirectory(
                at: self.reference.jsonURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("""
            {
              "language": "en",
              "modelName": "test-model",
              "processingTime": 1,
              "transcriptPhase": "final",
              "segments": [{"start": 0, "end": 2, "text": "Today I took a walk and wrote in my journal."}]
            }
            """.utf8).write(to: self.reference.jsonURL)
            try self.repository.prepare(reference: self.reference)
        }

        func remove() {
            try? FileManager.default.removeItem(at: self.root)
        }
    }

    private struct StubClassifier: RecordingClassifying {
        let result: @Sendable (String, String, String?) throws -> RecordingClassification

        func classify(transcript: String, language: String, calendarTitle: String?) async throws -> RecordingClassification {
            try self.result(transcript, language, calendarTitle)
        }
    }
}
