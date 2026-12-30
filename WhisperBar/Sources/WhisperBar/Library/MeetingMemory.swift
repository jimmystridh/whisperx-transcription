import Foundation

struct MeetingMemory: Sendable {
    var summary = ""
    var topics: [String] = []
    var decisions: [MeetingNotesDecision] = []
    var actions: [MeetingNotesActionItem] = []
    var questions: [String] = []

    init() {}

    init(_ note: TranscriptNoteDocument) {
        if let source = note.structuredNotes {
            summary = source.summary
            topics = source.discussionPoints.map(\.topic)
            decisions = source.decisions
            actions = source.actionItems
            questions = source.openQuestions
            return
        }
        var heading = ""
        for block in MeetingNotesMarkdownDocument(markdown: note.generatedNotes ?? "").blocks {
            switch block {
            case .heading(_, let text): heading = text.lowercased()
            case .paragraph(let text) where ["summary", "sammanfattning"].contains(heading):
                summary += (summary.isEmpty ? "" : "\n") + text
            case .table(let headers, let rows) where ["action", "åtgärd"].contains(headers.first?.lowercased() ?? ""):
                for row in rows where row.count >= 3 {
                    let (action, timestamp) = Self.split(row[0])
                    actions.append(.init(action: action, owner: row[1], deadline: row[2], timestamp: timestamp))
                }
            case .unorderedList(let items):
                switch heading {
                case "decisions", "beslut":
                    decisions = items.map {
                        let (text, time) = Self.split($0)
                        return .init(decision: text, rationale: "", timestamp: time)
                    }
                case "open questions", "öppna frågor": questions = items
                case "key discussion points", "viktiga diskussionspunkter":
                    topics = items.compactMap { $0.components(separatedBy: ":").first?.replacingOccurrences(of: "**", with: "") }
                default: break
                }
            default: break
            }
        }
    }

    private static func split(_ text: String) -> (String, String?) {
        guard let match = text.firstMatch(of: /\s*〔([0-9:]+)〕$/) else { return (text, nil) }
        return (String(text[..<match.range.lowerBound]), String(match.1))
    }
}

extension Transcript {
    var privacy: RecordingPrivacy { recordingClassification?.privacy ?? .uncertain }
    var recordedAt: Date? { note?.calendarContext?.startDate ?? note?.createdAt ?? completedDate }
    var reviewReason: String? {
        if !success || error != nil { return error ?? "Transcription failed" }
        if isDraft { return "Draft awaiting final transcript" }
        if note?.recordingRuleRuns?.values.contains(.failed) == true { return "Rule failed" }
        if let warning = note?.captureReport?.warnings.first, note?.reviewedCapture != true { return warning }
        if privacy == .uncertain { return "Review privacy and type" }
        if let fingerprint = note?.generatedFromTranscriptFingerprint, fingerprint != indexedFingerprint {
            return "Notes predate transcript edits"
        }
        return nil
    }

    func sourceTime(_ timestamp: String?) -> Double? {
        guard let timestamp, let fingerprint = note?.generatedFromTranscriptFingerprint,
              fingerprint == indexedFingerprint else { return nil }
        return indexedSegments.first { $0.timestamp == timestamp }?.start
    }

    var seriesKey: String {
        guard let event = note?.calendarContext else { return id }
        let link = event.meetingURL?.absoluteString.components(separatedBy: "?").first
        let identifier = link ?? (event.eventIdentifier.isEmpty ? id : event.eventIdentifier)
        return [privacy.rawValue, event.accountName, event.calendarName, identifier, event.title]
            .map { $0.lowercased() }.joined(separator: "\u{1f}")
    }
}

struct Commitment: Identifiable, Sendable {
    let transcript: Transcript
    let item: MeetingNotesActionItem
    var key: String {
        let identity = [item.action, item.owner].map {
            $0.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }.joined(separator: "\u{1f}")
        return TranscriptFingerprint.make(from: Data(identity.utf8))
    }
    var id: String { transcript.id + ":" + key }
    var done: Bool { transcript.note?.completedActions?.contains(key) == true }
    var time: Double? { transcript.sourceTime(item.timestamp) }

    @MainActor
    func setDone(_ done: Bool, repository: TranscriptNoteRepository = .init()) throws {
        guard let note = transcript.note else { return }
        let reference = TranscriptNoteReference(documentID: note.documentID, baseName: note.baseName,
                                               originalFilename: note.originalFilename, paths: repository.paths)
        try repository.update(reference) { document in
            var completed = document.completedActions ?? []
            if done { completed.insert(key) } else { completed.remove(key) }
            document.completedActions = completed
        }
    }
}

struct MeetingRecord: Identifiable, Sendable {
    let transcript: Transcript
    let memory: MeetingMemory
    let actions: [Commitment]
    let names: Set<String>
    let date: Date
    var id: String { transcript.id }

    init(_ transcript: Transcript) {
        self.transcript = transcript
        date = transcript.recordedAt ?? .distantPast
        memory = transcript.note.map(MeetingMemory.init) ?? MeetingMemory()
        var seen = Set<String>()
        actions = memory.actions.filter { !$0.action.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { Commitment(transcript: transcript, item: $0) }.filter { seen.insert($0.id).inserted }
        let context = transcript.note?.calendarContext
        let invitees = context?.participants ?? []
        var names = Set(invitees.filter { !$0.isCurrentUser && $0.attendanceStatus != .declined }.map(\.displayName))
        for segment in transcript.indexedSegments {
            guard let name = segment.speaker, !name.isEmpty, !name.uppercased().hasPrefix("SPEAKER_"),
                  !name.uppercased().hasPrefix("SPEAKER ") else { continue }
            if name.caseInsensitiveCompare("Me") != .orderedSame { names.insert(name) }
        }
        self.names = names
    }

    static func prep(for event: UpcomingCalendarEvent, in records: [Self]) -> [Self] {
        let candidates = records.filter { record in
            guard let prior = record.transcript.note?.calendarContext, prior.startDate < event.startDate,
                  prior.title.caseInsensitiveCompare(event.title) == .orderedSame else { return false }
            guard event.accountName == nil || event.accountName == prior.accountName else { return false }
            return (!event.id.isEmpty && event.id == prior.eventIdentifier)
                || (event.meetingURL != nil && event.meetingURL == prior.meetingURL && event.accountName == prior.accountName)
        }
        guard let match = candidates.max(by: { $0.date < $1.date }) else { return [] }
        return records.filter {
            $0.transcript.seriesKey == match.transcript.seriesKey &&
                ($0.transcript.note?.calendarContext?.startDate ?? .distantFuture) < event.startDate
        }.sorted { $0.date > $1.date }
    }
}
