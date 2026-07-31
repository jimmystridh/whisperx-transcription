import Foundation
import Testing

@testable import WhisperBar

@Suite(.serialized)
struct GoogleDocsExportTests {
    @Test
    func recipientsDeduplicateAndExcludePeopleWhoShouldNotBeSharedAutomatically() {
        let organizer = Self.participant(
            name: "Organizer",
            email: "OWNER@EXAMPLE.COM",
            status: "Accepted",
            role: "Chair"
        )
        let context = Self.context(
            organizer: organizer,
            participants: [
                organizer,
                Self.participant(name: "Organizer identity", email: "owner@example.com", isCurrentUser: false),
                Self.participant(name: "Current alias", email: "ME@example.com"),
                Self.participant(name: "Current user", email: "me@example.com", isCurrentUser: true),
                Self.participant(name: "Accepted", email: "accepted@example.com"),
                Self.participant(name: "Declined", email: "declined@example.com", status: "Declined"),
                Self.participant(name: "Room", email: "room@example.com", role: "Non-participant"),
                Self.participant(name: "No email", email: nil),
            ]
        )

        let recipients = GoogleDocsRecipient.meetingRecipients(from: context)
        #expect(recipients.map(\.email) == [
            "owner@example.com",
            "accepted@example.com",
            "declined@example.com",
            "room@example.com",
        ])
        #expect(recipients.filter(\.canShare).map(\.email) == [
            "owner@example.com",
            "accepted@example.com",
        ])
    }

    @MainActor
    @Test
    func sharingModesResolveToNoneAllOrSelectedRecipients() async throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let service = StaticGoogleDocsService(accounts: [GoogleDocsAccount(email: "owner@example.com")])
        let source = Self.source(
            paths: paths,
            context: Self.context(participants: [
                Self.participant(name: "One", email: "one@example.com"),
                Self.participant(name: "Two", email: "two@example.com"),
                Self.participant(name: "Declined", email: "no@example.com", status: "Declined"),
            ])
        )
        let store = GoogleDocsExportStore(
            source: source,
            paths: paths,
            service: service,
            defaults: defaults
        )
        await store.loadAccounts()

        #expect(store.selectedRecipientEmails(
            sharingMode: .none,
            selectedRecipientIDs: []
        ).isEmpty)
        #expect(store.selectedRecipientEmails(
            sharingMode: .everyone,
            selectedRecipientIDs: []
        ) == ["one@example.com", "two@example.com"])
        #expect(store.selectedRecipientEmails(
            sharingMode: .selected,
            selectedRecipientIDs: ["two@example.com"]
        ) == ["two@example.com"])
    }

    @MainActor
    @Test
    func matchingCalendarIdentitySelectsTheCorrectGoogleAccount() async throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        defaults.set("personal@example.com", forKey: "googleDocsPreferredAccount")
        let service = StaticGoogleDocsService(accounts: [
            GoogleDocsAccount(email: "personal@example.com"),
            GoogleDocsAccount(email: "work@example.com"),
        ])
        let source = Self.source(
            paths: paths,
            context: Self.context(participants: [
                Self.participant(
                    name: "Current user",
                    email: "work@example.com",
                    isCurrentUser: true
                ),
            ])
        )
        let store = GoogleDocsExportStore(
            source: source,
            paths: paths,
            service: service,
            defaults: defaults
        )

        await store.loadAccounts()

        #expect(store.selectedAccountEmail == "work@example.com")
    }

    @Test
    func standaloneMarkdownIsLocalizedAndPromotesGeneratedHeadings() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = GoogleDocsExportSource(
            reference: Self.reference(paths: paths),
            title: "Plan *Q3*",
            generatedNotes: """
            ### Sammanfattning

            Vi levererar på fredag.

            ### Åtgärder

            | Åtgärd | Ansvarig | Deadline |
            | --- | --- | --- |
            | Skicka plan | Anna | Fredag |
            """,
            language: .swedish,
            generatedAt: nil,
            calendarContext: Self.context(
                organizer: Self.participant(name: "Anna", email: "anna@example.com")
            ),
            previousExport: nil
        )

        let markdown = GoogleDocsMarkdownBuilder.markdown(for: source)
        #expect(markdown.hasPrefix("# Plan \\*Q3\\*\n"))
        #expect(markdown.contains("## Mötesdetaljer"))
        #expect(markdown.contains("**Organisatör:** Anna"))
        #expect(markdown.contains("## Sammanfattning"))
        #expect(markdown.contains("## Åtgärder"))
        #expect(!markdown.contains("### Sammanfattning"))
        #expect(!markdown.contains("Transcript"))
    }

    @Test
    func accountDiscoveryReturnsOnlyValidDocsAndDriveAccounts() async throws {
        let runner = QueueGoogleDocsRunner(responses: [
            .success("""
            {
              "accounts": [
                {"email":"work@example.com","services":["docs","drive"],"valid":true},
                {"email":"invalid@example.com","services":["docs","drive"],"valid":false},
                {"email":"docs-only@example.com","services":["docs"],"valid":true}
              ]
            }
            """),
        ])
        let service = GogGoogleDocsService(runner: runner)

        let accounts = try await service.availableAccounts()

        #expect(accounts == [GoogleDocsAccount(email: "work@example.com")])
        let calls = await runner.recordedArguments()
        #expect(calls.count == 1)
        #expect(calls[0].contains("auth.list"))
        #expect(calls[0].suffix(3) == ["auth", "list", "--check"])
    }

    @Test
    func exportImportsMarkdownAndSharesSequentiallyWithExactCommandScopes() async throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        let runner = QueueGoogleDocsRunner(responses: [
            .success("""
            {"document":{"documentId":"doc-123","webViewLink":"https://docs.google.com/document/d/doc-123/edit"}}
            """),
            .success("{}"),
            .success("{}"),
        ])
        let service = GogGoogleDocsService(
            runner: runner,
            temporaryDirectory: root,
            now: { createdAt }
        )
        let request = GoogleDocsExportRequest(
            source: Self.source(paths: paths),
            account: GoogleDocsAccount(email: "owner@example.com"),
            recipientEmails: ["ONE@example.com", "one@example.com", "two@example.com"]
        )

        let result = try await service.export(request)

        #expect(result.documentID == "doc-123")
        #expect(result.accountEmail == "owner@example.com")
        #expect(result.sharedWith == ["one@example.com", "two@example.com"])
        #expect(result.shareFailures.isEmpty)
        #expect(result.createdAt == createdAt)

        let calls = await runner.recordedArguments()
        #expect(calls.count == 3)
        #expect(calls[0].contains("docs.create"))
        #expect(calls[1].contains("drive.share"))
        #expect(calls[1].contains("one@example.com"))
        #expect(calls[2].contains("two@example.com"))
        #expect(calls.allSatisfy { $0.contains("--no-input") })
        #expect(await runner.importedMarkdown()?.contains("## Summary") == true)
        #expect(await runner.importedFilePermissions() == 0o600)
        let importedPath = try #require(calls[0].value(after: "--file"))
        #expect(!FileManager.default.fileExists(atPath: importedPath))
    }

    @Test
    func oneFailedShareDoesNotLoseTheCreatedDocumentOrOtherRecipients() async throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = QueueGoogleDocsRunner(responses: [
            .success("{\"documentId\":\"doc-partial\"}"),
            .failure("First recipient is outside the sharing policy"),
            .success("{}"),
        ])
        let service = GogGoogleDocsService(runner: runner, temporaryDirectory: root)

        let result = try await service.export(GoogleDocsExportRequest(
            source: Self.source(paths: paths),
            account: GoogleDocsAccount(email: "owner@example.com"),
            recipientEmails: ["blocked@example.com", "allowed@example.com"]
        ))

        #expect(result.documentURL.absoluteString == "https://docs.google.com/document/d/doc-partial/edit")
        #expect(result.sharedWith == ["allowed@example.com"])
        #expect(result.shareFailures.map(\.email) == ["blocked@example.com"])
        #expect(result.shareFailures[0].message.contains("sharing policy"))
    }

    @Test
    func repositoryPersistsExportHistoryWithoutOverwritingNotes() throws {
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let reference = Self.reference(paths: paths)
        let repository = TranscriptNoteRepository(paths: paths)
        try repository.save(reference: reference, title: "Planning", notes: "Private follow-up")
        let result = GoogleDocsExportResult(
            documentID: "doc-1",
            documentURL: try #require(URL(string: "https://docs.google.com/document/d/doc-1/edit")),
            accountEmail: "owner@example.com",
            sharedWith: ["one@example.com"],
            shareFailures: [],
            createdAt: Date(timeIntervalSince1970: 1_800_000_000)
        )

        let saved = try repository.saveGoogleDocsExport(
            reference: reference,
            record: GoogleDocsExportRecord(result: result)
        )

        #expect(saved.notes == "Private follow-up")
        #expect(saved.googleDocsExports?.last?.documentID == "doc-1")
        let markdown = try String(
            contentsOf: repository.markdownURL(baseName: reference.baseName),
            encoding: .utf8
        )
        #expect(markdown.contains("[Open Google Docs version](https://docs.google.com/document/d/doc-1/edit)"))
        #expect(markdown.contains("Private follow-up"))
    }

    @Test
    func locatorChecksOverrideBeforeStandardInstallLocations() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("gog")
        try "#!/bin/sh\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executable.path
        )

        let located = GogExecutableLocator.locate(
            environment: ["WHISPERBAR_GOG_PATH": executable.path, "PATH": ""],
            fileManager: .default
        )
        #expect(located == executable.standardizedFileURL)
    }

    @Test
    func liveGoogleDocsRoundTripWhenEnabled() async throws {
        guard let accountEmail = ProcessInfo.processInfo.environment[
            "WHISPERBAR_GOOGLE_DOCS_TEST_ACCOUNT"
        ] else {
            return
        }
        let (root, paths) = try Self.temporaryPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = GogProcessRunner()
        let service = GogGoogleDocsService(runner: runner, temporaryDirectory: root)
        let marker = "WhisperBar Google Docs integration \(UUID().uuidString)"
        let source = GoogleDocsExportSource(
            reference: Self.reference(paths: paths),
            title: "WhisperBar temporary integration test",
            generatedNotes: """
            ### Summary

            \(marker)

            ### Action items

            | Action | Owner | Deadline |
            | --- | --- | --- |
            | Verify formatting | WhisperBar | Today |
            """,
            language: .english,
            generatedAt: nil,
            calendarContext: nil,
            previousExport: nil
        )

        let result = try await service.export(GoogleDocsExportRequest(
            source: source,
            account: GoogleDocsAccount(email: accountEmail),
            recipientEmails: []
        ))

        do {
            let document = try await runner.run(arguments: [
                "--account", accountEmail,
                "--enable-commands-exact", "docs.cat",
                "--json",
                "--no-input",
                "docs", "cat", result.documentID,
            ])
            #expect(String(decoding: document, as: UTF8.self).contains(marker))
            let rawDocument = try await runner.run(arguments: [
                "--account", accountEmail,
                "--enable-commands-exact", "docs.raw",
                "--json",
                "--no-input",
                "docs", "raw", result.documentID,
            ])
            let rawJSON = String(decoding: rawDocument, as: UTF8.self)
            #expect(rawJSON.contains("HEADING_2"))
            #expect(rawJSON.contains("\"table\""))
            try await Self.trashLiveDocument(
                result.documentID,
                accountEmail: accountEmail,
                runner: runner
            )
        } catch {
            try? await Self.trashLiveDocument(
                result.documentID,
                accountEmail: accountEmail,
                runner: runner
            )
            throw error
        }
    }

    private static func source(
        paths: AppPaths,
        context: CalendarMeetingContext? = nil
    ) -> GoogleDocsExportSource {
        GoogleDocsExportSource(
            reference: self.reference(paths: paths),
            title: "Release planning",
            generatedNotes: "### Summary\n\nShip on Friday.",
            language: .english,
            generatedAt: nil,
            calendarContext: context,
            previousExport: nil
        )
    }

    private static func reference(paths: AppPaths) -> TranscriptNoteReference {
        TranscriptNoteReference(
            documentID: "google-docs-test",
            baseName: "Google Docs test",
            originalFilename: "meeting.m4a",
            paths: paths
        )
    }

    private static func context(
        organizer: CalendarParticipant? = nil,
        participants: [CalendarParticipant] = []
    ) -> CalendarMeetingContext {
        CalendarMeetingContext(
            eventIdentifier: "event-1",
            title: "Planning",
            startDate: Date(timeIntervalSince1970: 1_800_000_000),
            endDate: Date(timeIntervalSince1970: 1_800_003_600),
            calendarName: "Work",
            accountName: "owner@example.com",
            providerName: "Google Calendar",
            organizer: organizer,
            participants: participants,
            meetingURL: nil,
            location: nil
        )
    }

    private static func participant(
        name: String,
        email: String?,
        status: String = "Accepted",
        role: String = "Required",
        isCurrentUser: Bool = false
    ) -> CalendarParticipant {
        CalendarParticipant(
            name: name,
            email: email,
            status: status,
            role: role,
            isCurrentUser: isCurrentUser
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

    private static func trashLiveDocument(
        _ documentID: String,
        accountEmail: String,
        runner: GogProcessRunner
    ) async throws {
        _ = try await runner.run(arguments: [
            "--account", accountEmail,
            "--enable-commands-exact", "drive.delete",
            "--json",
            "--no-input",
            "--force",
            "drive", "delete", documentID,
        ])
    }
}

private actor QueueGoogleDocsRunner: GoogleDocsCommandRunning {
    enum Response: Sendable {
        case success(String)
        case failure(String)
    }

    private var responses: [Response]
    private var arguments: [[String]] = []
    private var markdown: String?
    private var filePermissions: Int?

    init(responses: [Response]) {
        self.responses = responses
    }

    func run(arguments: [String]) async throws -> Data {
        self.arguments.append(arguments)
        if let path = arguments.value(after: "--file") {
            self.markdown = try? String(contentsOfFile: path, encoding: .utf8)
            if let attributes = try? FileManager.default.attributesOfItem(atPath: path),
               let permissions = attributes[.posixPermissions] as? NSNumber
            {
                self.filePermissions = permissions.intValue
            }
        }
        guard !self.responses.isEmpty else {
            throw StubGoogleDocsError(message: "No stub response remains")
        }
        switch self.responses.removeFirst() {
        case let .success(json):
            return Data(json.utf8)
        case let .failure(message):
            throw StubGoogleDocsError(message: message)
        }
    }

    func recordedArguments() -> [[String]] { self.arguments }

    func importedMarkdown() -> String? { self.markdown }

    func importedFilePermissions() -> Int? { self.filePermissions }
}

private struct StaticGoogleDocsService: GoogleDocsExporting {
    let accounts: [GoogleDocsAccount]

    func availableAccounts() async throws -> [GoogleDocsAccount] { self.accounts }

    func connect(email _: String) async throws {}

    func export(_: GoogleDocsExportRequest) async throws -> GoogleDocsExportResult {
        throw StubGoogleDocsError(message: "Export is not expected")
    }
}

private struct StubGoogleDocsError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { self.message }
}

private extension Array where Element == String {
    func value(after flag: String) -> String? {
        guard let index = self.firstIndex(of: flag), index + 1 < self.count else { return nil }
        return self[index + 1]
    }
}
