import Foundation
import Testing
@testable import WhisperBar

@Suite
struct RecordingRulesTests {
    @Test
    @MainActor
    func previewHasNoSideEffectsAndRetryOnlyRunsTheFailedAction() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let paths = fixture.paths
        let ref = fixture.reference
        let repository = TranscriptNoteRepository(paths: paths)
        try Data(#"{"segments":[{"start":0,"end":1,"text":"Hello"}]}"#.utf8).write(to: ref.jsonURL)
        _ = try repository.saveRecordingClassification(reference: ref, classification: fixture.context().classification)
        let good = fixture.rule(action: .copyTranscript(directory: fixture.destination.path))
        var failed = RecordingRule(id: "audio", name: "Audio", privacy: .private, kind: .diary,
                                   action: .copyAudio(directory: fixture.destination.path))
        var disabled = RecordingRule(id: "disabled", name: "Off", privacy: .private, kind: nil,
                                     action: .copyTranscript(directory: fixture.destination.path))
        disabled.enabled = false
        try RecordingRuleSet.save([good, failed, disabled], paths: paths)
        let item = try #require(TranscriptArchive.read(ref.jsonURL, paths: paths))
        let detail = TranscriptDetailStore(transcript: item, paths: paths)
        let preview = try detail.matchingRules()
        #expect(preview == [good, failed])
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
        let workflow = RecordingWorkflowCoordinator(paths: paths)
        try repository.saveArchivedRecording(reference: ref, url: nil)
        await #expect(throws: (any Error).self) {
            try await workflow.applyRules(reference: ref, language: .english, preview: preview)
        }
        let first = try repository.load(reference: ref)
        #expect(first.ruleReceipts?.map(\.result) == [.completed, .failed])
        #expect(first.ruleReceipts?.first?.output?.lastPathComponent == "diary.txt")
        #expect(first.ruleReceipts?.last?.message != nil)
        try repository.saveArchivedRecording(reference: ref, url: fixture.recording)
        _ = try await workflow.applyRules(reference: ref, language: .english, preview: preview, retry: failed)
        _ = try await workflow.applyRules(reference: ref, language: .english, preview: preview, retry: good)
        #expect(try repository.load(reference: ref).ruleReceipts?.map(\.result) == [.completed, .failed, .completed])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).sorted() == ["diary.m4a", "diary.txt"])
        failed.name = "Changed"
        try RecordingRuleSet.save([good, failed], paths: paths)
        await #expect(throws: (any Error).self) {
            try await workflow.applyRules(reference: ref, language: .english, preview: preview)
        }
    }

    @Test
    @MainActor
    func localOnlyPolicySurvivesQueueAndManualOverridesAndBlocksExternalWork() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let paths = fixture.paths
        let ref = fixture.reference
        let repo = TranscriptNoteRepository(paths: paths)
        let url = paths.incoming.appendingPathComponent("LocalOnly-Diary-2.m4a")
        var preset = RecordingPreset.diary
        preset.language = .swedish
        preset.applyRules = true
        let intake = RecordingIntake(preset: preset, baseName: ref.baseName, documentID: ref.documentID)
        try intake.publish(mix: fixture.recording, to: url, paths: paths)
        #expect(try RecordingIntake.read(for: url) == intake)
        let note = try repo.load(reference: ref)
        #expect(note.recordingClassification?.privacy == .private)
        #expect(note.recordingClassification?.kind == .diary)
        _ = try repo.saveRecordingClassification(reference: ref,
            classification: .init(title: "", privacy: .work, kind: .meeting), manual: true)
        try repo.savePreset(preset, reference: ref)
        #expect(try repo.load(reference: ref).recordingClassification?.privacy == .work)
        try Data(#"{"segments":[{"start":0,"end":1,"text":"Sensitive"}]}"#.utf8).write(to: ref.jsonURL)
        let workflow = RecordingWorkflowCoordinator(paths: paths, classifier: DiaryClassifier())
        try await workflow.processNewRecording(reference: ref, archivedURL: nil, language: .swedish, automaticallyGenerateNotes: true)
        await #expect(throws: RecordingPreset.PresetError.self) { try await workflow.classify(reference: ref) }
        await #expect(throws: RecordingPreset.PresetError.self) { try await workflow.applyRules(reference: ref, language: .english) }
        await #expect(throws: RecordingPreset.PresetError.self) {
            try await MeetingNotesService(paths: paths, generator: ForbiddenGenerator()).generate(reference: ref, language: .english)
        }
        #expect(try repo.load(reference: ref).ruleReceipts == nil)
        try FileManager.default.removeItem(at: RecordingIntake.marker(for: url))
        #expect(throws: RecordingPreset.PresetError.self) { try RecordingIntake.read(for: url) }
    }

    private struct ForbiddenGenerator: MeetingNotesGenerating {
        func generate(from source: MeetingNotesSource, language: MeetingNotesLanguage) async throws -> GeneratedMeetingNotes {
            Issue.record("Local-only text reached a generator")
            throw CancellationError()
        }
    }

    @Test
    func presetsResolvePersistentDeviceIdentityAndRejectInvalidNames() throws {
        let mic = MicrophoneDevice(id: 5, uid: "stable", name: "Podcast")
        var preset = RecordingPreset.diary
        preset.microphoneUID = "stable"
        let settings = RecordingPreferences(presets: [preset], shortcutID: preset.id)
        let restored = try JSONDecoder().decode(RecordingPreferences.self, from: JSONEncoder().encode(settings))
        #expect(try restored.shortcutPreset?.microphone(in: [mic]) == mic)
        #expect(throws: MeetingRecordingError.self) { try preset.microphone(in: []) }
        #expect(throws: RecordingPreset.PresetError.self) { try RecordingPreset.validate([preset, preset]) }
        #expect(throws: RecordingPreset.PresetError.self) { try RecordingPreset.validate([.init(name: "../bad")]) }
    }

    @Test
    @MainActor
    func automaticWorkflowClassifiesThenAppliesEachMatchingRuleOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let transcript = """
        {"language":"en","transcriptPhase":"final","segments":[{"start":0,"end":1,"text":"My diary entry"}]}
        """
        try Data(transcript.utf8).write(to: fixture.reference.jsonURL)
        let rules = [
            RecordingRule(id: "diary", name: "Diary", privacy: .private, kind: .diary,
                          action: .copyAudio(directory: fixture.destination.path)),
            RecordingRule(id: "work", name: "Work", privacy: .work, kind: nil,
                          action: .copyTranscript(directory: fixture.destination.path)),
        ]
        let config = try RecordingRuleSet.prepareFile(paths: fixture.paths)
        try JSONEncoder().encode(rules).write(to: config, options: .atomic)
        let coordinator = RecordingWorkflowCoordinator(paths: fixture.paths, classifier: DiaryClassifier())
        let repository = TranscriptNoteRepository(paths: fixture.paths)
        try repository.saveArchivedRecording(reference: fixture.reference, url: fixture.recording)

        try await coordinator.processNewRecording(
            reference: fixture.reference, archivedURL: fixture.recording,
            language: .english, automaticallyGenerateNotes: false
        )
        let firstResult = try repository.load(reference: fixture.reference)
        #expect(firstResult.title == "Example diary")
        #expect(firstResult.recordingRuleRuns == ["diary": .completed])
        let retry = try await coordinator.applyRules(reference: fixture.reference, language: .english)
        #expect(retry.contains("1 previously attempted"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path) == ["diary.m4a"])
    }

    private struct DiaryClassifier: RecordingClassifying {
        func classify(transcript: String, language: String, calendarTitle: String?) async throws -> RecordingClassification {
            RecordingClassification(title: "Example diary", privacy: .private, kind: .diary)
        }
    }

    @Test
    func diaryRulesCopyTheFinalTranscriptWithoutChangingTheLibrary() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let rule = fixture.rule(action: .copyTranscript(directory: fixture.destination.path))
        let context = fixture.context()
        let executor = RecordingRuleExecutor(paths: fixture.paths)

        #expect(rule.matches(context.classification))
        #expect(!rule.matches(RecordingClassification(title: "Work", privacy: .work, kind: .diary)))
        #expect(!rule.matches(RecordingClassification(title: "Unknown", privacy: .uncertain, kind: .diary)))
        #expect(!rule.matches(RecordingClassification(title: "Meeting", privacy: .private, kind: .meeting)))

        let first = try #require(try await executor.execute(rule, context: context))
        let second = try #require(try await executor.execute(rule, context: context))
        #expect(first.lastPathComponent == fixture.reference.textURL.lastPathComponent)
        #expect(first != second)
        #expect(try String(contentsOf: first, encoding: .utf8) == Fixture.transcript)
        #expect(try String(contentsOf: second, encoding: .utf8) == Fixture.transcript)
        #expect(try String(contentsOf: fixture.reference.textURL, encoding: .utf8) == Fixture.transcript)
    }

    @Test
    func exportsSelfContainedGeneratedNotes() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let rule = fixture.rule(
            privacy: .work, kind: .meeting,
            action: .exportNotes(directory: fixture.destination.path)
        )
        let context = fixture.context(privacy: .work, kind: .meeting, generatedNotes: "### Agenda\n\n1. Test")
        let executor = RecordingRuleExecutor(paths: fixture.paths)
        #expect(rule.requiresGeneratedNotes)

        let output = try #require(try await executor.execute(rule, context: context))
        let markdown = try String(contentsOf: output, encoding: .utf8)
        #expect(markdown == "# Diary title\n\n## Agenda\n\n1. Test\n")
        #expect(!markdown.contains("Structured transcript"))
    }

    @Test
    func incomingDirectoriesCannotBeDestinationsEvenThroughSymlinks() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alias = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.paths.incoming)
        let invalid = alias.appendingPathComponent("new-subdirectory")
        let executor = RecordingRuleExecutor(paths: fixture.paths)
        let rule = fixture.rule(action: .copyAudio(directory: invalid.path))

        do {
            _ = try await executor.execute(rule, context: fixture.context())
            Issue.record("Expected the rule to reject a destination beneath the incoming folder.")
        } catch RecordingRuleError.destinationIsIncoming {
            #expect(!FileManager.default.fileExists(atPath: invalid.path))
        }
    }

    @Test
    func scriptReceivesManifestAndLiteralArguments() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let scriptURL = fixture.root.appendingPathComponent("verify arguments.sh")
        let capturedManifestURL = fixture.root.appendingPathComponent("captured-manifest.json")
        let capturedArgumentURL = fixture.root.appendingPathComponent("captured-argument.txt")
        let capturedNotesURL = fixture.root.appendingPathComponent("captured-notes.md")
        let literal = "$(echo unexpected); '*.txt'"
        let script = """
        #!/bin/sh
        set -eu
        /bin/cat "$1" > "$2"
        /usr/bin/printf '%s' "$3" > "$4"
        notes=$(/usr/bin/plutil -extract notesPath raw "$1")
        /bin/cat "$notes" > "$5"

        """
        try Data(script.utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        let rule = fixture.rule(action: .runScript(
            executable: scriptURL.path,
            arguments: [capturedManifestURL.path, literal, capturedArgumentURL.path, capturedNotesURL.path],
            requiresGeneratedNotes: true
        ))
        let executor = RecordingRuleExecutor(paths: fixture.paths)
        let context = fixture.context(generatedNotes: "### Diary\n\nAn entry.")

        #expect(rule.requiresGeneratedNotes)
        let output = try await executor.execute(rule, context: context)
        #expect(output == nil)
        #expect(try String(contentsOf: capturedArgumentURL, encoding: .utf8) == literal)
        #expect(try String(contentsOf: capturedNotesURL, encoding: .utf8) == "# Diary title\n\n## Diary\n\nAn entry.\n")
        let manifestData = try Data(contentsOf: capturedManifestURL)
        let manifest = try #require(JSONSerialization.jsonObject(with: manifestData) as? [String: String])
        #expect(manifest["ruleID"] == rule.id)
        #expect(manifest["documentID"] == fixture.reference.documentID)
        #expect(manifest["privacy"] == "private")
        #expect(manifest["kind"] == "diary")
        #expect(manifest["title"] == context.note.title)
        #expect(manifest["recordingPath"] == fixture.recording.path)
        #expect(manifest["transcriptPath"] == fixture.reference.textURL.path)
        #expect(manifest["structuredTranscriptPath"] == fixture.reference.jsonURL.path)
        #expect(!FileManager.default.fileExists(atPath: try #require(manifest["notesPath"])))
    }

    @Test
    func ruleFileIsOptInAndRejectsAnInvalidConfiguration() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(try RecordingRuleSet.load(paths: fixture.paths).isEmpty)
        let url = try RecordingRuleSet.prepareFile(paths: fixture.paths)
        #expect(try RecordingRuleSet.load(paths: fixture.paths).isEmpty)

        let valid = """
        [{"id":"private-diary","name":"Private diary","kind":"diary","privacy":"private",
          "action":{"type":"copyTranscript","directory":"~/Documents/Diary"}}]
        """
        try Data(valid.utf8).write(to: url)
        #expect(try RecordingRuleSet.prepareFile(paths: fixture.paths) == url)
        let rules = try RecordingRuleSet.load(paths: fixture.paths)
        #expect(rules.count == 1)
        #expect(rules.first?.action == .copyTranscript(directory: "~/Documents/Diary"))

        let missingPrivacy = valid.replacingOccurrences(of: "\"privacy\":\"private\",", with: "")
        let uncertainPrivacy = valid.replacingOccurrences(of: "\"privacy\":\"private\"", with: "\"privacy\":\"uncertain\"")
        let relativeDestination = valid.replacingOccurrences(of: "~/Documents/Diary", with: "relative")
        let multiple = "[\(valid.dropFirst().dropLast()),\(valid.dropFirst().dropLast())]"
        for invalid in [missingPrivacy, uncertainPrivacy, relativeDestination, multiple] {
            try Data(invalid.utf8).write(to: url)
            #expect(throws: RecordingRuleError.self) { try RecordingRuleSet.load(paths: fixture.paths) }
        }
    }

    private struct Fixture {
        static let transcript = "This is a diary transcript for a recording rule test."

        let root: URL
        let paths: AppPaths
        let reference: TranscriptNoteReference
        let recording: URL

        var destination: URL { self.root.appendingPathComponent("exports", isDirectory: true) }

        init() throws {
            self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            self.paths = AppPaths(projectRoot: root, appSupport: root.appendingPathComponent("support"), stateDirectory: root.appendingPathComponent("state"))
            self.reference = TranscriptNoteReference(documentID: "recording-test", baseName: "diary", originalFilename: "diary.m4a", paths: paths)
            self.recording = paths.archive.appendingPathComponent("diary.m4a")
            try paths.createRuntimeDirectories()
            try FileManager.default.createDirectory(at: reference.jsonURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(Self.transcript.utf8).write(to: reference.textURL)
            try Data("{}".utf8).write(to: reference.jsonURL)
            try Data("fake recording".utf8).write(to: recording)
        }

        func remove() {
            try? FileManager.default.removeItem(at: self.root)
        }

        func context(
            privacy: RecordingPrivacy = .private,
            kind: RecordingKind = .diary,
            generatedNotes: String? = nil
        ) -> RecordingRuleContext {
            let classification = RecordingClassification(title: "Diary title", privacy: privacy, kind: kind)
            var note = TranscriptNoteDocument(reference: self.reference)
            note.title = classification.title
            note.generatedNotes = generatedNotes
            return RecordingRuleContext(classification: classification, reference: self.reference, recordingURL: self.recording, note: note)
        }

        func rule(
            privacy: RecordingPrivacy = .private,
            kind: RecordingKind = .diary,
            action: RecordingRuleAction
        ) -> RecordingRule {
            RecordingRule(id: "test-rule", name: "Fixture rule", privacy: privacy, kind: kind, action: action)
        }
    }
}
