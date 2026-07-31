import Foundation

struct TranscriptNoteReference: Codable, Equatable, Hashable, Sendable {
    let documentID: String
    let baseName: String
    let originalFilename: String
    let textURL: URL
    let jsonURL: URL

    init(
        documentID: String,
        baseName: String,
        originalFilename: String,
        textURL: URL,
        jsonURL: URL
    ) {
        self.documentID = documentID
        self.baseName = baseName
        self.originalFilename = originalFilename
        self.textURL = textURL
        self.jsonURL = jsonURL
    }

    init(transcript: Transcript, artifacts: TranscriptArtifacts) {
        self.init(
            documentID: transcript.id,
            baseName: artifacts.baseName,
            originalFilename: transcript.originalFilename,
            textURL: artifacts.existingURL(for: .txt)
                ?? URL(fileURLWithPath: transcript.transcriptPath),
            jsonURL: artifacts.jsonURL
        )
    }

    init(documentID: String, baseName: String, originalFilename: String, paths: AppPaths) {
        self.init(
            documentID: documentID,
            baseName: baseName,
            originalFilename: originalFilename,
            textURL: paths.transcripts.appendingPathComponent("\(baseName).txt"),
            jsonURL: paths.transcripts
                .appendingPathComponent("formats", isDirectory: true)
                .appendingPathComponent("\(baseName).json")
        )
    }
}

struct TranscriptNoteDocument: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    let documentID: String
    let baseName: String
    let originalFilename: String
    var title: String
    var notes: String
    var calendarContext: CalendarMeetingContext?
    let createdAt: Date
    var updatedAt: Date

    init(reference: TranscriptNoteReference, now: Date = Date()) {
        self.version = Self.currentVersion
        self.documentID = reference.documentID
        self.baseName = reference.baseName
        self.originalFilename = reference.originalFilename
        self.title = reference.baseName
        self.notes = ""
        self.calendarContext = nil
        self.createdAt = now
        self.updatedAt = now
    }
}

struct TranscriptNoteRepository: Sendable {
    let paths: AppPaths

    init(paths: AppPaths = .live) {
        self.paths = paths
    }

    func load(reference: TranscriptNoteReference) throws -> TranscriptNoteDocument {
        let url = self.metadataURL(baseName: reference.baseName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return TranscriptNoteDocument(reference: reference)
        }
        let data = try Data(contentsOf: url)
        return try Self.makeDecoder().decode(TranscriptNoteDocument.self, from: data)
    }

    func loadIfExists(baseName: String) -> TranscriptNoteDocument? {
        let url = self.metadataURL(baseName: baseName)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url)
        else {
            return nil
        }
        return try? Self.makeDecoder().decode(TranscriptNoteDocument.self, from: data)
    }

    @discardableResult
    func prepare(reference: TranscriptNoteReference) throws -> TranscriptNoteDocument {
        if let existing = self.loadIfExists(baseName: reference.baseName) {
            return existing
        }
        let document = TranscriptNoteDocument(reference: reference)
        try self.write(document, reference: reference)
        return document
    }

    @discardableResult
    func save(
        reference: TranscriptNoteReference,
        title: String,
        notes: String,
        now: Date = Date()
    ) throws -> TranscriptNoteDocument {
        var document = try self.load(reference: reference)
        let normalizedTitle = title
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        document.title = normalizedTitle.isEmpty ? reference.baseName : normalizedTitle
        document.notes = notes
        document.updatedAt = now
        try self.write(document, reference: reference)
        return document
    }

    @discardableResult
    func enrich(
        reference: TranscriptNoteReference,
        calendarContext: CalendarMeetingContext,
        now: Date = Date()
    ) throws -> TranscriptNoteDocument {
        var document = try self.load(reference: reference)
        if document.title == reference.baseName {
            document.title = calendarContext.title
        }
        document.calendarContext = calendarContext
        document.updatedAt = now
        try self.write(document, reference: reference)
        return document
    }

    func metadataURL(baseName: String) -> URL {
        self.paths.transcriptNotes.appendingPathComponent("\(baseName).note.json")
    }

    func markdownURL(baseName: String) -> URL {
        self.paths.transcriptNotes.appendingPathComponent("\(baseName).md")
    }

    private func write(
        _ document: TranscriptNoteDocument,
        reference: TranscriptNoteReference
    ) throws {
        try FileManager.default.createDirectory(
            at: self.paths.transcriptNotes,
            withIntermediateDirectories: true
        )
        let data = try Self.makeEncoder().encode(document)
        try data.write(to: self.metadataURL(baseName: reference.baseName), options: .atomic)
        try self.markdown(document, reference: reference).write(
            to: self.markdownURL(baseName: reference.baseName),
            atomically: true,
            encoding: .utf8
        )
    }

    private func markdown(
        _ document: TranscriptNoteDocument,
        reference: TranscriptNoteReference
    ) -> String {
        let encodedBaseName = reference.baseName.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed
        ) ?? reference.baseName
        let transcriptLink = "../\(encodedBaseName).txt"
        let dataLink = "../formats/\(encodedBaseName).json"
        var output = "# \(document.title)\n\n"
        output += "> [Transcript](\(transcriptLink)) · [Structured transcript](\(dataLink))\n\n"
        if let context = document.calendarContext {
            output += "## Meeting\n\n"
            output += "- **When:** \(context.startDate.formatted(date: .abbreviated, time: .shortened))"
            output += "–\(context.endDate.formatted(date: .omitted, time: .shortened))\n"
            output += "- **Calendar:** \(context.calendarName) (\(context.accountName))\n"
            if let meetingURL = context.meetingURL {
                output += "- **Join:** \(meetingURL.absoluteString)\n"
            }
            if let organizer = context.organizer {
                output += "- **Organizer:** \(organizer.displayName)\n"
            }
            let invitees = context.participants.filter { !$0.isCurrentUser }
            if !invitees.isEmpty {
                output += "- **Invitees:** \(invitees.map(\.displayName).joined(separator: ", "))\n"
            }
            output += "\n"
        }
        output += "## My notes\n\n"
        output += document.notes
        if !output.hasSuffix("\n") {
            output += "\n"
        }
        return output
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

}

extension Notification.Name {
    static let transcriptNoteDidChange = Notification.Name("TranscriptNoteDidChange")
}
