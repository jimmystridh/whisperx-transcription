import Foundation

struct ManuscriptUtterance: Identifiable, Hashable, Sendable {
    let id: Int
    let start: Double
    let end: Double
    let text: String
    let speaker: String

    var duration: Double {
        max(0, self.end - self.start)
    }

    var timestamp: String {
        let totalSeconds = max(0, Int(self.start))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

struct ManuscriptSpeaker: Identifiable, Hashable, Sendable {
    let label: String
    let utteranceCount: Int
    let speakingDuration: Double

    var id: String { self.label }

    var displayLabel: String {
        guard let genericNumber = self.genericNumber else { return self.label }
        return "Speaker \(genericNumber)"
    }

    var isGeneric: Bool {
        self.genericNumber != nil
    }

    var formattedDuration: String {
        let totalSeconds = max(0, Int(self.speakingDuration.rounded()))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return minutes > 0 ? "\(minutes)m \(seconds)s" : "\(seconds)s"
    }

    private var genericNumber: Int? {
        let uppercase = self.label.uppercased()
        if uppercase.hasPrefix("SPEAKER_") {
            let suffix = uppercase.dropFirst("SPEAKER_".count)
            guard let zeroBased = Int(suffix) else { return nil }
            return zeroBased + 1
        }

        if uppercase.hasPrefix("SPEAKER ") {
            let suffix = uppercase.dropFirst("SPEAKER ".count)
            return Int(suffix)
        }

        return nil
    }
}

struct TranscriptArtifacts: Sendable {
    let jsonURL: URL
    let baseName: String

    static func resolve(
        startingAt sourceURL: URL,
        fileManager: FileManager = .default
    ) throws -> TranscriptArtifacts {
        let sourceURL = sourceURL.standardizedFileURL
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let parent = sourceURL.deletingLastPathComponent()

        let candidates: [URL]
        if sourceURL.pathExtension.lowercased() == OutputFormat.json.fileExtension {
            candidates = [sourceURL]
        } else if parent.lastPathComponent == "formats" {
            candidates = [parent.appendingPathComponent("\(baseName).json")]
        } else {
            candidates = [
                parent.appendingPathComponent("formats/\(baseName).json"),
                parent.appendingPathComponent("\(baseName).json"),
            ]
        }

        guard let jsonURL = candidates.first(where: { fileManager.fileExists(atPath: $0.path) }) else {
            throw SpeakerReviewError.missingStructuredTranscript(baseName)
        }

        return TranscriptArtifacts(jsonURL: jsonURL, baseName: baseName)
    }

    func existingURL(
        for format: OutputFormat,
        fileManager: FileManager = .default
    ) -> URL? {
        if format == .json {
            return self.jsonURL
        }

        return self.candidates(for: format)
            .first(where: { fileManager.fileExists(atPath: $0.path) })
    }

    private func candidates(for format: OutputFormat) -> [URL] {
        let jsonDirectory = self.jsonURL.deletingLastPathComponent()
        let filename = "\(self.baseName).\(format.fileExtension)"

        if jsonDirectory.lastPathComponent == "formats" {
            if format == .txt {
                return [
                    jsonDirectory.deletingLastPathComponent().appendingPathComponent(filename),
                    jsonDirectory.appendingPathComponent(filename),
                ]
            }
            return [jsonDirectory.appendingPathComponent(filename)]
        }

        if format == .txt {
            return [jsonDirectory.appendingPathComponent(filename)]
        }

        return [
            jsonDirectory.appendingPathComponent(filename),
            jsonDirectory.appendingPathComponent("formats/\(filename)"),
        ]
    }
}

struct ManuscriptDocument {
    private(set) var root: [String: Any]
    private(set) var utterances: [ManuscriptUtterance]

    init(data: Data) throws {
        let object = try JSONSerialization.jsonObject(with: data)
        guard let root = object as? [String: Any] else {
            throw SpeakerReviewError.invalidTranscript
        }

        self.root = root
        self.utterances = Self.readUtterances(from: root)
        guard !self.speakers.isEmpty else {
            throw SpeakerReviewError.noSpeakerLabels
        }
    }

    var speakers: [ManuscriptSpeaker] {
        var labels: [String] = []
        var counts: [String: Int] = [:]
        var durations: [String: Double] = [:]

        for utterance in self.utterances {
            if counts[utterance.speaker] == nil {
                labels.append(utterance.speaker)
            }
            counts[utterance.speaker, default: 0] += 1
            durations[utterance.speaker, default: 0] += utterance.duration
        }

        return labels.map { label in
            ManuscriptSpeaker(
                label: label,
                utteranceCount: counts[label, default: 0],
                speakingDuration: durations[label, default: 0]
            )
        }
    }

    func utterances(speaker: String, matching query: String = "") -> [ManuscriptUtterance] {
        let speakerUtterances = self.utterances.filter { $0.speaker == speaker }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return speakerUtterances }

        return speakerUtterances.filter {
            $0.text.localizedCaseInsensitiveContains(query)
        }
    }

    mutating func renameSpeaker(from oldLabel: String, to newLabel: String) throws -> Int {
        let (updatedValue, replacementCount) = Self.replacingSpeaker(
            in: self.root,
            from: oldLabel,
            to: newLabel
        )
        guard replacementCount > 0, let updatedRoot = updatedValue as? [String: Any] else {
            throw SpeakerReviewError.speakerNotFound(oldLabel)
        }

        self.root = updatedRoot
        self.utterances = Self.readUtterances(from: updatedRoot)
        return replacementCount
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
            transcriptPhase: (self.root["transcriptPhase"] as? String)
                .flatMap(TranscriptPhase.init(rawValue:))
                ?? .final,
            modelName: self.root["modelName"] as? String
        )
    }

    private static func readUtterances(from root: [String: Any]) -> [ManuscriptUtterance] {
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
            guard let speaker = (segment["speaker"] as? String) ?? inferredSpeaker else {
                return nil
            }

            return ManuscriptUtterance(
                id: index,
                start: start,
                end: end,
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                speaker: speaker
            )
        }
    }

    private static func replacingSpeaker(
        in value: Any,
        from oldLabel: String,
        to newLabel: String
    ) -> (Any, Int) {
        if let dictionary = value as? [String: Any] {
            var updated = dictionary
            var count = 0

            for (key, child) in dictionary {
                if key == "speaker", let label = child as? String, label == oldLabel {
                    updated[key] = newLabel
                    count += 1
                } else {
                    let (updatedChild, childCount) = self.replacingSpeaker(
                        in: child,
                        from: oldLabel,
                        to: newLabel
                    )
                    updated[key] = updatedChild
                    count += childCount
                }
            }
            return (updated, count)
        }

        if let array = value as? [Any] {
            var count = 0
            let updated = array.map { child in
                let (updatedChild, childCount) = self.replacingSpeaker(
                    in: child,
                    from: oldLabel,
                    to: newLabel
                )
                count += childCount
                return updatedChild
            }
            return (updated, count)
        }

        return (value, 0)
    }

    private static func double(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }
}

protocol TranscriptFormatConvertible {
    func serializedData() throws -> Data
    func transcriptionResult() -> AppTranscriptionResult
}

extension ManuscriptDocument: TranscriptFormatConvertible {}

struct ManuscriptWriter {
    let artifacts: TranscriptArtifacts
    var fileManager: FileManager = .default

    func save(_ document: some TranscriptFormatConvertible) throws {
        var payloads: [(url: URL, data: Data)] = [
            (self.artifacts.jsonURL, try document.serializedData()),
        ]
        let formatter = OutputFormatter()
        let result = document.transcriptionResult()

        for format in OutputFormat.allCases where format != .json {
            guard let url = self.artifacts.existingURL(for: format, fileManager: self.fileManager) else {
                continue
            }
            let content = try formatter.format(result, as: format, includeSpeakers: true)
            guard let data = content.data(using: .utf8) else {
                throw OutputFormatterError.invalidUTF8
            }
            payloads.append((url, data))
        }

        let originals = try Dictionary(uniqueKeysWithValues: payloads.map { payload in
            (payload.url, try Data(contentsOf: payload.url))
        })

        do {
            for payload in payloads {
                try payload.data.write(to: payload.url, options: .atomic)
            }
        } catch {
            for (url, data) in originals {
                try? data.write(to: url, options: .atomic)
            }
            throw error
        }
    }
}

enum SpeakerReviewError: LocalizedError {
    case missingStructuredTranscript(String)
    case invalidTranscript
    case noSpeakerLabels
    case emptyName
    case unchangedName
    case speakerNotFound(String)
    case nothingToUndo

    var errorDescription: String? {
        switch self {
        case let .missingStructuredTranscript(name):
            "No structured JSON transcript was found for “\(name)”."
        case .invalidTranscript:
            "The selected file is not a supported transcript JSON document."
        case .noSpeakerLabels:
            "This transcript does not contain speaker labels to review."
        case .emptyName:
            "Enter a name for this speaker."
        case .unchangedName:
            "The speaker already has that name."
        case let .speakerNotFound(name):
            "The speaker “\(name)” is no longer present in this transcript."
        case .nothingToUndo:
            "There is no speaker rename to undo."
        }
    }
}
