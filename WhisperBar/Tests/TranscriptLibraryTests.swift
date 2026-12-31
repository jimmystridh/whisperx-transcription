import Foundation
import Testing

@testable import WhisperBar

@Suite(.serialized)
@MainActor
struct TranscriptLibraryTests {
    @Test
    func obsidianLinksPagesAndPreservesEditsAcrossUpdates() async throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let vault = root.appendingPathComponent("work-vault").resolvingSymlinksInPath()
        try fm.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let settings = VaultSettings(work: .init(url: vault, automatic: true))
        let publisher = ObsidianPublisher(paths: paths)
        let repo = TranscriptNoteRepository(paths: paths)
        for name in ["alpha", "beta"] {
            let item = try Self.writeTranscriptFixture(paths: paths, baseName: name)
            let ref = TranscriptNoteReference(documentID: item.id, baseName: name, originalFilename: item.originalFilename, paths: paths)
            try repo.update(ref) {
                $0.recordingClassification = .init(title: name, privacy: .work, kind: .meeting)
                $0.calendarContext = Self.calendarContext()
                $0.notes = "Keep \(name)"
                $0.generatedNotes = "## Decisions\n\n- Ship \(name)"
            }
            _ = try await publisher.publish(name, settings: settings, manual: false)
        }
        let directory = vault.appendingPathComponent("WhisperBar")
        func first(_ folder: String) throws -> URL {
            try #require(fm.contentsOfDirectory(at: directory.appendingPathComponent(folder),
                                                 includingPropertiesForKeys: nil).first)
        }
        func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
        let daily = try first("Daily"), person = try first("People"), decisions = try first("Decisions")
        #expect(try read(daily).contains("[[WhisperBar/Recordings/"))
        #expect(try read(decisions).contains("Ship alpha"))
        #expect(try read(person).contains("Grace Hopper"))
        let result = try await publisher.publish("alpha", settings: settings, manual: true)
        let file = try #require(result)
        let original = try read(file)
        #expect(original.contains("Keep alpha") && !original.contains("Original opening line"))
        #expect(original.contains("[[WhisperBar/People/"))
        try ("My annotation\n" + original).write(to: file, atomically: true, encoding: .utf8)
        let ref = TranscriptNoteReference(documentID: "alpha", baseName: "alpha", originalFilename: "alpha.m4a", paths: paths)
        try repo.update(ref) { $0.notes = "Revised"; $0.generatedNotes = "## Summary\n\nUpdate" }
        _ = try await publisher.publish("alpha", settings: settings, manual: false)
        let revised = try read(file)
        #expect(revised.hasPrefix("My annotation") && revised.contains("Revised") && !revised.contains("Keep alpha"))
        #expect(try !read(decisions).contains("Ship alpha"))
        #expect(try read(decisions).contains("Ship beta"))
        _ = try await publisher.publish("alpha", settings: settings, manual: true)
        #expect(try read(file) == revised)
        try revised.replacingOccurrences(of: "Revised", with: "Hand edit").write(to: file, atomically: true, encoding: .utf8)
        do {
            _ = try await publisher.publish("alpha", settings: settings, manual: true)
            Issue.record("Overwrote a managed section after a hand edit")
        } catch VaultError.edited {}
        #expect(try read(file).contains("Hand edit"))
    }

    @Test
    func vaultRoutingRequiresOptInAndBlocksLocalDraftAndReclassifiedRecordings() async throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let publisher = ObsidianPublisher(paths: paths)
        let fm = FileManager.default
        let work = root.appendingPathComponent("work").resolvingSymlinksInPath()
        let personal = root.appendingPathComponent("personal").resolvingSymlinksInPath()
        for vault in [work, personal] {
            try fm.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        }
        var config = VaultSettings(work: .init(url: work), personal: .init(url: work.appendingPathComponent("private")))
        #expect(throws: VaultError.self) { try config.validate() }
        config.personal = .init(url: personal, automatic: true)
        let repo = TranscriptNoteRepository(paths: paths)
        let ref = TranscriptNoteReference(documentID: "test", baseName: "test", originalFilename: "test.m4a", paths: paths)
        _ = try Self.writeTranscriptFixture(paths: paths, baseName: "test", phase: .draft)
        try repo.update(ref) {
            $0.notes = "Private entry"
            $0.recordingClassification = .init(title: "Entry", privacy: .private, kind: .diary)
        }
        #expect(try await publisher.publish("test", settings: config, manual: false) == nil)
        _ = try Self.writeTranscriptFixture(paths: paths, baseName: "test")
        try repo.update(ref) { $0.recordingPreset = .diary }
        #expect(try await publisher.publish("test", settings: config, manual: false) == nil)
        try repo.update(ref) { $0.recordingPreset = nil; $0.recordingClassification = nil }
        #expect(try await publisher.publish("test", settings: config, manual: false) == nil)
        #expect(!fm.fileExists(atPath: personal.appendingPathComponent("WhisperBar").path))
        try repo.update(ref) { $0.recordingClassification = .init(title: "Entry", privacy: .private, kind: .diary) }
        #expect(try await publisher.publish("test", settings: config, manual: false) != nil)
        let daily = try #require(fm.contentsOfDirectory(at: personal.appendingPathComponent("WhisperBar/Daily"),
                                                       includingPropertiesForKeys: nil).first)
        #expect(try String(contentsOf: daily, encoding: .utf8).contains("Private entry"))
        try repo.update(ref) { $0.recordingClassification = .init(title: "Entry", privacy: .work, kind: .meeting) }
        #expect(try await publisher.publish("test", settings: config, manual: false) == nil)
        do {
            _ = try await publisher.publish("test", settings: config, manual: true)
            Issue.record("Copied an existing publication across vaults")
        } catch VaultError.scopeChanged {}
        #expect(!fm.fileExists(atPath: work.appendingPathComponent("WhisperBar").path))
    }

    @Test
    func workflowTemplatesLocalizeSectionsAndRespectPrivacyAndOverrides() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let ref = TranscriptNoteReference(documentID: "notes", baseName: "notes", originalFilename: "file.m4a", paths: paths)
        var note = TranscriptNoteDocument(reference: ref)
        note.recordingClassification = .init(title: "Example", privacy: .private, kind: .diary)
        var config = NoteWorkflows()
        #expect(!config.allowsAutomatic(note))
        #expect(config.resolve(note).id == "diary")
        let template = NoteWorkflow(name: "Plan", instructions: "Prioritize milestones",
                                    template: "# {{title}}\n\n{{actions}}\n\n{{summary}}")
        config.workflows.append(template)
        config.defaults["diary"] = template.id
        try config.save(paths: paths)
        let loaded = try NoteWorkflows.load(paths: paths)
        #expect(loaded.resolve(note) == template && loaded.allowsAutomatic(note))
        note.recordingPreset = .diary
        note.recordingPreset?.workflowID = "standup"
        #expect(loaded.resolve(note).id == "standup" && !loaded.allowsAutomatic(note))
        #expect(loaded.resolve(note, override: "brainstorm").id == "brainstorm")
        let source = GeneratedMeetingNotes(summary: "Sammanfattat", discussionPoints: [],
            decisions: [.init(decision: "Hidden", rationale: "")],
            actionItems: [.init(action: "Skicka", owner: "Ada", deadline: "Fredag", timestamp: "0:02")],
            openQuestions: [], risksAndBlockers: [])
        let output = template.render(source, title: "Test", language: .swedish, timestamps: ["0:02"])
        #expect(output.hasPrefix("# Test\n\n## Åtgärder"))
        #expect(output.contains("Skicka 〔0:02〕") && output.hasSuffix("Sammanfattat"))
        #expect(!output.contains("Hidden"))
        config.workflows[0].template = "{{invalid}}"
        #expect(throws: NoteWorkflows.Failure.self) { try config.save(paths: paths) }
        #expect(try NoteWorkflows.load(paths: paths) == loaded)
    }

    @Test
    func installedModelFindsSwedishPassagesForEnglishQuestionsWithoutKeywordOverlap() async throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let search = RecordingSearch(paths: paths)
        guard await search.modelAvailable() else { return }
        let examples = [
            "Vi beslutade att höja lönerna nästa kvartal.",
            "Kunden vill senarelägga leveransen av den nya appen.",
            "Jag köpte nya skor och spelade tennis i helgen.",
            "Vi behöver anställa fler utvecklare före sommaren."
        ]
        let items = try examples.enumerated().map { index, text in
            var item = try Self.writeTranscriptFixture(paths: paths, baseName: "sv-\(index)")
            item.searchText = text
            item.recordingClassification = .init(title: "Example", privacy: .work, kind: .meeting)
            return item
        }
        for (question, index) in [("What did we decide about pay raises?", 0), ("Who are we going to recruit?", 3),
                                  ("När ska vi släppa appen?", 1)] {
            let results = try await search.semanticSearch(question, scope: .work, transcripts: items) { _, _ in }
            #expect(results.first?.text == examples[index])
        }
    }

    @Test
    func semanticSearchRanksWithoutKeywordOverlapAndReusesOnlyCurrentVectors() async throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        var work = try Self.writeTranscriptFixture(paths: paths, baseName: "work")
        work.searchText = "Vi diskuterade löner"
        work.recordingClassification = .init(title: "Work", privacy: .work, kind: .meeting)
        var personal = try Self.writeTranscriptFixture(paths: paths, baseName: "personal")
        personal.searchText = "Pay review"
        personal.recordingClassification = .init(title: "Personal", privacy: .private, kind: .diary)
        let search = RecordingSearch(paths: paths)
        let hits = try await search.hybridSearch("salary", scope: .work, transcripts: [work, personal],
                                                 version: "fixture", embed: { @Sendable text in
            if text == "Pay review" { throw SemanticIndexError.empty }
            return text == "salary" || text.contains("löner") ? [1, 0] : [0, 1]
        })
        #expect(hits.map(\.transcript.id) == ["work"])
        let next = RecordingSearch(paths: paths)
        let cached = try await next.hybridSearch("salary", scope: .work, transcripts: [work], version: "fixture",
                                                 embed: { @Sendable text in
            guard text == "salary" else { throw SemanticIndexError.empty }
            return [1, 0]
        })
        #expect(cached.count == 1)
        work.searchText = "Äpplen"
        let edited = try await next.hybridSearch("salary", scope: .work, transcripts: [work], version: "fixture",
                                                 embed: { @Sendable text in text == "salary" ? [1, 0] : [0, 1] })
        #expect(edited.isEmpty)
        #expect(SemanticIndex.normalize([0, 0]).isEmpty)
    }

    @Test
    func legacyActionsStayDoneAcrossRefreshAndLinkOnlyToUnchangedSources() async throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try Self.writeTranscriptFixture(paths: paths, baseName: "prep")
        let ref = TranscriptNoteReference(documentID: item.id, baseName: "prep", originalFilename: item.originalFilename, paths: paths)
        let repo = TranscriptNoteRepository(paths: paths)
        let context = Self.calendarContext()
        try repo.enrich(reference: ref, calendarContext: context)
        let fingerprint = try #require(TranscriptFingerprint.make(from: ref.jsonURL))
        try repo.saveGenerated(reference: ref, markdown: """
        ## Sammanfattning

        Vi lanserar.

        ## Beslut

        - Lansera 〔0:00〕

        ## Åtgärder

        | Åtgärd | Ansvarig | Deadline |
        | --- | --- | --- |
        | Publicera 〔0:02〕 | Grace Hopper | Fredag |
        """, language: .swedish, sourceFingerprint: fingerprint)
        let archive = TranscriptArchive(paths: paths)
        let first = try #require(await archive.load(recent: [item])?.first)
        let record = MeetingRecord(first)
        #expect(record.names == ["Grace Hopper"])
        #expect(record.memory.summary == "Vi lanserar.")
        #expect(record.memory.decisions.first?.timestamp == "0:00")
        let action = try #require(record.actions.first)
        #expect(action.time == 2 && action.item.owner == "Grace Hopper")
        #expect(action.item.deadline == "Fredag" && !action.done)
        let event = UpcomingCalendarEvent(id: context.eventIdentifier, title: context.title,
            startDate: context.endDate, endDate: .distantFuture, meetingURL: context.meetingURL, calendarColorHex: nil)
        #expect(MeetingRecord.prep(for: event, in: [record]).map(\.id) == [record.id])
        let briefings = BriefingArchive(paths: paths)
        let declined = UpcomingCalendarEvent(id: event.id, title: event.title, startDate: event.startDate,
            endDate: event.endDate, meetingURL: event.meetingURL, calendarColorHex: nil, attendanceStatus: .declined)
        let prepared = try await briefings.prepare(events: [event, declined])
        #expect(prepared.count == 1)
        let brief = try #require(prepared.first)
        #expect(brief.summary == "Vi lanserar." && brief.decisions == ["Lansera"])
        #expect(brief.openCount == 1 && brief.questions.contains("Följ upp — Grace Hopper: Publicera (Fredag)"))
        var otherAccount = event
        otherAccount.accountName = "another@example.com"
        #expect(MeetingRecord.prep(for: otherAccount, in: [record]).isEmpty)
        var next = first
        next.note?.calendarContext = CalendarMeetingContext(eventIdentifier: context.eventIdentifier,
            title: context.title, startDate: context.startDate.addingTimeInterval(60), endDate: context.endDate,
            calendarName: context.calendarName, accountName: context.accountName, providerName: context.providerName,
            organizer: nil, participants: [], meetingURL: context.meetingURL, location: nil)
        let prep = MeetingRecord.prep(for: event, in: [record, MeetingRecord(next)])
        #expect(prep.first?.date == context.startDate.addingTimeInterval(60))
        try action.setDone(true, repository: repo)
        let refreshedBriefings = try await briefings.prepare(events: [event, otherAccount])
        #expect(refreshedBriefings.count == 1 && refreshedBriefings.first?.openCount == 0)
        let store = TranscriptDetailStore(transcript: first, paths: paths)
        try store.updateSegment(id: 1, text: "Revised")
        let edited = try #require(await archive.load(recent: [item], force: true)?.first)
        let changed = try #require(MeetingRecord(edited).actions.first)
        #expect(changed.done && changed.time == nil)
        try changed.setDone(false, repository: repo)
        #expect(try repo.load(reference: ref).completedActions?.isEmpty == true)
    }

    @Test
    func scopedSearchRejectsStaleAndLocalOnlySourcesBeforeSending() async throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = TranscriptNoteRepository(paths: paths)
        for name in ["work", "diary", "unclassified"] {
            let item = try Self.writeTranscriptFixture(paths: paths, baseName: name)
            let ref = TranscriptNoteReference(documentID: item.id, baseName: name, originalFilename: item.originalFilename, paths: paths)
            if name == "work" { try repo.savePreset(.meeting, reference: ref) }
            if name == "diary" { try repo.savePreset(.diary, reference: ref) }
        }
        let archive = TranscriptArchive(paths: paths)
        let items = try #require(await archive.load(recent: []))
        #expect(items.count == 3)
        #expect(items.first { $0.id == "work" }?.privacy == .work)
        #expect(items.first { $0.id == "work" }?.indexedSegments.count == 2)
        let search = RecordingSearch()
        let work = try await search.search("What was the opening line?", scope: .work, transcripts: items)
        let personal = try await search.search("opening", scope: .private, transcripts: items)
        #expect(work.count == 1)
        #expect(personal.count == 1)
        let hit = try #require(work.first)
        #expect(hit.start == 0 && hit.canSend)
        try hit.verify(scope: .work, repository: repo)
        let local = try #require(personal.first)
        #expect(!local.canSend)
        #expect(throws: RecordingSearchError.self) { try local.verify(scope: .private, repository: repo) }
        #expect(throws: RecordingSearchError.self) { try hit.verify(scope: .private, repository: repo) }
        let store = TranscriptDetailStore(transcript: hit.transcript, paths: paths)
        try store.updateSegment(id: 0, text: "Different")
        #expect(throws: RecordingSearchError.self) { try hit.verify(scope: .work, repository: repo) }
        let refreshed = try #require(await archive.load(recent: [], force: true))
        #expect(try await search.search("opening", scope: .work, transcripts: refreshed).isEmpty)
    }

    @Test
    func profileEnrollmentIsOptionalScopedAndIndividuallyDeletable() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = Personalization(paths: paths, defaults: defaults)
        let item = try Self.writeTranscriptFixture(paths: paths, baseName: "review")
        let url = paths.transcripts.appendingPathComponent("formats/review.json")
        let profile = VoiceProfile(name: "Anna", scope: .work, embedding: [1, 0])
        model.stage(["SPEAKER_00": profile.embedding], for: url)
        #expect(model.embeddings(for: url).isEmpty)
        model.setEnabled(true)
        model.stage(["SPEAKER_00": profile.embedding, "SPEAKER_01": [0, 1]], for: url)
        model.enroll(profile)
        let restored = Personalization(paths: paths, defaults: defaults)
        #expect(restored.profiles == [profile] && restored.embeddings(for: url).isEmpty)
        #expect(VoiceProfile.suggest([1, 0], profiles: model.profiles, scope: .work, invitees: []) == "Anna")
        #expect(VoiceProfile.suggest([1, 0], profiles: model.profiles, scope: .private, invitees: []) == nil)
        #expect(VoiceProfile.suggest([0, 0], profiles: model.profiles, scope: .work, invitees: ["Anna"]) == nil)
        model.enroll(.init(name: "Bo", scope: .work, embedding: [1, 0.1]))
        #expect(VoiceProfile.suggest([1, 0], profiles: model.profiles, scope: .work, invitees: ["Anna"]) == nil)
        model.removeProfile(profile.id)
        #expect(model.profiles.map(\.name) == ["Bo"])
        let review = try SpeakerReviewStore(fileURL: URL(fileURLWithPath: item.transcriptPath), paths: paths, personalization: model)
        try review.renameSpeaker("SPEAKER_00", to: "Anna")
        #expect(review.embedding(for: "SPEAKER_01") == [0, 1])
        #expect(!String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("embedding"))
        model.setEnabled(false)
        #expect(review.embedding(for: "SPEAKER_01") == nil)
        model.setEnabled(true)
        try review.undoLastRename()
        #expect(review.embedding(for: "SPEAKER_00") == nil)
    }

    // MARK: Filtering and search

    @Test
    func archiveRestoresEvictedDocumentsAndSearchesContentAndLabels() async throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try Self.writeTranscriptFixture(paths: paths, baseName: "older")
        let recent = try Self.writeTranscriptFixture(paths: paths, baseName: "latest")
        let repository = TranscriptNoteRepository(paths: paths)
        let reference = TranscriptNoteReference(documentID: old.id, baseName: "older", originalFilename: "older.m4a", paths: paths)
        _ = try repository.enrich(reference: reference, calendarContext: Self.calendarContext())
        _ = try repository.saveRecordingClassification(reference: reference, classification: .init(title: "Test", privacy: .work, kind: .meeting))
        _ = try repository.saveGenerated(reference: reference, markdown: "Publish Wednesday", language: .english, sourceFingerprint: "123")
        for id in 0..<53 {
            try "Old text \(id)".write(to: paths.transcripts.appendingPathComponent("legacy-\(id).txt"), atomically: true, encoding: .utf8)
        }
        let archive = TranscriptArchive(paths: paths)
        let result = try #require(await archive.load(recent: [recent]))
        #expect(result.count == 55)
        #expect(result.filter { $0.id == recent.id }.count == 1)
        #expect(TranscriptHistoryIndex.transcript(matchingBaseName: "older", paths: paths)?.id == old.id)
        for query in ["Original opening", "grace hopper", "wednesday", "speaker_01"] {
            #expect(TranscriptLibraryOrganizer.apply(result, query: query, filter: .withNotes,
                                                      privacy: .work, kind: .meeting, language: "en").map(\.id) == [old.id])
        }
        #expect(TranscriptLibraryOrganizer.apply(result, query: "old text 52", filter: .all).count == 1)
        #expect(TranscriptLibraryOrganizer.apply(result, query: "", filter: .all, since: .distantFuture).isEmpty)
        #expect(await archive.load(recent: [recent]) == nil)
        let edited = TranscriptDetailStore(transcript: old, paths: paths)
        try edited.updateSegment(id: 1, text: "Reindexed line")
        let refreshed = try #require(await archive.load(recent: [recent], force: true))
        #expect(TranscriptLibraryOrganizer.apply(refreshed, query: "reindexed", filter: .all).map(\.id) == [old.id])
    }

    @Test
    func citationsResolveOnlyToCurrentTranscriptLines() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try Self.writeTranscriptFixture(paths: paths, baseName: "source")
        let ref = TranscriptNoteReference(documentID: item.id, baseName: "source", originalFilename: item.originalFilename, paths: paths)
        let generated = GeneratedMeetingNotes(summary: "Launch", discussionPoints: [],
            decisions: [.init(decision: "Ship", rationale: "", timestamp: "0:02")],
            actionItems: [.init(action: "Publish", owner: "", deadline: "", timestamp: "9:59")],
            openQuestions: [], risksAndBlockers: [])
        let markdown = generated.markdown(language: .english, timestamps: ["0:00", "0:02"])
        #expect(!markdown.contains("9:59"))
        #expect(NoteCitation.linkify(markdown).contains("[0:02](whisperbar-source://time/0:02)"))
        _ = try TranscriptNoteRepository(paths: paths).saveGenerated(reference: ref, markdown: markdown, language: .english,
            sourceFingerprint: try #require(TranscriptFingerprint.make(from: ref.jsonURL)))
        let store = TranscriptDetailStore(transcript: item, paths: paths)
        #expect(store.citationsCurrent)
        let url = try #require(URL(string: "whisperbar-source://time/0:02"))
        #expect(NoteCitation.segment(for: url, in: store.segments)?.id == 1)
        #expect(NoteCitation.segment(for: url.appendingPathComponent("bad"), in: store.segments) == nil)
        try store.updateSegment(id: 1, text: "Updated line")
        #expect(!store.citationsCurrent)
    }

    @Test
    func filtersByQueryAcrossTitleFilenameAndNotes() {
        let transcripts = [
            Self.makeTranscript(id: "1", filename: "standup-monday.m4a", customTitle: "Sprint planning"),
            Self.makeTranscript(id: "2", filename: "retro.m4a", notes: "Discussed offline workflows"),
            Self.makeTranscript(id: "3", filename: "all-hands.m4a"),
        ]

        let byTitle = TranscriptLibraryOrganizer.apply(transcripts, query: "sprint", filter: .all)
        #expect(byTitle.map(\.id) == ["1"])

        let byFilename = TranscriptLibraryOrganizer.apply(transcripts, query: "standup", filter: .all)
        #expect(byFilename.map(\.id) == ["1"])

        let byNotes = TranscriptLibraryOrganizer.apply(transcripts, query: "offline", filter: .all)
        #expect(byNotes.map(\.id) == ["2"])

        let noMatch = TranscriptLibraryOrganizer.apply(transcripts, query: "quarterly", filter: .all)
        #expect(noMatch.isEmpty)
    }

    @Test
    func filterChipsNarrowByPhaseNotesAndFailure() {
        let transcripts = [
            Self.makeTranscript(id: "final", filename: "a.m4a"),
            Self.makeTranscript(id: "draft", filename: "b.m4a", phase: .draft),
            Self.makeTranscript(id: "noted", filename: "c.m4a", notes: "Follow up with Sam"),
            Self.makeTranscript(id: "failed", filename: "d.m4a", success: false),
        ]

        #expect(TranscriptLibraryOrganizer.apply(transcripts, query: "", filter: .all).count == 4)
        #expect(
            TranscriptLibraryOrganizer.apply(transcripts, query: "", filter: .drafts)
                .map(\.id) == ["draft"]
        )
        #expect(
            TranscriptLibraryOrganizer.apply(transcripts, query: "", filter: .withNotes)
                .map(\.id) == ["noted"]
        )
        #expect(
            TranscriptLibraryOrganizer.apply(transcripts, query: "", filter: .failed)
                .map(\.id) == ["failed"]
        )
    }

    // MARK: Date sections

    @Test
    func groupsTranscriptsIntoRelativeDateSections() throws {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(ISO8601DateFormatter().date(from: "2026-07-16T12:00:00Z"))

        let transcripts = [
            Self.makeTranscript(id: "today", filename: "a.m4a", completedAt: "2026-07-16T08:00:00Z"),
            Self.makeTranscript(id: "yesterday", filename: "b.m4a", completedAt: "2026-07-15T08:00:00Z"),
            Self.makeTranscript(id: "week", filename: "c.m4a", completedAt: "2026-07-13T08:00:00Z"),
            Self.makeTranscript(id: "month", filename: "d.m4a", completedAt: "2026-07-01T08:00:00Z"),
            Self.makeTranscript(id: "may", filename: "e.m4a", completedAt: "2026-05-15T08:00:00Z"),
            Self.makeTranscript(id: "lastYear", filename: "f.m4a", completedAt: "2025-12-30T08:00:00Z"),
        ]

        let sections = TranscriptLibraryOrganizer.sections(
            from: transcripts,
            now: now,
            calendar: calendar
        )

        let monthFormatter = DateFormatter()
        monthFormatter.calendar = calendar
        monthFormatter.timeZone = calendar.timeZone
        monthFormatter.dateFormat = "MMMM"
        let mayTitle = monthFormatter.string(
            from: try #require(transcripts[4].completedDate)
        )
        monthFormatter.dateFormat = "MMMM yyyy"
        let decemberTitle = monthFormatter.string(
            from: try #require(transcripts[5].completedDate)
        )

        #expect(sections.map(\.title) == [
            "Today", "Yesterday", "This Week", "This Month", mayTitle, decemberTitle,
        ])
        #expect(sections.map { $0.transcripts.map(\.id) } == [
            ["today"], ["yesterday"], ["week"], ["month"], ["may"], ["lastYear"],
        ])
    }

    @Test
    func summarizesCountAndTotalDuration() {
        let transcripts = [
            Self.makeTranscript(id: "1", filename: "a.m4a", durationSeconds: 3700),
            Self.makeTranscript(id: "2", filename: "b.m4a", durationSeconds: 500),
        ]
        #expect(
            TranscriptLibraryOrganizer.summary(of: transcripts)
                == "2 transcripts · 1h 10m recorded"
        )
        #expect(
            TranscriptLibraryOrganizer.summary(of: [transcripts[1]])
                == "1 transcript · 8m recorded"
        )
    }

    // MARK: Segment editing

    @Test
    func editsSegmentTextAndRegeneratesEveryFormat() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = try Self.writeTranscriptFixture(paths: paths, baseName: "weekly-sync")

        let store = TranscriptDetailStore(transcript: transcript, paths: paths)
        #expect(store.canEditSegments)
        #expect(store.segments.count == 2)

        try store.updateSegment(id: 0, text: "  Hello there, everyone.  ")
        #expect(store.segments[0].text == "Hello there, everyone.")
        #expect(store.segments[0].speaker == "SPEAKER_00")

        let jsonURL = paths.transcripts.appendingPathComponent("formats/weekly-sync.json")
        let json = try String(contentsOf: jsonURL, encoding: .utf8)
        #expect(json.contains("Hello there, everyone."))
        #expect(!json.contains("Original opening line"))

        let txt = try String(
            contentsOf: paths.transcripts.appendingPathComponent("weekly-sync.txt"),
            encoding: .utf8
        )
        #expect(txt.contains("[SPEAKER_00] Hello there, everyone."))
        #expect(txt.contains("[SPEAKER_01] Second line stays"))

        let srt = try String(
            contentsOf: paths.transcripts.appendingPathComponent("formats/weekly-sync.srt"),
            encoding: .utf8
        )
        #expect(srt.contains("Hello there, everyone."))
    }

    @Test
    func editsTranscriptsThatHaveNoSpeakerLabels() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = try Self.writeTranscriptFixture(
            paths: paths,
            baseName: "voice-memo",
            includeSpeakers: false
        )

        let store = TranscriptDetailStore(transcript: transcript, paths: paths)
        #expect(store.canEditSegments)
        #expect(store.orderedSpeakers.isEmpty)

        try store.updateSegment(id: 1, text: "A corrected second line")
        #expect(store.segments[1].text == "A corrected second line")

        let txt = try String(
            contentsOf: paths.transcripts.appendingPathComponent("voice-memo.txt"),
            encoding: .utf8
        )
        #expect(txt.contains("A corrected second line"))
        #expect(!txt.contains("[SPEAKER"))
    }

    @Test
    func rejectsEmptyEditsAndUnknownSegments() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = try Self.writeTranscriptFixture(paths: paths, baseName: "guarded")
        let store = TranscriptDetailStore(transcript: transcript, paths: paths)

        #expect(throws: TranscriptEditError.self) {
            try store.updateSegment(id: 0, text: "   ")
        }
        #expect(throws: TranscriptEditError.self) {
            try store.updateSegment(id: 99, text: "Valid text")
        }
        #expect(store.segments[0].text == "Original opening line")
    }

    @Test
    func disablesEditingForLiveDrafts() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = try Self.writeTranscriptFixture(
            paths: paths,
            baseName: "in-progress",
            phase: .draft
        )

        let store = TranscriptDetailStore(transcript: transcript, paths: paths)
        #expect(store.isDraft)
        #expect(!store.canEditSegments)
    }

    // MARK: Markdown copy

    @Test
    func rendersMarkdownLinesForEveryOptionCombination() {
        let render = { (options: TranscriptMarkdownOptions) in
            TranscriptMarkdown.line(
                timestamp: "0:12",
                speaker: "Jimmy",
                text: "Hello everyone",
                options: options
            )
        }

        #expect(render(.default) == "**Jimmy:** Hello everyone")
        #expect(
            render(.init(includeTimestamps: true, includeSpeakers: true))
                == "**0:12 — Jimmy:** Hello everyone"
        )
        #expect(
            render(.init(includeTimestamps: true, includeSpeakers: false))
                == "**0:12** Hello everyone"
        )
        #expect(
            render(.init(includeTimestamps: false, includeSpeakers: false))
                == "Hello everyone"
        )

        let speakerless = TranscriptMarkdown.line(
            timestamp: "0:12",
            speaker: nil,
            text: "Hello everyone",
            options: .default
        )
        #expect(speakerless == "Hello everyone")
    }

    @Test
    func combinedMarkdownOmitsTimestampsByDefault() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = try Self.writeTranscriptFixture(paths: paths, baseName: "markdown")
        let store = TranscriptDetailStore(transcript: transcript, paths: paths)

        let markdown = store.combinedMarkdown()
        #expect(markdown.contains("**SPEAKER_00:** Original opening line"))
        #expect(!markdown.contains("**0:00"))

        let bare = store.combinedMarkdown(
            options: .init(includeTimestamps: false, includeSpeakers: false)
        )
        #expect(bare.contains("\nOriginal opening line"))
        #expect(!bare.contains("SPEAKER_00"))

        let full = store.combinedMarkdown(
            options: .init(includeTimestamps: true, includeSpeakers: true)
        )
        #expect(full.contains("**0:00 — SPEAKER_00:** Original opening line"))
    }

    @Test
    func combinedMarkdownIncludesTheCalendarMeetingSection() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = try Self.writeTranscriptFixture(paths: paths, baseName: "planning")

        let repository = TranscriptNoteRepository(paths: paths)
        let artifacts = try TranscriptArtifacts.resolve(
            startingAt: URL(fileURLWithPath: transcript.transcriptPath)
        )
        let reference = TranscriptNoteReference(transcript: transcript, artifacts: artifacts)
        try repository.prepare(reference: reference)
        try repository.enrich(reference: reference, calendarContext: Self.calendarContext())

        let store = TranscriptDetailStore(transcript: transcript, paths: paths)
        let markdown = store.combinedMarkdown()

        #expect(markdown.contains("## Meeting"))
        #expect(markdown.contains("**Calendar:** Work"))
        #expect(markdown.contains("**Join:** https://meet.example.com/planning"))
        #expect(markdown.contains("**Organizer:** Ada Lovelace"))
        #expect(markdown.contains("**Invitees:** Grace Hopper"))
        #expect(markdown.contains("**SPEAKER_00:** Original opening line"))
    }

    @Test
    func exposesTheCalendarContextStoredWithTheNote() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = try Self.writeTranscriptFixture(paths: paths, baseName: "invited")

        let repository = TranscriptNoteRepository(paths: paths)
        let artifacts = try TranscriptArtifacts.resolve(
            startingAt: URL(fileURLWithPath: transcript.transcriptPath)
        )
        let reference = TranscriptNoteReference(transcript: transcript, artifacts: artifacts)
        try repository.prepare(reference: reference)
        try repository.enrich(reference: reference, calendarContext: Self.calendarContext())

        let store = TranscriptDetailStore(transcript: transcript, paths: paths)
        #expect(store.calendarContext?.calendarName == "Work")
        #expect(store.calendarContext?.inviteeCount == 1)
        #expect(store.noteMarkdownURL == repository.markdownURL(baseName: "invited"))
    }

    // MARK: Deep links

    @Test
    func findsHistoryTranscriptsByTranscriptFileURL() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = try Self.writeTranscriptFixture(paths: paths, baseName: "deep-link")
        try Self.writeHistory([transcript], paths: paths)

        let textURL = URL(fileURLWithPath: transcript.transcriptPath)
        #expect(TranscriptHistoryIndex.transcript(matching: textURL, paths: paths)?.id == "deep-link")

        let jsonURL = paths.transcripts.appendingPathComponent("formats/deep-link.json")
        #expect(TranscriptHistoryIndex.transcript(matching: jsonURL, paths: paths)?.id == "deep-link")

        let unknown = paths.transcripts.appendingPathComponent("not-recorded.txt")
        #expect(TranscriptHistoryIndex.transcript(matching: unknown, paths: paths) == nil)
    }

    @Test
    func focusingASelectionClearsFiltersThroughARequestCounter() {
        let selection = TranscriptLibrarySelection()
        #expect(selection.focusRequests == 0)

        selection.focus(transcriptID: "abc")
        #expect(selection.selectedID == "abc")
        #expect(selection.focusRequests == 1)

        selection.focus(transcriptID: "abc")
        #expect(selection.focusRequests == 2)
    }

    // MARK: Helpers

    private static func calendarContext() -> CalendarMeetingContext {
        CalendarMeetingContext(
            eventIdentifier: "event-1",
            title: "Planning",
            startDate: Date(timeIntervalSince1970: 1_800_000_000),
            endDate: Date(timeIntervalSince1970: 1_800_003_600),
            calendarName: "Work",
            accountName: "owner@example.com",
            providerName: "Google Calendar",
            organizer: CalendarParticipant(
                name: "Ada Lovelace",
                email: "ada@example.com",
                status: "Accepted",
                role: "Chair",
                isCurrentUser: false
            ),
            participants: [
                CalendarParticipant(
                    name: "Grace Hopper",
                    email: "grace@example.com",
                    status: "Accepted",
                    role: "Required",
                    isCurrentUser: false
                ),
                CalendarParticipant(
                    name: "Me",
                    email: "me@example.com",
                    status: "Accepted",
                    role: "Required",
                    isCurrentUser: true
                ),
            ],
            meetingURL: URL(string: "https://meet.example.com/planning"),
            location: nil
        )
    }

    private static func writeHistory(_ transcripts: [Transcript], paths: AppPaths) throws {
        try FileManager.default.createDirectory(
            at: paths.stateDirectory,
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(["transcripts": transcripts])
        try data.write(to: paths.historyFile, options: .atomic)
    }

    private static func makeTranscript(
        id: String,
        filename: String,
        completedAt: String = "2026-07-16T08:00:00Z",
        durationSeconds: Double = 60,
        speakerCount: Int = 0,
        success: Bool = true,
        phase: TranscriptPhase = .final,
        customTitle: String? = nil,
        notes: String = ""
    ) -> Transcript {
        Transcript(
            id: id,
            originalFilename: filename,
            transcriptPath: "/tmp/\(filename).txt",
            completedAt: completedAt,
            durationSeconds: durationSeconds,
            language: "en",
            speakerCount: speakerCount,
            success: success,
            error: nil,
            transcriptPhase: phase,
            customTitle: customTitle,
            manualNotes: notes
        )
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

    private static func writeTranscriptFixture(
        paths: AppPaths,
        baseName: String,
        includeSpeakers: Bool = true,
        phase: TranscriptPhase = .final
    ) throws -> Transcript {
        let formatsDirectory = paths.transcripts.appendingPathComponent("formats", isDirectory: true)
        try FileManager.default.createDirectory(
            at: formatsDirectory,
            withIntermediateDirectories: true
        )

        let speaker0 = includeSpeakers ? "\"speaker\": \"SPEAKER_00\"," : ""
        let speaker1 = includeSpeakers ? "\"speaker\": \"SPEAKER_01\"," : ""
        let json = """
        {
          "language": "en",
          "modelName": "openai_whisper-base",
          "audioDuration": 4,
          "processingTime": 1,
          "transcriptPhase": "\(phase.rawValue)",
          "segments": [
            {"start": 0, "end": 2, \(speaker0) "text": "Original opening line"},
            {"start": 2, "end": 4, \(speaker1) "text": "Second line stays"}
          ]
        }
        """
        try json.write(
            to: formatsDirectory.appendingPathComponent("\(baseName).json"),
            atomically: true,
            encoding: .utf8
        )

        let prefix0 = includeSpeakers ? "[SPEAKER_00] " : ""
        let prefix1 = includeSpeakers ? "[SPEAKER_01] " : ""
        try "\(prefix0)Original opening line\n\(prefix1)Second line stays\n".write(
            to: paths.transcripts.appendingPathComponent("\(baseName).txt"),
            atomically: true,
            encoding: .utf8
        )
        try "1\n00:00:00,000 --> 00:00:02,000\n\(prefix0)Original opening line\n\n".write(
            to: formatsDirectory.appendingPathComponent("\(baseName).srt"),
            atomically: true,
            encoding: .utf8
        )

        return Transcript(
            id: baseName,
            originalFilename: "\(baseName).m4a",
            transcriptPath: paths.transcripts.appendingPathComponent("\(baseName).txt").path,
            completedAt: "2026-07-16T08:00:00Z",
            durationSeconds: 4,
            language: "en",
            speakerCount: includeSpeakers ? 2 : 0,
            success: true,
            error: nil,
            transcriptPhase: phase
        )
    }
}
