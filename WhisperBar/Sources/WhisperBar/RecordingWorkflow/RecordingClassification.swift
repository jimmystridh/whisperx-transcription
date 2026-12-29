import Foundation

enum RecordingPrivacy: String, Codable, CaseIterable, Identifiable, Sendable {
    case `private`, work, uncertain

    var id: String { self.rawValue }

    var displayName: String {
        switch self {
        case .private: "Private"
        case .work: "Work"
        case .uncertain: "Needs Review"
        }
    }
}

enum RecordingKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case diary, meeting, other

    var id: String { self.rawValue }

    var displayName: String { self.rawValue.capitalized }
}

struct RecordingClassification: Codable, Equatable, Sendable {
    let title: String
    let privacy: RecordingPrivacy
    let kind: RecordingKind

    var normalized: Self {
        let title = self.title.components(separatedBy: .whitespacesAndNewlines.union(.controlCharacters))
            .filter { !$0.isEmpty }.joined(separator: " ")
        return Self(title: String(title.prefix(100)), privacy: self.privacy, kind: self.kind)
    }
}

struct RecordingClassificationService: Sendable {
    let classifier: any RecordingClassifying

    init(classifier: any RecordingClassifying = LunaRecordingClassifier()) {
        self.classifier = classifier
    }

    @MainActor
    func classify(reference: TranscriptNoteReference, repository: TranscriptNoteRepository) async throws -> TranscriptNoteDocument {
        let data = try Data(contentsOf: reference.jsonURL)
        let fingerprint = TranscriptFingerprint.make(from: data)
        let snapshot = try TranscriptPreviewSnapshot(data: data)
        guard snapshot.phase == .final else { throw MeetingNotesGenerationError.finalTranscriptRequired }
        let transcript = snapshot.excerpts.map(\.text).joined(separator: "\n")
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MeetingNotesGenerationError.emptyTranscript
        }
        let note = try repository.load(reference: reference)
        try note.requireExternalProcessing()
        let result = try await self.classifier.classify(
            transcript: transcript,
            language: snapshot.language,
            calendarTitle: note.calendarContext?.title
        )
        try Task.checkCancellation()
        guard TranscriptFingerprint.make(from: reference.jsonURL) == fingerprint else {
            throw MeetingNotesGenerationError.transcriptChanged
        }
        let saved = try repository.saveRecordingClassification(reference: reference, classification: result)
        NotificationCenter.default.post(name: .transcriptNoteDidChange, object: reference.baseName)
        return saved
    }
}
