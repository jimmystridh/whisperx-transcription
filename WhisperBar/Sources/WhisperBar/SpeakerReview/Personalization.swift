import SwiftUI

struct VocabularyRule: Codable, Equatable, Identifiable {
    var id = UUID()
    let heard: String
    let replacement: String

    static func difference(_ original: String, _ edited: String) -> Self? {
        var old = original.split(whereSeparator: \.isWhitespace)[...]
        var new = edited.split(whereSeparator: \.isWhitespace)[...]
        while !old.isEmpty && old.first == new.first { old = old.dropFirst(); new = new.dropFirst() }
        while !old.isEmpty && old.last == new.last { old = old.dropLast(); new = new.dropLast() }
        let trim = CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "+#"))
        let from = old.joined(separator: " ").trimmingCharacters(in: trim)
        let to = new.joined(separator: " ").trimmingCharacters(in: trim)
        guard !from.isEmpty, !to.isEmpty, from != to, old.count <= 5, new.count <= 5 else { return nil }
        return Self(heard: from, replacement: to)
    }
}

struct Vocabulary {
    private let pattern: NSRegularExpression?
    private let replacements: [String: String]

    init(_ rules: [VocabularyRule]) {
        let valid = rules.filter { !$0.heard.isEmpty && !$0.replacement.isEmpty }.sorted { $0.heard.count > $1.heard.count }
        replacements = Dictionary(valid.map { ($0.heard.lowercased(), $0.replacement) }, uniquingKeysWith: { _, last in last })
        let terms = valid.map { NSRegularExpression.escapedPattern(for: $0.heard) }.joined(separator: "|")
        pattern = terms.isEmpty ? nil : try? NSRegularExpression(
            pattern: #"(?<![\p{L}\p{N}_])(?:"# + terms + #")(?![\p{L}\p{N}_])"#, options: .caseInsensitive)
    }

    func correct(_ text: String) -> String {
        guard let pattern else { return text }
        let output = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            if let value = replacements[output.substring(with: match.range).lowercased()] {
                output.replaceCharacters(in: match.range, with: value)
            }
        }
        return output as String
    }

    func apply(_ segment: AppTranscriptionSegment) -> AppTranscriptionSegment {
        let text = correct(segment.text)
        guard text != segment.text else { return segment }
        let words = segment.words.map {
            AppWordTiming(word: correct($0.word), start: $0.start, end: $0.end, speaker: $0.speaker)
        }
        let matches = words.map(\.word).joined().trimmingCharacters(in: .whitespaces) == text.trimmingCharacters(in: .whitespaces)
        return AppTranscriptionSegment(start: segment.start, end: segment.end, text: text,
                                       words: matches ? words : [], speaker: segment.speaker)
    }
}

struct VoiceProfile: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    let name: String
    let scope: RecordingPrivacy
    let embedding: [Float]

    static func cosine(_ a: [Float], _ b: [Float]) -> Double? {
        guard a.count == b.count, !a.isEmpty else { return nil }
        var dot = 0.0, left = 0.0, right = 0.0
        for (x, y) in zip(a, b) {
            dot += Double(x) * Double(y)
            left += Double(x) * Double(x)
            right += Double(y) * Double(y)
        }
        let norm = sqrt(left * right)
        return norm > 0 && norm.isFinite && dot.isFinite ? dot / norm : nil
    }

    static func suggest(_ embedding: [Float], profiles: [Self], scope: RecordingPrivacy,
                        invitees: Set<String>) -> String? {
        guard scope != .uncertain else { return nil }
        let matches = profiles.filter { $0.scope == scope }.compactMap { profile -> (String, Double)? in
            guard let similarity = cosine(embedding, profile.embedding), similarity >= 0.72 else { return nil }
            return (profile.name, similarity + (invitees.contains(profile.name) ? 0.04 : 0))
        }.sorted { $0.1 > $1.1 }
        guard let best = matches.first, best.1 >= 0.80,
              matches.count == 1 || best.1 - matches[1].1 >= 0.08 else { return nil }
        return best.0
    }

    static func microphoneSpeaker(_ segments: [EditableTranscriptSegment], seconds: Set<Int>) -> String? {
        var evidence: [String: Set<Int>] = [:]
        for segment in segments {
            guard let label = segment.speaker, segment.end > segment.start else { continue }
            for second in seconds where Double(second) >= segment.start && Double(second) < segment.end {
                evidence[label, default: []].insert(second)
            }
        }
        let ranked = evidence.sorted { $0.value.count > $1.value.count }
        guard let match = ranked.first, match.value.count >= 4,
              ranked.count == 1 || match.value.count > 2 * ranked[1].value.count else { return nil }
        return match.key
    }
}

@MainActor
final class Personalization: ObservableObject {
    static let shared = Personalization()
    private struct Samples {
        let fingerprint: String
        let embeddings: [String: [Float]]
    }
    private struct Saved: Codable {
        var profiles: [VoiceProfile] = []
        var rules: [VocabularyRule] = []
    }
    private let url: URL
    private let defaults: UserDefaults
    @Published private var saved = Saved()
    private var samples: [URL: Samples] = [:]
    @Published private(set) var enabled: Bool
    @Published var failure: String?
    var profiles: [VoiceProfile] { saved.profiles }
    var rules: [VocabularyRule] { saved.rules }

    init(paths: AppPaths = .live, defaults: UserDefaults = .standard) {
        url = paths.appSupport.appendingPathComponent("Personalization.json")
        self.defaults = defaults
        enabled = defaults.bool(forKey: "voices.enabled")
        if FileManager.default.fileExists(atPath: url.path) {
            do { saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: url)) }
            catch { failure = error.localizedDescription }
        }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: "voices.enabled")
        if !value { samples.removeAll() }
    }

    func stage(_ embeddings: [String: [Float]], for file: URL) {
        samples[file.standardizedFileURL] = nil
        guard enabled, !embeddings.isEmpty, let fingerprint = TranscriptFingerprint.make(from: file) else { return }
        samples[file.standardizedFileURL] = Samples(fingerprint: fingerprint, embeddings: embeddings)
    }

    func embeddings(for file: URL) -> [String: [Float]] {
        guard enabled, let session = samples[file.standardizedFileURL],
              session.fingerprint == TranscriptFingerprint.make(from: file) else { return [:] }
        return session.embeddings
    }

    func add(_ rule: VocabularyRule) {
        update {
            $0.rules.removeAll { $0.heard.caseInsensitiveCompare(rule.heard) == .orderedSame }
            $0.rules.append(rule)
        }
    }

    func enroll(_ profile: VoiceProfile) {
        guard enabled, profile.scope != .uncertain, !profile.name.isEmpty,
              VoiceProfile.cosine(profile.embedding, profile.embedding) != nil else { return }
        update {
            $0.profiles.removeAll { $0.scope == profile.scope && $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }
            $0.profiles.append(profile)
        }
    }

    func removeProfile(_ id: UUID) { update { $0.profiles.removeAll { $0.id == id } } }
    func removeRule(_ id: UUID) { update { $0.rules.removeAll { $0.id == id } } }

    private func update(_ change: (inout Saved) -> Void) {
        var value = saved
        change(&value)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            saved = value
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}
