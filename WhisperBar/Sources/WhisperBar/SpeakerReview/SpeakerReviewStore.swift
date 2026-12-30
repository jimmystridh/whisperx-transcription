import Foundation
import SwiftUI

@MainActor
final class SpeakerReviewStore: ObservableObject {
    @Published private(set) var document: ManuscriptDocument
    @Published private(set) var revision = 0
    @Published private(set) var statusMessage: String?
    @Published private(set) var undoDescription: String?

    let title: String
    let jsonURL: URL

    private let writer: ManuscriptWriter
    private var undoSnapshot: Data?
    private var renamedLabels: (old: String, new: String)?
    private let personalization: Personalization
    let invitees: Set<String>
    let privacy: RecordingPrivacy
    private(set) var microphoneLabel: String?
    private var previousMicrophoneLabel: String?

    init(fileURL: URL, fileManager: FileManager = .default, paths: AppPaths = .live,
         personalization: Personalization = .shared) throws {
        let artifacts = try TranscriptArtifacts.resolve(
            startingAt: fileURL,
            fileManager: fileManager
        )
        let data = try Data(contentsOf: artifacts.jsonURL)
        let document = try ManuscriptDocument(data: data)
        self.personalization = personalization
        let repository = TranscriptNoteRepository(paths: paths)
        let isLibraryFile = artifacts.jsonURL.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
            == paths.transcripts.standardizedFileURL
        let note = isLibraryFile ? repository.loadIfExists(baseName: artifacts.baseName) : nil
        privacy = note?.recordingClassification?.privacy ?? .uncertain
        invitees = Set((note?.calendarContext?.participants ?? []).filter {
            !$0.isCurrentUser && $0.attendanceStatus != .declined
        }.map(\.displayName))
        if let seconds = note?.captureReport?.microphoneSeconds, !seconds.isEmpty,
           let transcript = try? EditableTranscriptDocument(data: data) {
            microphoneLabel = VoiceProfile.microphoneSpeaker(transcript.segments, seconds: seconds)
        }

        self.title = artifacts.baseName
        self.jsonURL = artifacts.jsonURL
        self.writer = ManuscriptWriter(artifacts: artifacts, fileManager: fileManager)
        self.document = document
    }

    var speakers: [ManuscriptSpeaker] {
        self.document.speakers
    }

    func embedding(for label: String) -> [Float]? {
        personalization.embeddings(for: jsonURL)[label]
    }

    func suggestion(for label: String) -> String? {
        if microphoneLabel == label { return "Me" }
        guard let embedding = embedding(for: label) else { return nil }
        return VoiceProfile.suggest(embedding, profiles: personalization.profiles, scope: privacy, invitees: invitees)
    }

    var identifiedSpeakerCount: Int {
        self.speakers.count { !$0.isGeneric }
    }

    var canUndo: Bool {
        self.undoSnapshot != nil
    }

    func utterances(for speaker: String, matching query: String) -> [ManuscriptUtterance] {
        self.document.utterances(speaker: speaker, matching: query)
    }

    @discardableResult
    func renameSpeaker(_ oldLabel: String, to proposedName: String) throws -> String {
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw SpeakerReviewError.emptyName }
        guard name != oldLabel else { throw SpeakerReviewError.unchangedName }
        let existingSpeaker = self.speakers.first(where: {
            $0.label != oldLabel && $0.label.caseInsensitiveCompare(name) == .orderedSame
        })
        let resolvedName = existingSpeaker?.label ?? name

        let snapshot = try self.document.serializedData()
        var updatedDocument = self.document
        _ = try updatedDocument.renameSpeaker(from: oldLabel, to: resolvedName)
        let embeddings = personalization.embeddings(for: jsonURL)
        try self.writer.save(updatedDocument)
        renamedLabels = existingSpeaker == nil ? (oldLabel, resolvedName) : nil
        var renamed = embeddings
        if let value = renamed.removeValue(forKey: oldLabel), existingSpeaker == nil {
            renamed[resolvedName] = value
        }
        personalization.stage(renamed, for: jsonURL)
        previousMicrophoneLabel = microphoneLabel
        if microphoneLabel == oldLabel { microphoneLabel = resolvedName }
        NotificationCenter.default.post(name: .transcriptNoteDidChange, object: title)

        self.document = updatedDocument
        self.undoSnapshot = snapshot
        self.undoDescription = "Rename \(oldLabel) to \(resolvedName)"
        if existingSpeaker == nil {
            self.statusMessage = "Saved \(oldLabel) as \(resolvedName) in every transcript format."
        } else {
            self.statusMessage = "Merged \(oldLabel) into \(resolvedName) in every transcript format."
        }
        self.revision += 1
        return resolvedName
    }

    func undoLastRename() throws {
        guard let undoSnapshot = self.undoSnapshot else {
            throw SpeakerReviewError.nothingToUndo
        }

        let restoredDocument = try ManuscriptDocument(data: undoSnapshot)
        var embeddings = personalization.embeddings(for: jsonURL)
        if let renamedLabels, let value = embeddings.removeValue(forKey: renamedLabels.new) {
            embeddings[renamedLabels.old] = value
        }
        try self.writer.save(restoredDocument)
        personalization.stage(embeddings, for: jsonURL)
        microphoneLabel = previousMicrophoneLabel
        NotificationCenter.default.post(name: .transcriptNoteDidChange, object: title)
        self.document = restoredDocument
        self.undoSnapshot = nil
        self.undoDescription = nil
        self.statusMessage = "Restored the previous speaker labels."
        self.revision += 1
    }
}
