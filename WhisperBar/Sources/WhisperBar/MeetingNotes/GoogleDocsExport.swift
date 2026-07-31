import Foundation

struct GoogleDocsAccount: Codable, Equatable, Hashable, Identifiable, Sendable {
    let email: String

    var id: String { self.email.lowercased() }
}

struct GoogleDocsRecipient: Equatable, Hashable, Identifiable, Sendable {
    let name: String
    let email: String
    let status: String
    let role: String
    let canShare: Bool

    var id: String { self.email.lowercased() }

    var displayName: String {
        let name = self.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? self.email : name
    }

    static func meetingRecipients(from context: CalendarMeetingContext?) -> [GoogleDocsRecipient] {
        guard let context else { return [] }
        var participants = context.participants
        if let organizer = context.organizer {
            participants.insert(organizer, at: 0)
        }
        let currentUserEmails = Set(
            participants
                .filter(\.isCurrentUser)
                .compactMap { $0.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )

        var seen = Set<String>()
        return participants.compactMap { participant in
            guard !participant.isCurrentUser,
                  let rawEmail = participant.email?.trimmingCharacters(in: .whitespacesAndNewlines),
                  Self.isEmail(rawEmail)
            else {
                return nil
            }
            let email = rawEmail.lowercased()
            guard !currentUserEmails.contains(email), seen.insert(email).inserted else { return nil }
            let canShare = participant.status.caseInsensitiveCompare("Declined") != .orderedSame
                && participant.role.caseInsensitiveCompare("Non-participant") != .orderedSame
            return GoogleDocsRecipient(
                name: participant.name,
                email: email,
                status: participant.status,
                role: participant.role,
                canShare: canShare
            )
        }
    }

    private static func isEmail(_ value: String) -> Bool {
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2
            && !parts[0].isEmpty
            && parts[1].contains(".")
            && !value.contains(where: \.isWhitespace)
    }
}

enum GoogleDocsSharingMode: String, CaseIterable, Identifiable, Sendable {
    case none
    case everyone
    case selected

    var id: String { self.rawValue }

    var displayName: String {
        switch self {
        case .none: "No one"
        case .everyone: "Everyone"
        case .selected: "Choose people"
        }
    }
}

struct GoogleDocsExportSource: Equatable, Sendable {
    let reference: TranscriptNoteReference
    let title: String
    let generatedNotes: String
    let language: MeetingNotesLanguage?
    let generatedAt: Date?
    let calendarContext: CalendarMeetingContext?
    let previousExport: GoogleDocsExportRecord?

    var recipients: [GoogleDocsRecipient] {
        GoogleDocsRecipient.meetingRecipients(from: self.calendarContext)
    }

    var documentTitle: String {
        let title = self.title.components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? self.reference.baseName : title
    }
}

struct GoogleDocsExportRequest: Equatable, Sendable {
    let source: GoogleDocsExportSource
    let account: GoogleDocsAccount
    let recipientEmails: [String]
}

struct GoogleDocsShareFailure: Codable, Equatable, Sendable {
    let email: String
    let message: String
}

struct GoogleDocsExportResult: Equatable, Sendable {
    let documentID: String
    let documentURL: URL
    let accountEmail: String
    let sharedWith: [String]
    let shareFailures: [GoogleDocsShareFailure]
    let createdAt: Date
}

struct GoogleDocsExportRecord: Codable, Equatable, Sendable {
    let documentID: String
    let documentURL: URL
    let accountEmail: String
    let sharedWith: [String]
    let shareFailures: [GoogleDocsShareFailure]
    let createdAt: Date

    init(result: GoogleDocsExportResult) {
        self.documentID = result.documentID
        self.documentURL = result.documentURL
        self.accountEmail = result.accountEmail
        self.sharedWith = result.sharedWith
        self.shareFailures = result.shareFailures
        self.createdAt = result.createdAt
    }
}

enum GoogleDocsMarkdownBuilder {
    static func markdown(for source: GoogleDocsExportSource) -> String {
        let language = source.language ?? .english
        var sections = ["# \(self.inlineText(source.documentTitle))"]

        if let context = source.calendarContext {
            var details = ["## \(language.googleDocsMeetingHeading)"]
            details.append(
                "- **\(language.googleDocsWhenLabel):** "
                    + context.startDate.formatted(date: .long, time: .shortened)
                    + "–"
                    + context.endDate.formatted(date: .omitted, time: .shortened)
            )
            if let organizer = context.organizer {
                details.append(
                    "- **\(language.googleDocsOrganizerLabel):** \(self.inlineText(organizer.displayName))"
                )
            }
            sections.append(details.joined(separator: "\n"))
        }

        let generatedNotes = MeetingNotesMarkdown.standalone(source.generatedNotes)
        if !generatedNotes.isEmpty {
            sections.append(generatedNotes)
        }

        return sections.joined(separator: "\n\n") + "\n"
    }

    private static func inlineText(_ value: String) -> String {
        value.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "*", with: "\\*")
            .replacingOccurrences(of: "_", with: "\\_")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }
}

protocol GoogleDocsExporting: Sendable {
    func availableAccounts() async throws -> [GoogleDocsAccount]
    func connect(email: String) async throws
    func export(_ request: GoogleDocsExportRequest) async throws -> GoogleDocsExportResult
}

protocol GoogleDocsCommandRunning: Sendable {
    func run(arguments: [String]) async throws -> Data
}

struct GogGoogleDocsService: GoogleDocsExporting {
    private let runner: any GoogleDocsCommandRunning
    private let temporaryDirectory: URL
    private let now: @Sendable () -> Date

    init(
        runner: any GoogleDocsCommandRunning,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.runner = runner
        self.temporaryDirectory = temporaryDirectory
        self.now = now
    }

    static func live() -> GogGoogleDocsService {
        GogGoogleDocsService(runner: GogProcessRunner())
    }

    func availableAccounts() async throws -> [GoogleDocsAccount] {
        let data = try await self.runner.run(arguments: [
            "--enable-commands-exact", "auth.list",
            "--json",
            "--no-input",
            "auth", "list", "--check",
        ])
        let response = try JSONDecoder().decode(GogAuthListResponse.self, from: data)
        return response.accounts
            .filter { account in
                account.valid
                    && account.services.contains("docs")
                    && account.services.contains("drive")
            }
            .map { GoogleDocsAccount(email: $0.email) }
            .uniqued(by: \.id)
            .sorted { $0.email.localizedCaseInsensitiveCompare($1.email) == .orderedAscending }
    }

    func connect(email: String) async throws {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard email.contains("@") else { throw GoogleDocsExportError.invalidAccountEmail }
        _ = try await self.runner.run(arguments: [
            "--enable-commands-exact", "auth.add",
            "--no-input",
            "auth", "add", email,
            "--services", "docs,drive",
            "--drive-scope", "file",
            "--force-consent",
            "--timeout", "5m",
        ])
    }

    func export(_ request: GoogleDocsExportRequest) async throws -> GoogleDocsExportResult {
        let markdown = GoogleDocsMarkdownBuilder.markdown(for: request.source)
        guard !request.source.generatedNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GoogleDocsExportError.generatedNotesRequired
        }

        let temporaryURL = self.temporaryDirectory
            .appendingPathComponent("WhisperBar-Google-Docs-\(UUID().uuidString).md")
        guard FileManager.default.createFile(
            atPath: temporaryURL.path,
            contents: Data(markdown.utf8),
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw GoogleDocsExportError.temporaryFileFailed
        }
        defer { try? FileManager.default.removeItem(at: temporaryURL) }

        let createData = try await self.runner.run(arguments: self.scopedArguments(
            account: request.account.email,
            command: "docs.create",
            arguments: [
                "docs", "create", request.source.documentTitle,
                "--file", temporaryURL.path,
                "--pageless",
            ]
        ))
        let created = try Self.createdDocument(from: createData)

        var sharedWith: [String] = []
        var failures: [GoogleDocsShareFailure] = []
        for email in request.recipientEmails.normalizedEmails {
            do {
                _ = try await self.runner.run(arguments: self.scopedArguments(
                    account: request.account.email,
                    command: "drive.share",
                    arguments: [
                        "drive", "share", created.documentID,
                        "--to", "user",
                        "--email", email,
                        "--role", "writer",
                        "--notify",
                    ]
                ))
                sharedWith.append(email)
            } catch {
                failures.append(GoogleDocsShareFailure(
                    email: email,
                    message: error.localizedDescription
                ))
            }
        }

        return GoogleDocsExportResult(
            documentID: created.documentID,
            documentURL: created.documentURL,
            accountEmail: request.account.email,
            sharedWith: sharedWith,
            shareFailures: failures,
            createdAt: self.now()
        )
    }

    private func scopedArguments(
        account: String,
        command: String,
        arguments: [String]
    ) -> [String] {
        [
            "--account", account,
            "--enable-commands-exact", command,
            "--json",
            "--no-input",
        ] + arguments
    }

    private static func createdDocument(from data: Data) throws -> CreatedGoogleDocument {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let documentID = self.findString(
                  keys: ["documentId", "documentID", "id"],
                  in: json
              )?.trimmingCharacters(in: .whitespacesAndNewlines),
              !documentID.isEmpty
        else {
            throw GoogleDocsExportError.unreadableCreateResponse
        }
        let returnedURL = self.findString(keys: ["webViewLink", "url"], in: json)
            .flatMap(URL.init(string:))
        guard let documentURL = returnedURL
            ?? URL(string: "https://docs.google.com/document/d/\(documentID)/edit")
        else {
            throw GoogleDocsExportError.unreadableCreateResponse
        }
        return CreatedGoogleDocument(documentID: documentID, documentURL: documentURL)
    }

    private static func findString(keys: Set<String>, in value: Any) -> String? {
        if let dictionary = value as? [String: Any] {
            for key in keys {
                if let string = dictionary[key] as? String, !string.isEmpty {
                    return string
                }
            }
            for nested in dictionary.values {
                if let found = self.findString(keys: keys, in: nested) { return found }
            }
        } else if let array = value as? [Any] {
            for nested in array {
                if let found = self.findString(keys: keys, in: nested) { return found }
            }
        }
        return nil
    }
}

struct GogProcessRunner: GoogleDocsCommandRunning {
    private let executableURL: URL?

    init(executableURL: URL? = GogExecutableLocator.locate()) {
        self.executableURL = executableURL
    }

    func run(arguments: [String]) async throws -> Data {
        guard let executableURL else { throw GoogleDocsExportError.gogNotInstalled }
        return try await Task.detached(priority: .userInitiated) {
            let temporaryDirectory = FileManager.default.temporaryDirectory
            let outputURL = temporaryDirectory.appendingPathComponent(
                "WhisperBar-gog-stdout-\(UUID().uuidString)"
            )
            let errorURL = temporaryDirectory.appendingPathComponent(
                "WhisperBar-gog-stderr-\(UUID().uuidString)"
            )
            guard FileManager.default.createFile(
                atPath: outputURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            ), FileManager.default.createFile(
                atPath: errorURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            ) else {
                throw GoogleDocsExportError.temporaryFileFailed
            }
            defer {
                try? FileManager.default.removeItem(at: outputURL)
                try? FileManager.default.removeItem(at: errorURL)
            }

            let process = Process()
            let output = try FileHandle(forWritingTo: outputURL)
            let errors = try FileHandle(forWritingTo: errorURL)
            defer {
                try? output.close()
                try? errors.close()
            }
            process.executableURL = executableURL
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = errors
            try process.run()
            process.waitUntilExit()
            try output.synchronize()
            try errors.synchronize()
            let outputData = try Data(contentsOf: outputURL)
            let errorData = try Data(contentsOf: errorURL)
            guard process.terminationStatus == 0 else {
                let message = String(data: errorData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw GoogleDocsExportError.commandFailed(
                    message.flatMap { $0.isEmpty ? nil : $0 }
                        ?? "gog exited with status \(process.terminationStatus)."
                )
            }
            return outputData
        }.value
    }
}

enum GogExecutableLocator {
    static func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL? {
        var candidates: [String] = []
        if let override = environment["WHISPERBAR_GOG_PATH"]?.nonemptyTrimmed {
            candidates.append(override)
        }
        if let path = environment["PATH"] {
            candidates.append(contentsOf: path.split(separator: ":").map { "\($0)/gog" })
        }
        let home = fileManager.homeDirectoryForCurrentUser.path
        candidates.append(contentsOf: [
            "\(home)/.local/bin/gog",
            "/opt/homebrew/bin/gog",
            "/usr/local/bin/gog",
        ])
        return candidates.lazy
            .map { URL(fileURLWithPath: $0).standardizedFileURL }
            .first { fileManager.isExecutableFile(atPath: $0.path) }
    }
}

enum GoogleDocsExportError: LocalizedError {
    case gogNotInstalled
    case noGoogleAccounts
    case invalidAccountEmail
    case generatedNotesRequired
    case temporaryFileFailed
    case unreadableCreateResponse
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .gogNotInstalled:
            "Google Docs export requires the gog Google Workspace CLI. Install gog and reopen this window."
        case .noGoogleAccounts:
            "No Google account with Docs and Drive access is connected."
        case .invalidAccountEmail:
            "Enter a valid Google account email address."
        case .generatedNotesRequired:
            "Generate meeting notes before creating a Google Doc."
        case .temporaryFileFailed:
            "WhisperBar could not prepare the generated notes for Google Docs export."
        case .unreadableCreateResponse:
            "Google created an unreadable response, so WhisperBar could not open the document."
        case let .commandFailed(message):
            message
        }
    }
}

private struct GogAuthListResponse: Decodable {
    let accounts: [GogAuthAccount]
}

private struct GogAuthAccount: Decodable {
    let email: String
    let services: [String]
    let valid: Bool
}

private struct CreatedGoogleDocument: Sendable {
    let documentID: String
    let documentURL: URL
}

private extension MeetingNotesLanguage {
    var googleDocsMeetingHeading: String {
        switch self {
        case .swedish: "Mötesdetaljer"
        case .english: "Meeting details"
        }
    }

    var googleDocsWhenLabel: String {
        switch self {
        case .swedish: "Tid"
        case .english: "When"
        }
    }

    var googleDocsOrganizerLabel: String {
        switch self {
        case .swedish: "Organisatör"
        case .english: "Organizer"
        }
    }
}

private extension Array where Element == String {
    var normalizedEmails: [String] {
        var seen = Set<String>()
        return self.compactMap { value in
            let email = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return email.isEmpty || !seen.insert(email).inserted ? nil : email
        }
    }
}

private extension Array {
    func uniqued<Key: Hashable>(by keyPath: KeyPath<Element, Key>) -> [Element] {
        var seen = Set<Key>()
        return self.filter { seen.insert($0[keyPath: keyPath]).inserted }
    }
}

private extension String {
    var nonemptyTrimmed: String? {
        let value = self.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
