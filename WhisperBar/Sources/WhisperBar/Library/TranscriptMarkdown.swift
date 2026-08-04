import Foundation

struct TranscriptMarkdownOptions: Equatable, Sendable {
    var includeTimestamps: Bool
    var includeSpeakers: Bool

    static let `default` = TranscriptMarkdownOptions(
        includeTimestamps: false,
        includeSpeakers: true
    )

    static let includeTimestampsKey = "markdownCopyIncludesTimestamps"
    static let includeSpeakersKey = "markdownCopyIncludesSpeakers"
}

enum TranscriptMarkdown {
    static func meetingSection(_ context: CalendarMeetingContext) -> String {
        var output = "## Meeting\n\n"
        output += "**When:** \(context.startDate.formatted(date: .abbreviated, time: .shortened))"
        output += "–\(context.endDate.formatted(date: .omitted, time: .shortened))\n\n"
        output += "**Calendar:** \(context.calendarName)\n\n"
        if let meetingURL = context.meetingURL {
            output += "**Join:** \(meetingURL.absoluteString)\n\n"
        }
        if let organizer = context.organizer {
            output += "**Organizer:** \(organizer.displayName)\n\n"
        }
        let invitees = context.participants.filter { !$0.isCurrentUser }
        if !invitees.isEmpty {
            output += "**Invitees:** \(invitees.map(\.displayName).joined(separator: ", "))\n\n"
        }
        return output
    }

    static func line(
        timestamp: String,
        speaker: String?,
        text: String,
        options: TranscriptMarkdownOptions
    ) -> String {
        let speaker = options.includeSpeakers ? speaker : nil
        return switch (options.includeTimestamps, speaker) {
        case (true, let speaker?): "**\(timestamp) — \(speaker):** \(text)"
        case (true, nil): "**\(timestamp)** \(text)"
        case (false, let speaker?): "**\(speaker):** \(text)"
        case (false, nil): text
        }
    }
}
