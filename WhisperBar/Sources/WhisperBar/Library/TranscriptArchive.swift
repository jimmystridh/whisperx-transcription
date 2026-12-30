import Foundation

/// The shared history file is a rolling queue. The library is rebuilt from the actual documents.
actor TranscriptArchive {
    private struct Entry {
        let modified: Date
        let transcript: Transcript
    }

    private var cache: [URL: Entry] = [:]
    private var lastScan: Date?
    private var lastChanges: [Date?] = []
    private let paths: AppPaths

    init(paths: AppPaths) { self.paths = paths }

    func meetingRecords(for entries: [Transcript]) -> [MeetingRecord] {
        entries.filter { $0.success && !$0.isDraft }.map(MeetingRecord.init).sorted { $0.date > $1.date }
    }

    func load(recent: [Transcript], force: Bool = false) -> [Transcript]? {
        let formats = paths.transcripts.appendingPathComponent("formats", isDirectory: true)
        let changes = [paths.historyFile, paths.transcripts, formats, paths.transcriptNotes].map(Self.modified)
        if !force, changes == lastChanges, let lastScan, Date().timeIntervalSince(lastScan) < 60 { return nil }
        lastChanges = changes
        lastScan = .now
        let repository = TranscriptNoteRepository(paths: paths)
        var catalog: [String: URL] = [:]
        for folder in [paths.transcripts, formats] {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles
            )) ?? []
            for url in files where url.pathExtension == "json" || (folder == paths.transcripts && url.pathExtension == "txt") {
                let name = url.deletingPathExtension().lastPathComponent
                if url.pathExtension == "json" || catalog[name] == nil { catalog[name] = url }
            }
        }
        let originals = (try? FileManager.default.contentsOfDirectory(atPath: paths.archive.path)) ?? []
        let byName = Dictionary(grouping: originals) { ($0 as NSString).deletingPathExtension }
        var liveCache: [URL: Entry] = [:]
        var results: [Transcript] = []
        var ids = Set<String>()
        func append(_ item: Transcript, name: String) {
            guard ids.insert(item.id).inserted else { return }
            if !name.isEmpty, let note = repository.loadIfExists(baseName: name) {
                results.append(item.applying(note: note, markdownURL: repository.markdownURL(baseName: name)))
            } else {
                results.append(item)
            }
        }
        func indexed(_ url: URL, name: String) -> Transcript? {
            guard let date = Self.modified(url) else { return nil }
            if let entry = cache[url], entry.modified == date {
                liveCache[url] = entry
                return entry.transcript
            }
            let matches = byName[name] ?? []
            guard let item = Self.read(url, paths: paths, archivedName: matches.count == 1 ? matches.first : nil) else { return nil }
            liveCache[url] = Entry(modified: date, transcript: item)
            return item
        }
        for var item in recent {
            let name = item.transcriptPath.isEmpty ? "" : TranscriptHistoryIndex.baseName(ofTranscriptAt: item.transcriptPath)
            if let url = catalog.removeValue(forKey: name) {
                if let index = indexed(url, name: name) {
                    item.searchText = index.searchText
                    item.indexedSegments = index.indexedSegments
                    item.indexedFingerprint = index.indexedFingerprint
                }
            }
            append(item, name: name)
        }
        for (name, url) in catalog {
            if let item = indexed(url, name: name) { append(item, name: name) }
        }
        cache = liveCache
        var dated: [(Date, Transcript)] = results.map { ($0.completedDate ?? Date.distantPast, $0) }
        dated.sort { left, right in
            if left.0 == right.0 { return left.1.id < right.1.id }
            return left.0 > right.0
        }
        return dated.map { $0.1 }
    }

    private static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    static func read(_ url: URL, paths: AppPaths, archivedName: String? = nil) -> Transcript? {
        let name = url.deletingPathExtension().lastPathComponent
        let note = TranscriptNoteRepository(paths: paths).loadIfExists(baseName: name)
        let document: EditableTranscriptDocument?
        let text: String
        var fingerprint: String?
        if url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url), let parsed = try? EditableTranscriptDocument(data: data) else { return nil }
            document = parsed
            fingerprint = TranscriptFingerprint.make(from: data)
            text = parsed.segments.map { ($0.speaker ?? "") + " " + $0.text }.joined(separator: "\n")
        } else {
            guard let plain = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            document = nil
            text = plain
        }
        let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
        let date = note?.createdAt ?? created ?? modified(url) ?? .distantPast
        let txt = paths.transcripts.appendingPathComponent("\(name).txt")
        let duration = document?.root["audioDuration"] as? Double ?? document?.root["duration"] as? Double
            ?? document?.segments.last?.end ?? 0
        var item = Transcript(
            id: note?.documentID ?? "archive:\(name)",
            originalFilename: note?.originalFilename ?? archivedName ?? url.lastPathComponent,
            transcriptPath: FileManager.default.fileExists(atPath: txt.path) ? txt.path : url.path,
            completedAt: date.ISO8601Format(), durationSeconds: duration,
            language: document?.root["language"] as? String ?? "",
            speakerCount: document?.orderedSpeakers.count ?? 0,
            success: true, error: nil, transcriptPhase: document?.phase ?? .final, modelName: document?.modelName
        )
        item.searchText = text
        item.indexedSegments = document?.segments ?? []
        item.indexedFingerprint = fingerprint
        return item
    }
}
