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
    static let currentVersion = 3

    let version: Int
    let documentID: String
    let baseName: String
    let originalFilename: String
    var title: String
    var notes: String
    var generatedNotes: String?
    var generatedNotesLanguage: MeetingNotesLanguage?
    var generatedAt: Date?
    var generatedFromTranscriptFingerprint: String?
    var googleDocsExports: [GoogleDocsExportRecord]?
    var calendarContext: CalendarMeetingContext?
    var recordingClassification: RecordingClassification?
    var recordingPreset: RecordingPreset?
    var recordingClassificationWasEdited: Bool?
    var recordingTitleWasEdited: Bool?
    var recordingRuleRuns: [String: RecordingRuleRun]?
    var ruleReceipts: [RecordingRuleReceipt]?
    var archivedRecordingPath: String?
    var discardedOriginal: Bool?
    var captureReport: CaptureReport?
    var reviewedCapture: Bool?
    var structuredNotes: GeneratedMeetingNotes?
    var generatedWorkflowName: String?
    var completedActions: Set<String>?
    let createdAt: Date
    var updatedAt: Date

    init(reference: TranscriptNoteReference, now: Date = Date()) {
        self.version = Self.currentVersion
        self.documentID = reference.documentID
        self.baseName = reference.baseName
        self.originalFilename = reference.originalFilename
        self.title = reference.baseName
        self.notes = ""
        self.generatedNotes = nil
        self.generatedNotesLanguage = nil
        self.generatedAt = nil
        self.generatedFromTranscriptFingerprint = nil
        self.googleDocsExports = []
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

    @MainActor
    func update(_ reference: TranscriptNoteReference, change: (inout TranscriptNoteDocument) -> Void) throws {
        guard !reference.baseName.isEmpty, reference.baseName == (reference.baseName as NSString).lastPathComponent,
              !reference.baseName.hasPrefix(".") else { throw RecordingPreset.PresetError.missingPolicy }
        var document = try load(reference: reference)
        guard document.documentID == reference.documentID, document.baseName == reference.baseName else {
            throw RecordingPreset.PresetError.missingPolicy
        }
        change(&document)
        document.updatedAt = .now
        try write(document, reference: reference)
        NotificationCenter.default.post(name: .transcriptNoteDidChange, object: reference.baseName)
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
        title: String?,
        notes: String?,
        now: Date = Date()
    ) throws -> TranscriptNoteDocument {
        var document = try self.load(reference: reference)
        if let title {
            let normalizedTitle = title.components(separatedBy: .newlines)
                .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            document.title = normalizedTitle.isEmpty ? reference.baseName : normalizedTitle
            document.recordingTitleWasEdited = !normalizedTitle.isEmpty
        }
        if let notes { document.notes = notes }
        document.updatedAt = now
        try self.write(document, reference: reference)
        return document
    }

    func savePreset(_ preset: RecordingPreset, reference: TranscriptNoteReference) throws {
        var document = try load(reference: reference)
        guard document.documentID == reference.documentID,
              document.recordingPreset == nil || document.recordingPreset == preset else {
            throw RecordingPreset.PresetError.missingPolicy
        }
        document.recordingPreset = preset
        if document.recordingClassificationWasEdited != true {
            document.recordingClassification = RecordingClassification(title: "", privacy: preset.privacy, kind: preset.kind)
            document.recordingClassificationWasEdited = true
        }
        try write(document, reference: reference)
    }

    func saveRecordingClassification(
        reference: TranscriptNoteReference,
        classification: RecordingClassification,
        manual: Bool = false
    ) throws -> TranscriptNoteDocument {
        var document = try self.load(reference: reference)
        let result = classification.normalized
        let previousSuggestion = document.recordingClassification?.title
        if !manual, document.recordingTitleWasEdited != true, !result.title.isEmpty,
           document.title == reference.baseName || document.title == previousSuggestion {
            document.title = result.title
        }
        if manual || document.recordingClassificationWasEdited != true {
            document.recordingClassification = result
        } else if let previous = document.recordingClassification {
            document.recordingClassification = RecordingClassification(
                title: result.title,
                privacy: previous.privacy,
                kind: previous.kind
            )
        }
        if manual { document.recordingClassificationWasEdited = true }
        document.updatedAt = .now
        try self.write(document, reference: reference)
        return document
    }

    func saveArchivedRecording(reference: TranscriptNoteReference, url: URL?) throws {
        var document = try self.load(reference: reference)
        document.archivedRecordingPath = url?.path
        document.discardedOriginal = url == nil
        document.updatedAt = .now
        try self.write(document, reference: reference)
    }

    func recordAttempt(reference: TranscriptNoteReference, rule: RecordingRule, result: RecordingRuleRun,
                       output: URL? = nil, message: String? = nil) throws {
        var document = try self.load(reference: reference)
        var runs = document.recordingRuleRuns ?? [:]
        runs[rule.id] = result
        document.recordingRuleRuns = runs
        var receipts = document.ruleReceipts ?? []
        if let last = receipts.last, last.rule.id == rule.id, last.result == .started, result != .started {
            receipts.removeLast()
        }
        receipts.append(RecordingRuleReceipt(rule: rule, time: .now, result: result, output: output, message: message))
        document.ruleReceipts = receipts
        document.updatedAt = .now
        try self.write(document, reference: reference)
        NotificationCenter.default.post(name: .transcriptNoteDidChange, object: reference.baseName)
    }

    @discardableResult
    func enrich(
        reference: TranscriptNoteReference,
        calendarContext: CalendarMeetingContext,
        now: Date = Date()
    ) throws -> TranscriptNoteDocument {
        var document = try self.load(reference: reference)
        if document.recordingTitleWasEdited != true, document.title == reference.baseName {
            document.title = calendarContext.title
        }
        document.calendarContext = calendarContext
        document.updatedAt = now
        try self.write(document, reference: reference)
        return document
    }

    @discardableResult
    func adoptTitle(
        reference: TranscriptNoteReference,
        title: String,
        replacing previousAutomaticTitle: String? = nil,
        now: Date = Date()
    ) throws -> TranscriptNoteDocument {
        var document = try self.load(reference: reference)
        let titleIsAutomatic = document.title == reference.baseName
            || (previousAutomaticTitle.map { document.title == $0 } ?? false)
        guard document.recordingTitleWasEdited != true, titleIsAutomatic, !title.isEmpty, document.title != title else {
            return document
        }
        document.title = title
        document.updatedAt = now
        try self.write(document, reference: reference)
        return document
    }

    @discardableResult
    func saveGenerated(
        reference: TranscriptNoteReference,
        markdown: String,
        language: MeetingNotesLanguage,
        sourceFingerprint: String,
        structured: GeneratedMeetingNotes? = nil,
        workflowName: String? = nil,
        now: Date = Date()
    ) throws -> TranscriptNoteDocument {
        var document = try self.load(reference: reference)
        document.generatedNotes = MeetingNotesMarkdown.standalone(markdown)
        document.structuredNotes = structured
        document.generatedWorkflowName = workflowName
        document.generatedNotesLanguage = language
        document.generatedAt = now
        document.generatedFromTranscriptFingerprint = sourceFingerprint
        document.updatedAt = now
        try self.write(document, reference: reference)
        return document
    }

    @discardableResult
    func saveGoogleDocsExport(
        reference: TranscriptNoteReference,
        record: GoogleDocsExportRecord,
        now: Date = Date()
    ) throws -> TranscriptNoteDocument {
        var document = try self.load(reference: reference)
        var exports = document.googleDocsExports ?? []
        exports.removeAll { $0.documentID == record.documentID }
        exports.append(record)
        document.googleDocsExports = exports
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
        if paths.projectRoot == AppPaths.live.projectRoot, paths.appSupport == AppPaths.live.appSupport {
            Task { @MainActor in ObsidianSync.shared.changed(reference.baseName) }
        }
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
        if document.localOnly { output += "**Local only**\n\n" }
        output += "> [Transcript](\(transcriptLink)) · [Structured transcript](\(dataLink))\n\n"
        if let classification = document.recordingClassification {
            output += "**Recording:** \(classification.privacy.displayName) · \(classification.kind.displayName)\n\n"
        }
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
        if let generatedNotes = document.generatedNotes?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !generatedNotes.isEmpty
        {
            let language = document.generatedNotesLanguage?.localizedDisplayName ?? ""
            output += "## Generated meeting notes"
            if !language.isEmpty {
                output += " (\(language))"
            }
            output += "\n\n"
            if let generatedAt = document.generatedAt {
                output += "_Generated \(generatedAt.formatted(date: .abbreviated, time: .shortened)) with Codex._\n\n"
            }
            output += MeetingNotesMarkdown.embedded(generatedNotes)
            output += "\n\n"
        }
        if let latestExport = document.googleDocsExports?.last {
            output += "> [Open Google Docs version](\(latestExport.documentURL.absoluteString))"
            output += " · \(latestExport.accountEmail)\n\n"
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
