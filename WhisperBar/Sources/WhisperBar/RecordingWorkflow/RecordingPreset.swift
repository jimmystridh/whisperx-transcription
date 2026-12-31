import Foundation

struct RecordingPreset: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var microphoneUID: String?
    var includeSystemAudio = false
    var language = TranscriptionLanguage.automatic
    var privacy = RecordingPrivacy.private
    var kind = RecordingKind.diary
    var localOnly = true
    var applyRules = false
    var workflowID: String?

    static let diary = RecordingPreset(name: "Private Diary")
    static let meeting = RecordingPreset(
        name: "Work Meeting", includeSystemAudio: true, privacy: .work, kind: .meeting, localOnly: false
    )

    func microphone(in devices: [MicrophoneDevice]) throws -> MicrophoneDevice? {
        guard let microphoneUID else { return nil }
        guard let device = devices.first(where: { $0.uid == microphoneUID }) else {
            throw MeetingRecordingError.microphoneUnavailable("Saved input for \(name)")
        }
        return device
    }

    static func validate(_ presets: [Self]) throws {
        var names = Set<String>()
        for preset in presets {
            let name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 60, !name.contains("/"), !name.contains(":"),
                  !name.hasPrefix("."), !name.hasPrefix("LocalOnly-"), !name.contains(where: \.isNewline),
                  name == preset.name, name.utf8.count <= 180,
                  names.insert(name.lowercased()).inserted else { throw PresetError.invalidName }
        }
    }

    enum PresetError: LocalizedError {
        case invalidName, localOnly, missingPolicy
        var errorDescription: String? {
            switch self {
            case .invalidName: "Choose unique short names without surrounding spaces, slashes, colons, a leading dot or the reserved LocalOnly- prefix."
            case .localOnly: "This recording is local only. Hosted processing, exports and rules are disabled."
            case .missingPolicy: "The recording policy is missing or invalid. The audio has been kept for recovery."
            }
        }
    }
}

/// Published before audio becomes visible to either the watcher or the queue.
struct RecordingIntake: Codable, Equatable, Sendable {
    let preset: RecordingPreset
    let baseName: String
    let documentID: String

    static func marker(for audio: URL) -> URL { audio.appendingPathExtension("whisperbar") }

    static func read(for audio: URL) throws -> Self? {
        let url = marker(for: audio)
        guard FileManager.default.fileExists(atPath: url.path) else {
            if audio.lastPathComponent.hasPrefix("LocalOnly-") { throw RecordingPreset.PresetError.missingPolicy }
            return nil
        }
        let intake = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard intake.baseName == (intake.baseName as NSString).lastPathComponent,
              !intake.baseName.isEmpty, !intake.baseName.hasPrefix("."),
              !audio.lastPathComponent.hasPrefix("LocalOnly-") || intake.preset.localOnly
        else { throw RecordingPreset.PresetError.missingPolicy }
        return intake
    }

    func publish(mix: URL, to destination: URL, paths: AppPaths) throws {
        let ref = TranscriptNoteReference(documentID: documentID, baseName: baseName,
                                          originalFilename: destination.lastPathComponent, paths: paths)
        try TranscriptNoteRepository(paths: paths).savePreset(preset, reference: ref)
        let marker = Self.marker(for: destination)
        try JSONEncoder().encode(self).write(to: marker, options: .withoutOverwriting)
        do {
            try FileManager.default.moveItem(at: mix, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: marker)
            throw error
        }
    }
}

extension TranscriptNoteDocument {
    var localOnly: Bool {
        recordingPreset?.localOnly == true || originalFilename.hasPrefix("LocalOnly-") || baseName.hasPrefix("LocalOnly-")
    }

    func requireExternalProcessing() throws {
        if localOnly { throw RecordingPreset.PresetError.localOnly }
    }

    func archivedAudio(paths: AppPaths) -> URL? {
        guard discardedOriginal != true else { return nil }
        let url = archivedRecordingPath.map { URL(fileURLWithPath: $0) }
            ?? paths.archive.appendingPathComponent((originalFilename as NSString).lastPathComponent)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
