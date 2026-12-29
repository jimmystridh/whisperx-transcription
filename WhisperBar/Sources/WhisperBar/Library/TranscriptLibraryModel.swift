import Foundation

enum TranscriptLibraryFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case withNotes
    case drafts
    case failed

    var id: String { self.rawValue }

    var displayName: String {
        switch self {
        case .all: "All"
        case .withNotes: "Notes"
        case .drafts: "Drafts"
        case .failed: "Failed"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "tray.full"
        case .withNotes: "note.text"
        case .drafts: "bolt.fill"
        case .failed: "exclamationmark.triangle"
        }
    }

    func matches(_ transcript: Transcript) -> Bool {
        switch self {
        case .all: true
        case .withNotes: transcript.hasMeetingNotes
        case .drafts: transcript.isDraft
        case .failed: !transcript.success
        }
    }
}

struct TranscriptLibrarySection: Identifiable, Sendable {
    let title: String
    let transcripts: [Transcript]

    var id: String { self.title }
}

enum TranscriptLibraryOrganizer {
    static func apply(
        _ transcripts: [Transcript],
        query: String,
        filter: TranscriptLibraryFilter,
        privacy: RecordingPrivacy? = nil,
        kind: RecordingKind? = nil,
        language: String? = nil,
        since: Date? = nil
    ) -> [Transcript] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return transcripts.filter { transcript in
            filter.matches(transcript)
                && (privacy == nil || (transcript.recordingClassification?.privacy ?? .uncertain) == privacy)
                && (kind == nil || transcript.recordingClassification?.kind == kind)
                && (language == nil || transcript.language == language)
                && (since.map { (transcript.completedDate ?? .distantPast) >= $0 } ?? true)
                && (query.isEmpty || self.matches(transcript, query: query))
        }
    }

    static func matches(_ transcript: Transcript, query: String) -> Bool {
        transcript.displayName.localizedCaseInsensitiveContains(query)
            || transcript.sourceDisplayName.localizedCaseInsensitiveContains(query)
            || transcript.originalFilename.localizedCaseInsensitiveContains(query)
            || transcript.manualNotes.localizedCaseInsensitiveContains(query)
            || transcript.generatedMeetingNotes.localizedCaseInsensitiveContains(query)
            || transcript.participantNames.localizedCaseInsensitiveContains(query)
            || transcript.searchText.localizedCaseInsensitiveContains(query)
    }

    static func sections(
        from transcripts: [Transcript],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [TranscriptLibrarySection] {
        var orderedTitles: [String] = []
        var buckets: [String: [Transcript]] = [:]

        for transcript in transcripts {
            let title = self.sectionTitle(
                for: transcript.completedDate,
                now: now,
                calendar: calendar
            )
            if buckets[title] == nil {
                orderedTitles.append(title)
            }
            buckets[title, default: []].append(transcript)
        }

        return orderedTitles.map { title in
            TranscriptLibrarySection(title: title, transcripts: buckets[title] ?? [])
        }
    }

    static func sectionTitle(
        for date: Date?,
        now: Date,
        calendar: Calendar
    ) -> String {
        guard let date else { return "Undated" }
        if calendar.isDate(date, inSameDayAs: now) {
            return "Today"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday)
        {
            return "Yesterday"
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) {
            return "This Week"
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .month) {
            return "This Month"
        }

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year)
            ? "MMMM"
            : "MMMM yyyy"
        return formatter.string(from: date)
    }

    static func summary(of transcripts: [Transcript]) -> String {
        let count = transcripts.count
        let totalSeconds = transcripts.reduce(0) { $0 + $1.durationSeconds }
        let hours = Int(totalSeconds) / 3600
        let minutes = (Int(totalSeconds) % 3600) / 60
        let duration = hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
        return "\(count) transcript\(count == 1 ? "" : "s") · \(duration) recorded"
    }
}
