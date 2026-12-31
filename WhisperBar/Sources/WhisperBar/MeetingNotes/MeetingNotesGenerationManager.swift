import Foundation

enum MeetingNotesGenerationOutcome: Sendable {
    case success(TranscriptNoteDocument)
    case failure(String)
}

@MainActor
final class MeetingNotesGenerationManager {
    static let shared = MeetingNotesGenerationManager()

    private let service: MeetingNotesService
    private var tasks: [String: Task<Void, Never>] = [:]
    private var completions: [String: [(MeetingNotesGenerationOutcome) -> Void]] = [:]
    private var failures: [String: String] = [:]

    init(
        paths: AppPaths = .live,
        generator: any MeetingNotesGenerating = CodexMeetingNotesGenerator()
    ) {
        self.service = MeetingNotesService(paths: paths, generator: generator)
    }

    func isGenerating(baseName: String) -> Bool {
        self.tasks[baseName] != nil
    }

    func failure(baseName: String) -> String? {
        self.failures[baseName]
    }

    func generate(
        reference: TranscriptNoteReference,
        language: MeetingNotesLanguage,
        workflowID: String? = nil,
        completion: ((MeetingNotesGenerationOutcome) -> Void)? = nil
    ) {
        let key = reference.baseName
        if let completion {
            self.completions[key, default: []].append(completion)
        }
        guard self.tasks[key] == nil else {
            return
        }

        self.failures[key] = nil
        let service = self.service
        self.tasks[key] = Task { @MainActor [weak self] in
            let outcome: MeetingNotesGenerationOutcome
            do {
                let document = try await service.generate(
                    reference: reference,
                    language: language,
                    workflowID: workflowID
                )
                outcome = .success(document)
            } catch is CancellationError {
                outcome = .failure("Meeting note generation was cancelled.")
            } catch {
                outcome = .failure(error.localizedDescription)
            }

            guard let self else { return }
            self.finish(outcome, reference: reference)
        }
        NotificationCenter.default.post(
            name: .meetingNotesGenerationDidChange,
            object: key
        )
    }

    private func finish(
        _ outcome: MeetingNotesGenerationOutcome,
        reference: TranscriptNoteReference
    ) {
        let key = reference.baseName
        self.tasks[key] = nil
        switch outcome {
        case .success:
            self.failures[key] = nil
            NotificationCenter.default.post(
                name: .transcriptNoteDidChange,
                object: key
            )
        case let .failure(message):
            self.failures[key] = message
        }
        NotificationCenter.default.post(
            name: .meetingNotesGenerationDidChange,
            object: key
        )
        let completions = self.completions.removeValue(forKey: key) ?? []
        completions.forEach { $0(outcome) }
    }

    deinit {
        self.tasks.values.forEach { $0.cancel() }
    }
}

extension Notification.Name {
    static let meetingNotesGenerationDidChange = Notification.Name(
        "MeetingNotesGenerationDidChange"
    )
}
