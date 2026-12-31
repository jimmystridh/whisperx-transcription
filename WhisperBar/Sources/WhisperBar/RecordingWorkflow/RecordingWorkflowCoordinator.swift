import Foundation

enum RecordingRuleRun: String, Codable, Sendable {
    case started, completed, failed
}

struct RecordingRuleReceipt: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    let rule: RecordingRule
    let time: Date
    let result: RecordingRuleRun
    let output: URL?
    let message: String?
}

@MainActor
final class RecordingWorkflowCoordinator {
    static let shared = RecordingWorkflowCoordinator(paths: .live)

    private let repository: TranscriptNoteRepository
    private let classificationService: RecordingClassificationService
    private let notesManager: MeetingNotesGenerationManager
    private let executor: RecordingRuleExecutor
    private var activeRecordings: Set<URL> = []

    init(
        paths: AppPaths,
        classifier: any RecordingClassifying = LunaRecordingClassifier(),
        notesManager: MeetingNotesGenerationManager = .shared
    ) {
        self.repository = TranscriptNoteRepository(paths: paths)
        self.classificationService = RecordingClassificationService(classifier: classifier)
        self.notesManager = notesManager
        self.executor = RecordingRuleExecutor(paths: paths)
    }

    func classify(reference: TranscriptNoteReference) async throws -> TranscriptNoteDocument {
        try self.begin(reference)
        defer { self.activeRecordings.remove(reference.jsonURL) }
        return try await self.classificationService.classify(reference: reference, repository: self.repository)
    }

    func processNewRecording(
        reference: TranscriptNoteReference,
        archivedURL: URL?,
        language: MeetingNotesLanguage,
        automaticallyGenerateNotes: Bool,
        classify: Bool = true
    ) async throws {
        try self.begin(reference)
        defer { self.activeRecordings.remove(reference.jsonURL) }
        var note = try repository.load(reference: reference)
        guard !note.localOnly else { return }
        var failures: [String] = []
        if classify {
            do {
                note = try await classificationService.classify(reference: reference, repository: repository)
            } catch {
                guard note.recordingPreset != nil, !(error is CancellationError) else { throw error }
                failures.append(error.localizedDescription)
            }
        }
        if automaticallyGenerateNotes, note.recordingClassification != nil,
           try NoteWorkflows.load(paths: repository.paths).allowsAutomatic(note) {
            do {
                try await self.ensureNotes(reference: reference, language: language)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        do {
            if note.recordingPreset?.applyRules ?? true {
                _ = try await self.runRules(reference: reference, archivedURL: archivedURL, language: language)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            failures.append(error.localizedDescription)
        }
        if !failures.isEmpty { throw RecordingWorkflowError.ruleFailures(failures) }
    }

    func applyRules(
        reference: TranscriptNoteReference,
        language: MeetingNotesLanguage,
        preview: [RecordingRule]? = nil,
        retry: RecordingRule? = nil
    ) async throws -> String {
        try self.begin(reference)
        defer { self.activeRecordings.remove(reference.jsonURL) }
        let note = try self.repository.load(reference: reference)
        try note.requireExternalProcessing()
        return try await runRules(reference: reference, archivedURL: note.archivedAudio(paths: repository.paths),
                                  language: language, preview: preview, retry: retry)
    }

    private func begin(_ reference: TranscriptNoteReference) throws {
        guard self.activeRecordings.insert(reference.jsonURL).inserted else {
            throw RecordingWorkflowError.busy
        }
    }

    private func runRules(
        reference: TranscriptNoteReference,
        archivedURL: URL?,
        language: MeetingNotesLanguage,
        preview: [RecordingRule]? = nil,
        retry: RecordingRule? = nil
    ) async throws -> String {
        let note = try self.repository.load(reference: reference)
        try note.requireExternalProcessing()
        guard let classification = note.recordingClassification, classification.privacy != .uncertain else {
            return "Choose Private or Work before applying rules."
        }
        let matches = try RecordingRuleSet.load(paths: self.repository.paths).filter { $0.matches(classification) }
        if let preview, preview != matches { throw RecordingWorkflowError.changed }
        if let retry, !matches.contains(retry) { throw RecordingWorkflowError.changed }
        guard !matches.isEmpty else { return "No recording rules matched." }

        var completed = 0
        var skipped = 0
        var failures: [String] = []
        for rule in matches where retry == nil || rule == retry {
            do {
                try Task.checkCancellation()
                var latest = try self.repository.load(reference: reference)
                let previous = latest.recordingRuleRuns?[rule.id]
                guard retry == nil ? previous == nil : (previous == .failed || previous == .started) else {
                    skipped += 1
                    continue
                }
                guard let current = latest.recordingClassification, rule.matches(current) else { continue }
                try self.repository.recordAttempt(reference: reference, rule: rule, result: .started)
                let output: URL?
                do {
                    if rule.requiresGeneratedNotes {
                        try await self.ensureNotes(reference: reference, language: language)
                        latest = try self.repository.load(reference: reference)
                    }
                    guard latest.recordingClassification == current else { throw RecordingWorkflowError.changed }
                    output = try await self.executor.execute(rule, context: RecordingRuleContext(
                        classification: current, reference: reference, recordingURL: archivedURL, note: latest
                    ))
                } catch {
                    try? repository.recordAttempt(reference: reference, rule: rule, result: .failed,
                                                  message: error.localizedDescription)
                    throw error
                }
                try repository.recordAttempt(reference: reference, rule: rule, result: .completed, output: output)
                completed += 1
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.append("\(rule.name): \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty { throw RecordingWorkflowError.ruleFailures(failures) }
        if completed == 0, skipped == 0 { return "The classification changed before rules could run." }
        let summary = "Applied \(completed) recording \(completed == 1 ? "rule" : "rules")."
        return skipped == 0 ? summary : "\(summary) \(skipped) previously attempted."
    }

    private func ensureNotes(reference: TranscriptNoteReference, language: MeetingNotesLanguage) async throws {
        let note = try self.repository.load(reference: reference)
        if let fingerprint = note.generatedFromTranscriptFingerprint,
           fingerprint == TranscriptFingerprint.make(from: reference.jsonURL),
           note.generatedNotes?.isEmpty == false { return }
        let outcome = await withCheckedContinuation { continuation in
            self.notesManager.generate(reference: reference, language: language) { outcome in
                continuation.resume(returning: outcome)
            }
        }
        if case let .failure(message) = outcome { throw RecordingWorkflowError.notesFailed(message) }
    }
}

private enum RecordingWorkflowError: LocalizedError {
    case changed
    case busy
    case ruleFailures([String])
    case notesFailed(String)

    var errorDescription: String? {
        switch self {
        case .changed: "The recording or rules changed. Review the current actions before applying them."
        case .busy: "This recording already has a workflow in progress."
        case let .ruleFailures(messages): messages.joined(separator: "\n")
        case let .notesFailed(message): "Generated notes are unavailable. \(message)"
        }
    }
}
