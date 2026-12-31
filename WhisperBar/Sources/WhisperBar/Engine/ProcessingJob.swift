import Foundation

struct AudioFileIdentity: Codable, Equatable, Sendable {
    let size: Int
    let modified: Date
    let inode: UInt64

    init?(_ url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              let date = attributes[.modificationDate] as? Date,
              let number = attributes[.systemFileNumber] as? NSNumber else { return nil }
        self.size = size.intValue
        modified = date
        inode = number.uint64Value
    }
}

struct ProcessingJob: Codable, Identifiable, Sendable {
    enum State: String, Codable {
        case waiting, running, failed, cancelled, completed
        var active: Bool { self == .running || self == .waiting }
    }

    let id: UUID
    let sourceURL: URL
    let identity: AudioFileIdentity?
    let settings: PipelineSettings
    var historyID: String?
    var baseName: String?
    let originalFilename: String?
    let preservesSource: Bool
    var state = State.waiting
    var detail = ""
    var attempts = 0
    var updated = Date()

    init(sourceURL: URL, settings: PipelineSettings, historyID: String? = nil, baseName: String? = nil,
         originalFilename: String? = nil, preservesSource: Bool = false) {
        id = UUID()
        self.sourceURL = sourceURL.standardizedFileURL
        identity = AudioFileIdentity(sourceURL)
        self.settings = settings
        self.historyID = historyID
        self.baseName = baseName
        self.originalFilename = originalFilename
        self.preservesSource = preservesSource
    }

    var unchanged: Bool { identity != nil && identity == AudioFileIdentity(sourceURL) }
    var retryable: Bool { state == .failed || state == .cancelled }
    func isValid(in paths: AppPaths) -> Bool {
        let parent = sourceURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let expected = (preservesSource ? paths.archive : paths.incoming).resolvingSymlinksInPath().standardizedFileURL.path
        guard sourceURL.isFileURL, parent == expected else { return false }
        if let baseName {
            guard !baseName.isEmpty, !baseName.hasPrefix("."), baseName == (baseName as NSString).lastPathComponent else { return false }
        }
        return !preservesSource || (historyID != nil && baseName != nil)
    }
}

struct ProcessingJournal {
    let paths: AppPaths
    var url: URL { paths.stateDirectory.appendingPathComponent("processing-queue.json") }

    func restore() throws -> [ProcessingJob] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        var jobs = try JSONDecoder().decode([ProcessingJob].self, from: Data(contentsOf: url))
        var ids = Set<UUID>()
        var sources = Set<URL>()
        for i in jobs.indices {
            guard ids.insert(jobs[i].id).inserted, jobs[i].isValid(in: paths) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard jobs[i].state.active else { continue }
            guard jobs[i].unchanged, sources.insert(jobs[i].sourceURL).inserted else {
                jobs[i].state = .failed
                jobs[i].detail = "Audio moved, changed or is already queued. Check the original file."
                continue
            }
            if jobs[i].state == .running {
                jobs[i].state = .waiting
                jobs[i].detail = "Resuming interrupted transcription"
            }
        }
        return jobs
    }

    func save(_ jobs: [ProcessingJob]) throws {
        try FileManager.default.createDirectory(at: paths.stateDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(jobs).write(to: url, options: .atomic)
    }
}
