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
