import Foundation
import SwiftUI

struct TranscriptPreviewExcerpt: Identifiable, Hashable, Sendable {
    let id: Int
    let start: Double
    let end: Double
    let text: String
    let speaker: String?

    var timestamp: String {
        let totalSeconds = max(0, Int(self.start))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }
}

struct TranscriptPreviewSnapshot: Sendable {
    let phase: TranscriptPhase
    let modelName: String?
    let language: String
    let processingTime: Double
    let excerpts: [TranscriptPreviewExcerpt]

    init(
        phase: TranscriptPhase,
        modelName: String?,
        language: String,
        processingTime: Double,
        excerpts: [TranscriptPreviewExcerpt]
    ) {
        self.phase = phase
        self.modelName = modelName
        self.language = language
        self.processingTime = processingTime
        self.excerpts = excerpts
    }

    init(data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let segments = root["segments"] as? [Any]
        else {
            throw TranscriptPreviewError.invalidTranscript
        }

        self.phase = (root["transcriptPhase"] as? String)
            .flatMap(TranscriptPhase.init(rawValue:))
            ?? .final
        self.modelName = root["modelName"] as? String
        self.language = root["language"] as? String ?? ""
        self.processingTime = Self.double(root["processingTime"])
            ?? Self.double(root["processing_time"])
            ?? 0
        self.excerpts = segments.enumerated().compactMap { index, value in
            guard let segment = value as? [String: Any],
                  let start = Self.double(segment["start"]),
                  let end = Self.double(segment["end"]),
                  let text = segment["text"] as? String
            else {
                return nil
            }

            return TranscriptPreviewExcerpt(
                id: index,
                start: start,
                end: end,
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                speaker: segment["speaker"] as? String
            )
        }
    }

    private static func double(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }

    static let empty = TranscriptPreviewSnapshot(
        phase: .draft,
        modelName: nil,
        language: "",
        processingTime: 0,
        excerpts: []
    )
}

@MainActor
final class TranscriptPreviewStore: ObservableObject {
    @Published private(set) var snapshot: TranscriptPreviewSnapshot
    @Published private(set) var refreshError: String?
    @Published private(set) var noteSaveError: String?
    @Published private(set) var isSavingNote = false
    @Published private(set) var lastSavedAt: Date?
    @Published private(set) var hasTranscript: Bool
    @Published private(set) var title: String
    @Published private(set) var notes: String
    @Published private(set) var generatedMeetingNotes: String
    @Published private(set) var generatedMeetingNotesLanguage: MeetingNotesLanguage?
    @Published private(set) var generatedMeetingNotesAt: Date?
    @Published private(set) var isGeneratingMeetingNotes = false
    @Published private(set) var meetingNotesGenerationError: String?
    @Published private(set) var calendarContext: CalendarMeetingContext?
    @Published private(set) var latestGoogleDocsExport: GoogleDocsExportRecord?

    let reference: TranscriptNoteReference
    let jsonURL: URL
    let textURL: URL
    let noteMarkdownURL: URL

    private let noteRepository: TranscriptNoteRepository
    private let meetingNotesManager: MeetingNotesGenerationManager
    private var lastData: Data?
    private var lastNoteUpdatedAt: Date
    private var pollingTask: Task<Void, Never>?
    private var noteSaveTask: Task<Void, Never>?

    convenience init(
        fileURL: URL,
        paths: AppPaths = .live,
        fileManager: FileManager = .default
    ) throws {
        let artifacts = try TranscriptArtifacts.resolve(
            startingAt: fileURL,
            fileManager: fileManager
        )
        let data = try Data(contentsOf: artifacts.jsonURL)
        let snapshot = try TranscriptPreviewSnapshot(data: data)
        let transcript = Self.historyTranscript(
            matchingBaseName: artifacts.baseName,
            paths: paths
        )
        let reference = TranscriptNoteReference(
            documentID: transcript?.id ?? "standalone:\(artifacts.baseName)",
            baseName: artifacts.baseName,
            originalFilename: transcript?.originalFilename ?? fileURL.lastPathComponent,
            textURL: artifacts.existingURL(for: .txt, fileManager: fileManager)
                ?? fileURL,
            jsonURL: artifacts.jsonURL
        )
        try self.init(
            reference: reference,
            initialSnapshot: snapshot,
            initialData: data,
            paths: paths
        )
    }

    convenience init(
        transcript: Transcript,
        paths: AppPaths = .live,
        fileManager: FileManager = .default
    ) throws {
        let transcriptURL = URL(fileURLWithPath: transcript.transcriptPath)
        let artifacts = try TranscriptArtifacts.resolve(
            startingAt: transcriptURL,
            fileManager: fileManager
        )
        let data = try Data(contentsOf: artifacts.jsonURL)
        try self.init(
            reference: TranscriptNoteReference(transcript: transcript, artifacts: artifacts),
            initialSnapshot: TranscriptPreviewSnapshot(data: data),
            initialData: data,
            paths: paths
        )
    }

    convenience init(
        liveReference: TranscriptNoteReference,
        paths: AppPaths = .live
    ) throws {
        let data = try? Data(contentsOf: liveReference.jsonURL)
        let snapshot = data.flatMap { try? TranscriptPreviewSnapshot(data: $0) } ?? .empty
        try self.init(
            reference: liveReference,
            initialSnapshot: snapshot,
            initialData: data,
            paths: paths
        )
    }

    private init(
        reference: TranscriptNoteReference,
        initialSnapshot: TranscriptPreviewSnapshot,
        initialData: Data?,
        paths: AppPaths
    ) throws {
        let noteRepository = TranscriptNoteRepository(paths: paths)
        let note = try noteRepository.prepare(reference: reference)
        self.reference = reference
        self.snapshot = initialSnapshot
        self.lastData = initialData
        self.hasTranscript = initialData != nil
        self.title = note.title
        self.notes = note.notes
        self.generatedMeetingNotes = note.generatedNotes ?? ""
        self.generatedMeetingNotesLanguage = note.generatedNotesLanguage
        self.generatedMeetingNotesAt = note.generatedAt
        self.meetingNotesManager = .shared
        self.isGeneratingMeetingNotes = self.meetingNotesManager.isGenerating(
            baseName: reference.baseName
        )
        self.meetingNotesGenerationError = self.meetingNotesManager.failure(
            baseName: reference.baseName
        )
        self.calendarContext = note.calendarContext
        self.latestGoogleDocsExport = note.googleDocsExports?.last
        self.lastNoteUpdatedAt = note.updatedAt
        self.jsonURL = reference.jsonURL
        self.textURL = reference.textURL
        self.noteRepository = noteRepository
        self.noteMarkdownURL = noteRepository.markdownURL(baseName: reference.baseName)

        self.pollingTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                self.refresh()
                self.refreshNoteDocument()
                self.refreshMeetingNotesGenerationState()
            }
        }
    }

    var isDraft: Bool {
        self.snapshot.phase == .draft
    }

    var modelDisplayName: String {
        guard let modelName = self.snapshot.modelName else { return "Unknown model" }
        return WhisperModel(rawValue: modelName)?.displayName ?? modelName
    }

    var defaultMeetingNotesLanguage: MeetingNotesLanguage {
        MeetingNotesLanguage.defaultLanguage(forTranscriptLanguage: self.snapshot.language)
    }

    var canGenerateMeetingNotes: Bool {
        self.hasTranscript && !self.isDraft && !self.snapshot.excerpts.isEmpty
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

    func excerpts(matching query: String) -> [TranscriptPreviewExcerpt] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return self.snapshot.excerpts }
        return self.snapshot.excerpts.filter { excerpt in
            excerpt.text.localizedCaseInsensitiveContains(query)
                || excerpt.speaker?.localizedCaseInsensitiveContains(query) == true
        }
    }

    func refresh() {
        guard FileManager.default.fileExists(atPath: self.jsonURL.path) else {
            self.refreshError = nil
            return
        }
        do {
            let data = try Data(contentsOf: self.jsonURL)
            guard data != self.lastData else { return }
            self.snapshot = try TranscriptPreviewSnapshot(data: data)
            self.lastData = data
            self.hasTranscript = true
            self.refreshError = nil
        } catch {
            self.refreshError = error.localizedDescription
        }
    }

    func setTitle(_ title: String) {
        self.title = title
        self.scheduleNoteSave()
    }

    func setNotes(_ notes: String) {
        self.notes = notes
        self.scheduleNoteSave()
    }

    func saveNoteNow() {
        self.noteSaveTask?.cancel()
        self.noteSaveTask = nil
        self.isSavingNote = true
        do {
            let saved = try self.noteRepository.save(
                reference: self.reference,
                title: self.title,
                notes: self.notes
            )
            self.noteSaveError = nil
            self.lastSavedAt = saved.updatedAt
            self.lastNoteUpdatedAt = saved.updatedAt
            self.calendarContext = saved.calendarContext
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

    func generateMeetingNotes(language: MeetingNotesLanguage) {
        guard self.canGenerateMeetingNotes else {
            self.meetingNotesGenerationError = (
                self.isDraft || !self.hasTranscript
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
            language: language
        ) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case let .success(saved):
                self.applyGeneratedNotes(from: saved)
                self.lastNoteUpdatedAt = saved.updatedAt
                self.isGeneratingMeetingNotes = false
                self.meetingNotesGenerationError = nil
            case let .failure(message):
                self.meetingNotesGenerationError = message
                self.isGeneratingMeetingNotes = false
            }
        }
    }

    func combinedMarkdown(options: TranscriptMarkdownOptions = .default) -> String {
        var output = "# \(self.title)\n\n"
        if let context = self.calendarContext {
            output += "## Meeting\n\n"
            output += "**When:** \(context.startDate.formatted(date: .abbreviated, time: .shortened))"
            output += "–\(context.endDate.formatted(date: .omitted, time: .shortened))\n\n"
            if let organizer = context.organizer {
                output += "**Organizer:** \(organizer.displayName)\n\n"
            }
            let invitees = context.participants.filter { !$0.isCurrentUser }
            if !invitees.isEmpty {
                output += "**Invitees:** \(invitees.map(\.displayName).joined(separator: ", "))\n\n"
            }
        }
        if !self.generatedMeetingNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            output += "## Generated meeting notes\n\n\(self.generatedMeetingNotes)\n\n"
        }
        output += "## My notes\n\n\(self.notes)\n\n"
        output += "## Transcript\n\n"
        output += self.snapshot.excerpts.map { excerpt in
            TranscriptMarkdown.line(
                timestamp: excerpt.timestamp,
                speaker: excerpt.speaker,
                text: excerpt.text,
                options: options
            )
        }.joined(separator: "\n\n")
        return output
    }

    private func refreshNoteDocument() {
        guard !self.isSavingNote,
              let note = self.noteRepository.loadIfExists(baseName: self.reference.baseName),
              note.updatedAt > self.lastNoteUpdatedAt
        else {
            return
        }
        self.title = note.title
        self.notes = note.notes
        self.applyGeneratedNotes(from: note)
        self.calendarContext = note.calendarContext
        self.latestGoogleDocsExport = note.googleDocsExports?.last
        self.lastNoteUpdatedAt = note.updatedAt
    }

    private func applyGeneratedNotes(from note: TranscriptNoteDocument) {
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

    private static func historyTranscript(
        matchingBaseName baseName: String,
        paths: AppPaths
    ) -> Transcript? {
        guard let data = try? Data(contentsOf: paths.historyFile),
              let history = try? JSONDecoder().decode([String: [Transcript]].self, from: data)
        else {
            return nil
        }
        return history["transcripts"]?.first { transcript in
            URL(fileURLWithPath: transcript.transcriptPath)
                .deletingPathExtension()
                .lastPathComponent == baseName
        }
    }

    deinit {
        self.pollingTask?.cancel()
        self.noteSaveTask?.cancel()
    }
}

enum TranscriptPreviewError: LocalizedError {
    case invalidTranscript

    var errorDescription: String? {
        "The selected JSON file does not contain readable transcript segments."
    }
}
