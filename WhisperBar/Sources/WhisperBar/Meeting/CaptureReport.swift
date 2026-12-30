import Foundation

struct CaptureLink: Codable {
    let documentID: String
    let baseName: String
    let filename: String

    init(reference: TranscriptNoteReference, filename: String? = nil) {
        documentID = reference.documentID
        baseName = reference.baseName
        self.filename = filename ?? reference.originalFilename
    }

    static func read(for url: URL, repository: TranscriptNoteRepository) throws -> Self? {
        let marker = url.appendingPathExtension("capture")
        guard FileManager.default.fileExists(atPath: marker.path) else { return nil }
        let link = try JSONDecoder().decode(Self.self, from: Data(contentsOf: marker))
        guard link.baseName == (link.baseName as NSString).lastPathComponent, !link.baseName.hasPrefix("."),
              let note = repository.loadIfExists(baseName: link.baseName),
              note.documentID == link.documentID, note.recordingPreset == nil, note.captureReport != nil,
              note.archivedRecordingPath == nil, note.discardedOriginal == nil,
              !note.localOnly, link.filename == url.lastPathComponent
        else { throw RecordingPreset.PresetError.missingPolicy }
        return link
    }

    func publish(mix: URL, destination: URL) throws {
        let marker = destination.appendingPathExtension("capture")
        try JSONEncoder().encode(self).write(to: marker, options: .withoutOverwriting)
        do { try FileManager.default.moveItem(at: mix, to: destination) }
        catch {
            try? FileManager.default.removeItem(at: marker)
            throw error
        }
    }
}

enum AudioRetention: String, Codable, CaseIterable, Sendable {
    case mix = "Mixed audio"
    case tracks = "Mix + separate tracks"
    case transcript = "Transcript only"

    static func key(_ kind: RecordingKind) -> String { "capture.retention." + kind.rawValue }

    static func policy(for kind: RecordingKind, defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key(kind)).flatMap(Self.init(rawValue:)) ?? .mix
    }
}

struct CaptureTimeline: Sendable {
    let start: Date
    private(set) var pausedAt: Date?
    private(set) var excluded: TimeInterval = 0

    mutating func toggle(at time: Date) {
        if let pausedAt {
            excluded += max(0, time.timeIntervalSince(pausedAt))
            self.pausedAt = nil
        } else {
            pausedAt = time
        }
    }

    func elapsed(at time: Date) -> TimeInterval {
        max(0, (pausedAt ?? time).timeIntervalSince(start) - excluded)
    }
}

struct CaptureReport: Codable, Equatable, Sendable {
    let retention: AudioRetention
    var bookmarks: [Double] = []
    var warnings: [String] = []
    var tracks: [URL] = []
    var microphoneSeconds: Set<Int> = []
    private var systemSeconds: Set<Int> = []
    private var micPeaks = 0
    private var systemPeaks = 0

    init(retention: AudioRetention) { self.retention = retention }

    mutating func warn(_ warning: String) {
        if !warnings.contains(warning) { warnings.append(warning) }
    }

    mutating func measure(_ levels: MeetingAudioLevels, elapsed: Double) {
        if levels.systemAmplitude >= 0.999 { systemPeaks += 1 }
        if levels.microphoneAmplitude >= 0.999 { micPeaks += 1 }
        let second = Int(elapsed)
        if levels.systemAmplitude > 0.005 {
            systemSeconds.insert(second)
            microphoneSeconds.remove(second)
        } else if levels.microphoneAmplitude > 0.015, !systemSeconds.contains(second) {
            microphoneSeconds.insert(second)
        }
    }

    mutating func finish(system: Bool, micAudible: Bool, systemAudible: Bool, interrupted: Bool) {
        if interrupted { warn("Capture was interrupted. Check the end of the recording.") }
        if !micAudible { warn("Microphone audio is missing or silent.") }
        if system && !systemAudible { warn("System audio is missing or silent.") }
        if micPeaks >= 3 { warn("Possible clipping on the microphone.") }
        if systemPeaks >= 3 { warn("Possible clipping on system audio.") }
        systemSeconds.removeAll()
    }

    mutating func retain(_ parts: [CapturedMeetingAudioPart], paths: AppPaths) throws {
        guard retention == .tracks else { return }
        let folder = paths.archive.appendingPathComponent("Tracks/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            for part in parts {
                let url = folder.appendingPathComponent(part.url.lastPathComponent)
                try FileManager.default.copyItem(at: part.url, to: url)
                tracks.append(url)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            tracks = []
            throw error
        }
    }
}
