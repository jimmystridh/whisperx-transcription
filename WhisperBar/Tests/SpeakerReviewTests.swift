import Foundation
import Testing

@testable import WhisperBar

@Suite(.serialized)
@MainActor
struct SpeakerReviewTests {
    @Test
    func manuscriptGroupsAndSearchesSpeakerUtterancesInFirstAppearanceOrder() throws {
        let document = try ManuscriptDocument(data: Self.fixtureData())

        #expect(document.speakers.map(\.label) == ["SPEAKER_01", "SPEAKER_00"])
        #expect(document.speakers.map(\.displayLabel) == ["Speaker 2", "Speaker 1"])
        #expect(document.speakers[0].utteranceCount == 2)
        #expect(document.speakers[0].speakingDuration == 3.5)
        #expect(document.utterances(speaker: "SPEAKER_01", matching: "Jimmy").map(\.id) == [0])
        #expect(document.utterances(speaker: "SPEAKER_01", matching: "missing").isEmpty)
        #expect(document.utterances[0].timestamp == "0:01")
    }

    @Test
    func renamePreservesUnknownPythonFieldsAndUpdatesEverySpeakerOccurrence() throws {
        var document = try ManuscriptDocument(data: Self.fixtureData())

        let replacements = try document.renameSpeaker(from: "SPEAKER_01", to: "Jimmy")
        let output = try JSONSerialization.jsonObject(with: document.serializedData()) as? [String: Any]
        let segments = output?["segments"] as? [[String: Any]]
        let firstWords = segments?[0]["words"] as? [[String: Any]]
        let wordSegments = output?["word_segments"] as? [[String: Any]]

        #expect(replacements == 5)
        #expect(segments?[0]["speaker"] as? String == "Jimmy")
        #expect(firstWords?[0]["speaker"] as? String == "Jimmy")
        #expect(wordSegments?[0]["speaker"] as? String == "Jimmy")
        #expect(firstWords?[0]["score"] as? Double == 0.91)
        #expect((output?["custom_metadata"] as? [String: Any])?["keep_me"] as? Bool == true)
        #expect(document.speakers.map(\.label) == ["Jimmy", "SPEAKER_00"])
    }

    @Test
    func storeRenamesEveryExistingFormatAndCanUndo() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let formatsDirectory = directory.appendingPathComponent("formats", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: formatsDirectory, withIntermediateDirectories: true)

        let jsonURL = formatsDirectory.appendingPathComponent("meeting.json")
        let txtURL = directory.appendingPathComponent("meeting.txt")
        let srtURL = formatsDirectory.appendingPathComponent("meeting.srt")
        let vttURL = formatsDirectory.appendingPathComponent("meeting.vtt")
        let tsvURL = formatsDirectory.appendingPathComponent("meeting.tsv")
        try Self.fixtureData().write(to: jsonURL)
        for url in [txtURL, srtURL, vttURL, tsvURL] {
            try "[SPEAKER_01] old output".write(to: url, atomically: true, encoding: .utf8)
        }

        let store = try SpeakerReviewStore(fileURL: txtURL)
        let selectedName = try store.renameSpeaker("SPEAKER_01", to: "Jimmy")

        #expect(selectedName == "Jimmy")
        #expect(store.speakers.map(\.label) == ["Jimmy", "SPEAKER_00"])
        #expect(store.canUndo)
        let renamedJSON = try String(contentsOf: jsonURL, encoding: .utf8)
        #expect(renamedJSON.contains("\"speaker\" : \"Jimmy\""))
        #expect(!renamedJSON.contains("\"speaker\" : \"SPEAKER_01\""))
        for url in [txtURL, srtURL, vttURL, tsvURL] {
            let content = try String(contentsOf: url, encoding: .utf8)
            #expect(content.contains("Jimmy"))
            #expect(!content.contains("SPEAKER_01"))
        }

        try store.undoLastRename()

        #expect(!store.canUndo)
        #expect(store.speakers.map(\.label) == ["SPEAKER_01", "SPEAKER_00"])
        let restoredJSON = try String(contentsOf: jsonURL, encoding: .utf8)
        #expect(restoredJSON.contains("\"speaker\" : \"SPEAKER_01\""))
        #expect(!restoredJSON.contains("\"speaker\" : \"Jimmy\""))
        for url in [txtURL, srtURL, vttURL, tsvURL] {
            let content = try String(contentsOf: url, encoding: .utf8)
            #expect(content.contains("SPEAKER_01"))
        }
    }

    @Test
    func storeRejectsBlankAndUnchangedNamesWithoutWriting() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let jsonURL = directory.appendingPathComponent("meeting.json")
        try Self.fixtureData().write(to: jsonURL)
        let original = try Data(contentsOf: jsonURL)
        let store = try SpeakerReviewStore(fileURL: jsonURL)

        #expect(throws: SpeakerReviewError.self) {
            try store.renameSpeaker("SPEAKER_01", to: "   ")
        }
        #expect(throws: SpeakerReviewError.self) {
            try store.renameSpeaker("SPEAKER_01", to: "SPEAKER_01")
        }
        #expect(try Data(contentsOf: jsonURL) == original)
    }

    @Test
    func storeMergesLabelsWhenTheNameAlreadyBelongsToAnotherSpeaker() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let jsonURL = directory.appendingPathComponent("meeting.json")
        try Self.fixtureData().write(to: jsonURL)
        let store = try SpeakerReviewStore(fileURL: jsonURL)

        let selectedName = try store.renameSpeaker("SPEAKER_01", to: "speaker_00")

        #expect(selectedName == "SPEAKER_00")
        #expect(store.speakers.count == 1)
        #expect(store.speakers[0].utteranceCount == 3)
        try store.undoLastRename()
        #expect(store.speakers.map(\.label) == ["SPEAKER_01", "SPEAKER_00"])
    }

    @Test
    func resolverFindsLegacyRootAndNativeSidecarLayouts() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let formatsDirectory = directory.appendingPathComponent("formats", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: formatsDirectory, withIntermediateDirectories: true)

        let rootJSON = directory.appendingPathComponent("legacy.json")
        try Self.fixtureData().write(to: rootJSON)
        let legacy = try TranscriptArtifacts.resolve(
            startingAt: directory.appendingPathComponent("legacy.txt")
        )
        #expect(legacy.jsonURL == rootJSON)

        let nativeJSON = formatsDirectory.appendingPathComponent("native.json")
        try Self.fixtureData().write(to: nativeJSON)
        let native = try TranscriptArtifacts.resolve(
            startingAt: directory.appendingPathComponent("native.txt")
        )
        #expect(native.jsonURL == nativeJSON)
    }

    private static func fixtureData() -> Data {
        Data(
            """
            {
              "custom_metadata": {"keep_me": true},
              "language": "en",
              "segments": [
                {
                  "start": 1.0,
                  "end": 3.0,
                  "text": "Jimmy introduces the agenda.",
                  "speaker": "SPEAKER_01",
                  "words": [
                    {"word": "Jimmy", "start": 1.0, "end": 1.5, "score": 0.91, "speaker": "SPEAKER_01"}
                  ]
                },
                {
                  "start": 3.0,
                  "end": 4.0,
                  "text": "Thanks, Jimmy.",
                  "speaker": "SPEAKER_00",
                  "words": [
                    {"word": "Thanks", "start": 3.0, "end": 3.5, "speaker": "SPEAKER_00"}
                  ]
                },
                {
                  "start": 5.0,
                  "end": 6.5,
                  "text": "Let us get started.",
                  "speaker": "SPEAKER_01",
                  "words": [
                    {"word": "started", "start": 6.0, "end": 6.5, "speaker": "SPEAKER_01"}
                  ]
                }
              ],
              "word_segments": [
                {"word": "Jimmy", "start": 1.0, "end": 1.5, "score": 0.91, "speaker": "SPEAKER_01"}
              ]
            }
            """.utf8
        )
    }
}
