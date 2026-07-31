import Foundation

struct EditableTranscriptSegment: Identifiable, Hashable, Sendable {
    let id: Int
    let start: Double
    let end: Double
    let text: String
    let speaker: String?

    var timestamp: String {
        let totalSeconds = max(0, Int(self.start))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }
}

struct EditableTranscriptDocument: TranscriptFormatConvertible {
    private(set) var root: [String: Any]
    private(set) var segments: [EditableTranscriptSegment]

    init(data: Data) throws {
        let object = try? JSONSerialization.jsonObject(with: data)
        guard let root = object as? [String: Any], root["segments"] is [Any] else {
            throw TranscriptEditError.invalidTranscript
        }
        self.root = root
        self.segments = Self.readSegments(from: root)
    }

    var phase: TranscriptPhase {
        (self.root["transcriptPhase"] as? String)
            .flatMap(TranscriptPhase.init(rawValue:))
            ?? .final
    }

    var modelName: String? {
        self.root["modelName"] as? String
    }

    var orderedSpeakers: [String] {
        var seen = Set<String>()
        return self.segments.compactMap { segment in
            guard let speaker = segment.speaker, seen.insert(speaker).inserted else {
                return nil
            }
            return speaker
        }
    }

    mutating func updateText(segmentID: Int, to proposedText: String) throws {
        let text = proposedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw TranscriptEditError.emptyText }
        guard var rawSegments = self.root["segments"] as? [Any],
              rawSegments.indices.contains(segmentID),
              var segment = rawSegments[segmentID] as? [String: Any]
        else {
            throw TranscriptEditError.segmentNotFound
        }

        segment["text"] = text
        rawSegments[segmentID] = segment
        self.root["segments"] = rawSegments
        self.segments = Self.readSegments(from: self.root)
    }

    func serializedData() throws -> Data {
        try JSONSerialization.data(
            withJSONObject: self.root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    func transcriptionResult() -> AppTranscriptionResult {
        let segments = (self.root["segments"] as? [Any] ?? []).compactMap { value -> AppTranscriptionSegment? in
            guard let segment = value as? [String: Any],
                  let start = Self.double(segment["start"]),
                  let end = Self.double(segment["end"]),
                  let text = segment["text"] as? String
            else {
                return nil
            }

            let words = (segment["words"] as? [Any] ?? []).compactMap { value -> AppWordTiming? in
                guard let word = value as? [String: Any],
                      let text = word["word"] as? String,
                      let start = Self.double(word["start"]),
                      let end = Self.double(word["end"])
                else {
                    return nil
                }

                return AppWordTiming(
                    word: text,
                    start: start,
                    end: end,
                    speaker: word["speaker"] as? String
                )
            }

            return AppTranscriptionSegment(
                start: start,
                end: end,
                text: text,
                words: words,
                speaker: (segment["speaker"] as? String)
                    ?? words.compactMap(\.speaker).first
            )
        }

        let lastTimestamp = segments.map(\.end).max() ?? 0
        return AppTranscriptionResult(
            segments: segments,
            language: self.root["language"] as? String ?? "",
            languageConfidence: Self.double(self.root["languageConfidence"])
                ?? Self.double(self.root["language_probability"])
                ?? 0,
            audioDuration: Self.double(self.root["audioDuration"])
                ?? Self.double(self.root["duration"])
                ?? lastTimestamp,
            processingTime: Self.double(self.root["processingTime"])
                ?? Self.double(self.root["processing_time"])
                ?? 0,
            transcriptPhase: self.phase,
            modelName: self.modelName
        )
    }

    private static func readSegments(from root: [String: Any]) -> [EditableTranscriptSegment] {
        (root["segments"] as? [Any] ?? []).enumerated().compactMap { index, value in
            guard let segment = value as? [String: Any],
                  let start = self.double(segment["start"]),
                  let end = self.double(segment["end"]),
                  let text = segment["text"] as? String
            else {
                return nil
            }

            let words = segment["words"] as? [Any] ?? []
            let inferredSpeaker = words.lazy.compactMap { word in
                (word as? [String: Any])?["speaker"] as? String
            }.first

            return EditableTranscriptSegment(
                id: index,
                start: start,
                end: end,
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                speaker: (segment["speaker"] as? String) ?? inferredSpeaker
            )
        }
    }

    private static func double(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }
}

enum TranscriptEditError: LocalizedError {
    case invalidTranscript
    case emptyText
    case segmentNotFound
    case missingDocument

    var errorDescription: String? {
        switch self {
        case .invalidTranscript:
            "This file is not a supported transcript JSON document."
        case .emptyText:
            "Transcript text can’t be empty."
        case .segmentNotFound:
            "This part of the transcript no longer exists on disk."
        case .missingDocument:
            "No structured transcript is available to edit."
        }
    }
}
