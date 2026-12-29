import Foundation

@MainActor
final class AutomaticMeetingNotesCoordinator {
    var onNotesChanged: (() -> Void)?
    var onFailure: ((String) -> Void)?

    private let paths: AppPaths
    private let generationManager: MeetingNotesGenerationManager

    init(
        paths: AppPaths = .live,
        generationManager: MeetingNotesGenerationManager = .shared
    ) {
        self.paths = paths
        self.generationManager = generationManager
    }

    init(
        paths: AppPaths,
        generator: any MeetingNotesGenerating
    ) {
        self.paths = paths
        self.generationManager = MeetingNotesGenerationManager(
            paths: paths,
            generator: generator
        )
    }

    func generateIfNeeded(for transcript: Transcript) {
        guard transcript.success,
              !transcript.isDraft,
              let reference = self.reference(for: transcript),
              self.needsGeneration(reference: reference)
        else {
            return
        }

        let language = MeetingNotesLanguage.defaultLanguage(
            forTranscriptLanguage: transcript.language
        )
        self.generationManager.generate(
            reference: reference,
            language: language
        ) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .success:
                self.onNotesChanged?()
            case let .failure(message):
                self.onFailure?(message)
            }
        }
    }

    private func reference(for transcript: Transcript) -> TranscriptNoteReference? {
        guard let artifacts = try? TranscriptArtifacts.resolve(
            startingAt: URL(fileURLWithPath: transcript.transcriptPath)
        ) else {
            return nil
        }
        return TranscriptNoteReference(transcript: transcript, artifacts: artifacts)
    }

    private func needsGeneration(reference: TranscriptNoteReference) -> Bool {
        let repository = TranscriptNoteRepository(paths: self.paths)
        guard let note = try? repository.load(reference: reference), !note.localOnly,
              note.recordingPreset == nil || note.recordingClassification?.kind == .meeting else { return false }
        guard let generatedFingerprint = note.generatedFromTranscriptFingerprint
        else {
            return true
        }
        return TranscriptFingerprint.make(from: reference.jsonURL) != generatedFingerprint
    }
}
