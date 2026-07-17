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

    init(fileURL: URL, fileManager: FileManager = .default) throws {
        let artifacts = try TranscriptArtifacts.resolve(
            startingAt: fileURL,
            fileManager: fileManager
        )
        let document = try ManuscriptDocument(data: Data(contentsOf: artifacts.jsonURL))

        self.title = artifacts.baseName
        self.jsonURL = artifacts.jsonURL
        self.writer = ManuscriptWriter(artifacts: artifacts, fileManager: fileManager)
        self.document = document
    }

    var speakers: [ManuscriptSpeaker] {
        self.document.speakers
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
        try self.writer.save(updatedDocument)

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
        try self.writer.save(restoredDocument)
        self.document = restoredDocument
        self.undoSnapshot = nil
        self.undoDescription = nil
        self.statusMessage = "Restored the previous speaker labels."
        self.revision += 1
    }
}
