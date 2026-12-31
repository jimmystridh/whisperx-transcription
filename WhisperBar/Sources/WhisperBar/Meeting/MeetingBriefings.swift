import Foundation

struct MeetingBriefing: Identifiable, Sendable {
    let event: UpcomingCalendarEvent
    let scope: RecordingPrivacy
    let summary: String
    let questions: [String]
    let openCount: Int
    let decisions: [String]
    var id: String { event.occurrenceKey }

    init?(event: UpcomingCalendarEvent, records: [MeetingRecord]) {
        guard event.attendanceStatus.shouldNotify else { return nil }
        let prior = MeetingRecord.prep(for: event, in: records)
        guard let last = prior.first(where: { $0.transcript.note?.generatedNotes != nil }) else { return nil }
        self.event = event
        scope = last.transcript.privacy
        summary = last.memory.summary
        let open = prior.flatMap(\.actions).filter { !$0.done }
        openCount = open.count
        let sv = last.transcript.note?.generatedNotesLanguage == .swedish ||
            (last.transcript.note?.generatedNotesLanguage == nil && last.transcript.language.hasPrefix("sv"))
        var points = Array(last.memory.questions.prefix(3))
        var seen = Set(points)
        for action in open.prefix(4) {
            let item = action.item
            let owner = item.owner.isEmpty || item.owner == "—" ? "" : item.owner + ": "
            let deadline = item.deadline.isEmpty || item.deadline == "—" ? "" : " (\(item.deadline))"
            let point = (sv ? "Följ upp" : "Check progress") + " — \(owner)\(item.action)\(deadline)"
            if seen.insert(point).inserted { points.append(point) }
        }
        var seenDecisions = Set<String>()
        decisions = Array(prior.flatMap(\.memory.decisions).map(\.decision)
            .filter { !$0.isEmpty && seenDecisions.insert($0).inserted }.prefix(4))
        if let latest = decisions.first {
            points.append((sv ? "Gäller beslutet fortfarande?" : "Does this decision still stand?") + " " + latest)
        }
        questions = points
    }
}

actor BriefingArchive {
    private let paths: AppPaths
    private var cache: [URL: (Date, MeetingRecord)] = [:]
    init(paths: AppPaths = .live) { self.paths = paths }

    func prepare(events: [UpcomingCalendarEvent]) throws -> [MeetingBriefing] {
        guard !events.isEmpty else { cache.removeAll(); return [] }
        let repository = TranscriptNoteRepository(paths: paths)
        let urls = (try? FileManager.default.contentsOfDirectory(at: paths.transcriptNotes,
            includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        var updated: [URL: (Date, MeetingRecord)] = [:]
        for url in urls where url.lastPathComponent.hasSuffix(".note.json") {
            try Task.checkCancellation()
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
            let name = String(url.lastPathComponent.dropLast(".note.json".count))
            let json = paths.transcripts.appendingPathComponent("formats/\(name).json")
            guard FileManager.default.fileExists(atPath: json.path) else { continue }
            if let entry = cache[url], entry.0 == date { updated[url] = entry; continue }
            guard let note = repository.loadIfExists(baseName: name), let context = note.calendarContext,
                  note.generatedNotes != nil, note.baseName == name else { continue }
            let item = Transcript(id: note.documentID, originalFilename: note.originalFilename,
                                  transcriptPath: json.path, completedAt: context.startDate.ISO8601Format(),
                                  durationSeconds: 0, language: note.generatedNotesLanguage?.rawValue ?? "",
                                  speakerCount: 0, success: true, error: nil)
                .applying(note: note, markdownURL: repository.markdownURL(baseName: name))
            updated[url] = (date, MeetingRecord(item))
        }
        cache = updated
        let records = updated.values.map(\.1)
        return events.compactMap { MeetingBriefing(event: $0, records: records) }
    }
}

@MainActor
final class MeetingBriefings: ObservableObject {
    static let shared = MeetingBriefings()
    @Published private(set) var upcoming: [MeetingBriefing] = []
    private let archive = BriefingArchive()
    private var work: Task<Void, Never>?

    func refresh(events: [UpcomingCalendarEvent], now: Date, leadMinutes: Int) {
        work?.cancel()
        let due = events.filter {
            $0.attendanceStatus.shouldNotify && $0.startDate <= now.addingTimeInterval(Double(leadMinutes) * 60)
                && $0.endDate > now
        }
        upcoming.removeAll { !due.contains($0.event) }
        work = Task {
            if let result = try? await archive.prepare(events: due), !Task.isCancelled { upcoming = result }
        }
    }
}
