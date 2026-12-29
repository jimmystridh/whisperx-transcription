import Foundation
import Testing

@testable import WhisperBar

@Suite(.serialized)
@MainActor
struct TranscriptNoteTests {
    @Test
    func adoptsTheMeetingNameOnlyWhileTheTitleIsTheDefault() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let reference = TranscriptNoteReference(
            documentID: "meeting-name",
            baseName: "Google Meet 2026-11-19 09.00.00",
            originalFilename: "Google Meet 2026-11-19 09.00.00.m4a",
            paths: paths
        )
        let repository = TranscriptNoteRepository(paths: paths)
        try repository.prepare(reference: reference)

        #expect(try repository.adoptTitle(reference: reference, title: "Meet – Weekly sync").title == "Meet – Weekly sync")
        #expect(try repository.adoptTitle(
            reference: reference,
            title: "Weekly sync",
            replacing: "Meet – Weekly sync"
        ).title == "Weekly sync")
        #expect(try repository.adoptTitle(reference: reference, title: "Something else").title == "Weekly sync")
        try repository.save(reference: reference, title: "My own title", notes: "")
        #expect(try repository.adoptTitle(
            reference: reference,
            title: "Weekly sync v2",
            replacing: "Weekly sync"
        ).title == "My own title")
    }

    @Test
    func savesEditableTitleAndNotesAsDurableMarkdown() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let reference = TranscriptNoteReference(
            documentID: "meeting-1",
            baseName: "Weekly planning",
            originalFilename: "Weekly planning.m4a",
            paths: paths
        )
        let repository = TranscriptNoteRepository(paths: paths)

        let prepared = try repository.prepare(reference: reference)
        #expect(prepared.title == "Weekly planning")
        #expect(FileManager.default.fileExists(
            atPath: repository.markdownURL(baseName: reference.baseName).path
        ))

        let saved = try repository.save(
            reference: reference,
            title: "Product launch\nreview",
            notes: "- Decide launch date\n- Jimmy owns the follow-up"
        )
        #expect(saved.title == "Product launch review")
        #expect(saved.notes.contains("Jimmy owns"))

        let markdown = try String(
            contentsOf: repository.markdownURL(baseName: reference.baseName),
            encoding: .utf8
        )
        #expect(markdown.contains("# Product launch review"))
        #expect(markdown.contains("## My notes"))
        #expect(markdown.contains("- Jimmy owns the follow-up"))
        #expect(markdown.contains("[Transcript](../Weekly%20planning.txt)"))

        let finalReference = TranscriptNoteReference(
            documentID: "a-replacement-history-id",
            baseName: reference.baseName,
            originalFilename: reference.originalFilename,
            paths: paths
        )
        let afterFinalPreparation = try repository.prepare(reference: finalReference)
        #expect(afterFinalPreparation.title == saved.title)
        #expect(afterFinalPreparation.notes == saved.notes)
    }

    @Test
    func acceptsNotesBeforeSpeechAndKeepsThemWhileTranscriptUpdates() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let reference = TranscriptNoteReference(
            documentID: "live-meeting",
            baseName: "Live meeting",
            originalFilename: "Live meeting.m4a",
            paths: paths
        )
        let store = try TranscriptPreviewStore(liveReference: reference, paths: paths)

        #expect(!store.hasTranscript)
        store.setTitle("Architecture decisions")
        store.setNotes("Question: should this remain local-first?")
        store.saveNoteNow()

        try FileManager.default.createDirectory(
            at: reference.jsonURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Self.transcriptJSON(phase: .draft, text: "First live excerpt")
            .write(to: reference.jsonURL)
        store.refresh()

        #expect(store.hasTranscript)
        #expect(store.isDraft)
        #expect(store.snapshot.excerpts.first?.text == "First live excerpt")

        try Self.transcriptJSON(phase: .final, text: "Accurate final excerpt")
            .write(to: reference.jsonURL, options: .atomic)
        store.refresh()

        #expect(!store.isDraft)
        #expect(store.title == "Architecture decisions")
        #expect(store.notes == "Question: should this remain local-first?")
        let saved = try TranscriptNoteRepository(paths: paths).load(reference: reference)
        #expect(saved.title == store.title)
        #expect(saved.notes == store.notes)
    }

    @Test
    func historyUsesManualTitleAndMakesNotesAvailableForSearch() async throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let transcriptURL = paths.transcripts.appendingPathComponent("raw-filename.txt")
        try "Transcript".write(to: transcriptURL, atomically: true, encoding: .utf8)
        let record = Transcript(
            id: "history-1",
            originalFilename: "raw-filename.m4a",
            transcriptPath: transcriptURL.path,
            completedAt: ISO8601DateFormatter().string(from: Date()),
            durationSeconds: 60,
            language: "en",
            speakerCount: 0,
            success: true,
            error: nil
        )
        try JSONEncoder().encode(["transcripts": [record]])
            .write(to: paths.historyFile, options: .atomic)
        let reference = TranscriptNoteReference(
            documentID: record.id,
            baseName: "raw-filename",
            originalFilename: record.originalFilename,
            paths: paths
        )
        try TranscriptNoteRepository(paths: paths).save(
            reference: reference,
            title: "Customer discovery",
            notes: "Ask about offline workflows"
        )

        let history = HistoryStore(paths: paths)
        await history.loadHistory()
        let decorated = try #require(history.transcripts.first)
        #expect(decorated.displayName == "Customer discovery")
        #expect(decorated.sourceDisplayName == "raw-filename")
        #expect(decorated.manualNotes.contains("offline workflows"))
        #expect(decorated.hasManualNotes)
    }

    private static func temporaryPaths() throws -> (URL, AppPaths) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let paths = AppPaths(
            projectRoot: root,
            appSupport: root.appendingPathComponent("support", isDirectory: true),
            stateDirectory: root.appendingPathComponent("state", isDirectory: true)
        )
        try paths.createRuntimeDirectories()
        return (root, paths)
    }

    private static func transcriptJSON(phase: TranscriptPhase, text: String) -> Data {
        Data(
            """
            {
              "language": "en",
              "modelName": "openai_whisper-base",
              "processingTime": 1,
              "transcriptPhase": "\(phase.rawValue)",
              "segments": [
                {"start": 0, "end": 2, "text": "\(text)"}
              ]
            }
            """.utf8
        )
    }
}
