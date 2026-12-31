import Foundation
import SwiftUI

@MainActor
final class TranscriptDetailStore: ObservableObject {
    @Published private(set) var document: EditableTranscriptDocument?
    @Published private(set) var loadError: String?
    @Published private(set) var title: String
    @Published private(set) var notes: String
    @Published private(set) var generatedMeetingNotes: String
    @Published private(set) var generatedMeetingNotesLanguage: MeetingNotesLanguage?
    @Published private(set) var generatedMeetingNotesAt: Date?
    @Published private(set) var generatedWorkflowName: String?
    @Published private(set) var calendarContext: CalendarMeetingContext?
    @Published private(set) var latestGoogleDocsExport: GoogleDocsExportRecord?
    @Published private(set) var isGeneratingMeetingNotes = false
    @Published private(set) var meetingNotesGenerationError: String?
    @Published private(set) var noteSaveError: String?
    @Published private(set) var isSavingNote = false
    @Published private(set) var lastSavedAt: Date?
    @Published private(set) var editStatus: String?
    @Published private(set) var recordingClassification: RecordingClassification?
    @Published private(set) var isClassifyingRecording = false
    @Published private(set) var recordingClassificationError: String?
    @Published private(set) var recordingWorkflowStatus: String?
    @Published private(set) var ruleRuns: [String: RecordingRuleRun] = [:]
    @Published private(set) var receipts: [RecordingRuleReceipt] = []
    @Published private(set) var audioURL: URL?
    @Published private(set) var generatedFingerprint: String?
    let localOnly: Bool

    let transcript: Transcript
    let reference: TranscriptNoteReference
    let noteMarkdownURL: URL

    private var artifacts: TranscriptArtifacts?
    private let fileManager: FileManager
    private let noteRepository: TranscriptNoteRepository
    private let meetingNotesManager: MeetingNotesGenerationManager
    private let recordingWorkflow: RecordingWorkflowCoordinator
    private var lastData: Data? {
        didSet { currentFingerprint = lastData.map(TranscriptFingerprint.make(from:)) }
    }
    private var currentFingerprint: String?
    private var lastNoteUpdatedAt: Date
    private var pollingTask: Task<Void, Never>?
    private var noteSaveTask: Task<Void, Never>?
    private var titleEdited = false
    private var notesEdited = false

    init(
        transcript: Transcript,
        paths: AppPaths = .live,
        fileManager: FileManager = .default,
        meetingNotesManager: MeetingNotesGenerationManager = .shared
    ) {
        self.transcript = transcript
        self.fileManager = fileManager
        self.noteRepository = TranscriptNoteRepository(paths: paths)
        self.meetingNotesManager = meetingNotesManager
        self.recordingWorkflow = paths.projectRoot == AppPaths.live.projectRoot
            ? .shared : RecordingWorkflowCoordinator(paths: paths, notesManager: meetingNotesManager)

        let artifacts = try? TranscriptArtifacts.resolve(
            startingAt: URL(fileURLWithPath: transcript.transcriptPath),
            fileManager: fileManager
        )
        self.artifacts = artifacts

        if let artifacts {
            self.reference = TranscriptNoteReference(transcript: transcript, artifacts: artifacts)
            do {
                let data = try Data(contentsOf: artifacts.jsonURL)
                self.document = try EditableTranscriptDocument(data: data)
                self.lastData = data
                self.loadError = nil
            } catch {
                self.document = nil
                self.loadError = error.localizedDescription
            }
        } else {
            let baseName = URL(fileURLWithPath: transcript.transcriptPath)
                .deletingPathExtension()
                .lastPathComponent
            self.reference = TranscriptNoteReference(
                documentID: transcript.id,
                baseName: baseName.isEmpty ? transcript.sourceDisplayName : baseName,
                originalFilename: transcript.originalFilename,
                paths: paths
            )
            self.document = nil
            self.loadError = transcript.success
                ? TranscriptEditError.missingDocument.localizedDescription
                : nil
        }

        self.noteMarkdownURL = self.noteRepository.markdownURL(baseName: self.reference.baseName)
        let note = (try? self.noteRepository.prepare(reference: self.reference))
            ?? TranscriptNoteDocument(reference: self.reference)
        self.title = note.title
        self.localOnly = note.localOnly || transcript.localOnly
        self.ruleRuns = note.recordingRuleRuns ?? [:]
        self.receipts = note.ruleReceipts ?? []
        self.audioURL = note.archivedAudio(paths: paths)
        self.notes = note.notes
        self.recordingClassification = note.recordingClassification
        self.generatedMeetingNotes = note.generatedNotes ?? ""
        self.generatedFingerprint = note.generatedFromTranscriptFingerprint
        self.generatedMeetingNotesLanguage = note.generatedNotesLanguage
        self.generatedMeetingNotesAt = note.generatedAt
        self.generatedWorkflowName = note.generatedWorkflowName
        self.calendarContext = note.calendarContext
        self.latestGoogleDocsExport = note.googleDocsExports?.last
        self.isGeneratingMeetingNotes = meetingNotesManager.isGenerating(
            baseName: self.reference.baseName
        )
        self.meetingNotesGenerationError = meetingNotesManager.failure(
            baseName: self.reference.baseName
        )
        self.lastNoteUpdatedAt = note.updatedAt
        currentFingerprint = lastData.map(TranscriptFingerprint.make(from:))

        self.pollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                guard let self else { return }
                self.refreshDocument()
                self.refreshNote()
                self.refreshMeetingNotesGenerationState()
            }
        }
    }

    var segments: [EditableTranscriptSegment] {
        self.document?.segments ?? []
    }

    var orderedSpeakers: [String] {
        self.document?.orderedSpeakers ?? []
    }

    var isDraft: Bool {
        self.document?.phase == .draft || self.transcript.isDraft
    }

    var canEditSegments: Bool {
        self.document != nil && self.artifacts != nil && !self.isDraft
    }

    var citationsCurrent: Bool {
        guard let generatedFingerprint else { return false }
        return currentFingerprint == generatedFingerprint
    }

    var defaultMeetingNotesLanguage: MeetingNotesLanguage {
        let documentLanguage = self.document?.transcriptionResult().language ?? ""
        return MeetingNotesLanguage.defaultLanguage(
            forTranscriptLanguage: documentLanguage.isEmpty
                ? self.transcript.language
                : documentLanguage
        )
    }

    var canGenerateMeetingNotes: Bool {
        !localOnly && !self.isDraft && self.hasTranscript && document != nil
    }

    var hasTranscript: Bool {
        !self.plainTextTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var googleDocsExportSource: GoogleDocsExportSource {
        GoogleDocsExportSource(
            reference: self.reference,
            title: self.title,
            generatedNotes: self.generatedMeetingNotes,
            language: self.generatedMeetingNotesLanguage,
            generatedAt: self.generatedMeetingNotesAt,
            calendarContext: self.calendarContext,
            previousExport: self.latestGoogleDocsExport
        )
    }

    var modelDisplayName: String? {
        guard let modelName = self.document?.modelName ?? self.transcript.modelName else {
            return nil
        }
        return WhisperModel(rawValue: modelName)?.displayName ?? modelName
    }

    func segments(matching query: String) -> [EditableTranscriptSegment] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return self.segments }
        return self.segments.filter { segment in
            segment.text.localizedCaseInsensitiveContains(query)
                || segment.speaker?.localizedCaseInsensitiveContains(query) == true
        }
    }

    func colorIndex(forSpeaker speaker: String) -> Int {
        self.orderedSpeakers.firstIndex(of: speaker) ?? 0
    }

    func updateSegment(id: Int, text: String) throws {
        guard var document = self.document, let artifacts = self.artifacts else {
            throw TranscriptEditError.missingDocument
        }
        try document.updateText(segmentID: id, to: text)
        try ManuscriptWriter(artifacts: artifacts).save(document)
        self.document = document
        self.lastData = try? document.serializedData()
        self.editStatus = "Edit saved to every transcript format."
    }

    func setTitle(_ title: String) {
        self.title = title
        self.titleEdited = true
        self.scheduleNoteSave()
    }

    func setNotes(_ notes: String) {
        self.notes = notes
        self.notesEdited = true
        self.scheduleNoteSave()
    }

    func saveNoteNow() {
        self.noteSaveTask?.cancel()
        self.noteSaveTask = nil
        guard self.titleEdited || self.notesEdited else {
            self.refreshNote()
            return
        }
        self.isSavingNote = true
        do {
            let saved = try self.noteRepository.save(
                reference: self.reference,
                title: self.titleEdited ? self.title : nil,
                notes: self.notesEdited ? self.notes : nil
            )
            self.titleEdited = false
            self.notesEdited = false
            self.noteSaveError = nil
            self.lastSavedAt = saved.updatedAt
            self.applyNote(saved)
            self.isSavingNote = false
            NotificationCenter.default.post(
                name: .transcriptNoteDidChange,
                object: self.reference.baseName
            )
        } catch {
            self.noteSaveError = error.localizedDescription
            self.isSavingNote = false
        }
    }

    func setRecordingClassification(privacy: RecordingPrivacy, kind: RecordingKind) {
        self.saveNoteNow()
        self.recordingClassificationError = nil
        self.recordingWorkflowStatus = nil
        do {
            let saved = try self.noteRepository.saveRecordingClassification(
                reference: self.reference,
                classification: RecordingClassification(
                    title: self.recordingClassification?.title ?? "", privacy: privacy, kind: kind
                ),
                manual: true
            )
            self.applyNote(saved)
            NotificationCenter.default.post(name: .transcriptNoteDidChange, object: self.reference.baseName)
        } catch {
            self.recordingClassificationError = error.localizedDescription
        }
    }

    func classifyRecording() {
        let workflow = self.recordingWorkflow
        let reference = self.reference
        self.runRecordingWorkflow {
            _ = try await workflow.classify(reference: reference)
            return "Luna classification saved."
        }
    }

    func matchingRules() throws -> [RecordingRule] {
        let note = try noteRepository.load(reference: reference)
        try note.requireExternalProcessing()
        guard let label = note.recordingClassification else { return [] }
        return try RecordingRuleSet.load(paths: noteRepository.paths).filter { $0.matches(label) }
    }

    func applyRecordingRules(preview: [RecordingRule]? = nil, retry: RecordingRule? = nil) {
        let workflow = self.recordingWorkflow
        let reference = self.reference
        let language = self.defaultMeetingNotesLanguage
        self.runRecordingWorkflow {
            try await workflow.applyRules(reference: reference, language: language, preview: preview, retry: retry)
        }
    }

    private func runRecordingWorkflow(_ operation: @escaping @MainActor () async throws -> String) {
        guard self.canGenerateMeetingNotes, !self.isClassifyingRecording else { return }
        self.saveNoteNow()
        self.isClassifyingRecording = true
        self.recordingClassificationError = nil
        self.recordingWorkflowStatus = nil
        Task { @MainActor [weak self] in
            do {
                let result = try await operation()
                self?.recordingWorkflowStatus = result
            } catch {
                self?.recordingClassificationError = error.localizedDescription
            }
            self?.isClassifyingRecording = false
            self?.refreshNote()
        }
    }

    func generateMeetingNotes(language: MeetingNotesLanguage, workflowID: String? = nil) {
        guard self.canGenerateMeetingNotes else {
            self.meetingNotesGenerationError = (
                self.isDraft
                    ? MeetingNotesGenerationError.finalTranscriptRequired
                    : MeetingNotesGenerationError.emptyTranscript
            ).localizedDescription
            return
        }
        self.saveNoteNow()
        self.isGeneratingMeetingNotes = true
        self.meetingNotesGenerationError = nil
        let reference = self.reference
        self.meetingNotesManager.generate(
            reference: reference,
            language: language,
            workflowID: workflowID
        ) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case let .success(saved):
                self.applyNote(saved)
                self.isGeneratingMeetingNotes = false
                self.meetingNotesGenerationError = nil
            case let .failure(message):
                self.meetingNotesGenerationError = message
                self.isGeneratingMeetingNotes = false
            }
        }
    }

    var plainTextTranscript: String {
        guard !self.segments.isEmpty else {
            return (try? String(contentsOf: self.reference.textURL, encoding: .utf8)) ?? ""
        }
        return self.segments.map { segment in
            let speaker = segment.speaker.map { "[\($0)] " } ?? ""
            return "\(speaker)\(segment.text)"
        }.joined(separator: "\n")
    }

    func combinedMarkdown(options: TranscriptMarkdownOptions = .default) -> String {
        var output = "# \(self.title)\n\n"
        if let context = self.calendarContext {
            output += TranscriptMarkdown.meetingSection(context)
        }
        if !self.generatedMeetingNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            output += "## Generated meeting notes\n\n\(self.generatedMeetingNotes)\n\n"
        }
        if !self.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            output += "## My notes\n\n\(self.notes)\n\n"
        }
        output += "## Transcript\n\n"
        output += self.segments.map { segment in
            TranscriptMarkdown.line(
                timestamp: segment.timestamp,
                speaker: segment.speaker,
                text: segment.text,
                options: options
            )
        }.joined(separator: "\n\n")
        return output
    }

    private func refreshDocument() {
        if self.artifacts == nil {
            self.artifacts = try? TranscriptArtifacts.resolve(
                startingAt: URL(fileURLWithPath: self.transcript.transcriptPath),
                fileManager: self.fileManager
            )
        }
        guard let artifacts = self.artifacts,
              self.fileManager.fileExists(atPath: artifacts.jsonURL.path)
        else {
            return
        }
        do {
            let data = try Data(contentsOf: artifacts.jsonURL)
            guard data != self.lastData else { return }
            self.document = try EditableTranscriptDocument(data: data)
            self.lastData = data
            self.loadError = nil
        } catch {
            self.loadError = error.localizedDescription
        }
    }

    private func refreshNote() {
        guard !self.isSavingNote,
              let note = self.noteRepository.loadIfExists(baseName: self.reference.baseName),
              note.updatedAt > self.lastNoteUpdatedAt
                  || note.recordingClassification != self.recordingClassification
                  || (note.ruleReceipts ?? []) != receipts
                  || note.archivedAudio(paths: noteRepository.paths) != audioURL
                  || note.title != self.title
        else {
            return
        }
        self.applyNote(note)
    }

    private func applyNote(_ note: TranscriptNoteDocument) {
        receipts = note.ruleReceipts ?? []
        ruleRuns = note.recordingRuleRuns ?? [:]
        audioURL = note.archivedAudio(paths: noteRepository.paths)
        if !self.titleEdited { self.title = note.title }
        if !self.notesEdited { self.notes = note.notes }
        self.recordingClassification = note.recordingClassification
        self.applyGeneratedNotes(from: note)
        self.calendarContext = note.calendarContext
        self.latestGoogleDocsExport = note.googleDocsExports?.last
        self.lastNoteUpdatedAt = note.updatedAt
    }

    private func applyGeneratedNotes(from note: TranscriptNoteDocument) {
        self.generatedWorkflowName = note.generatedWorkflowName
        generatedFingerprint = note.generatedFromTranscriptFingerprint
        self.generatedMeetingNotes = note.generatedNotes ?? ""
        self.generatedMeetingNotesLanguage = note.generatedNotesLanguage
        self.generatedMeetingNotesAt = note.generatedAt
    }

    private func refreshMeetingNotesGenerationState() {
        self.isGeneratingMeetingNotes = self.meetingNotesManager.isGenerating(
            baseName: self.reference.baseName
        )
        self.meetingNotesGenerationError = self.meetingNotesManager.failure(
            baseName: self.reference.baseName
        )
    }

    private func scheduleNoteSave() {
        self.noteSaveTask?.cancel()
        self.isSavingNote = true
        self.noteSaveTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(400))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.saveNoteNow()
        }
    }

    deinit {
        self.pollingTask?.cancel()
        self.noteSaveTask?.cancel()
    }
}
