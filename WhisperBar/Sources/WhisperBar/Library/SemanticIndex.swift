import Foundation
import NaturalLanguage

enum SemanticIndexError: LocalizedError {
    case unavailable, empty
    var errorDescription: String? {
        switch self {
        case .unavailable: "The multilingual model isn’t available on this Mac. Download it or use keyword search."
        case .empty: "The local model couldn’t encode this text. Try keyword search."
        }
    }
}

struct SemanticIndex {
    private struct Entry: Codable {
        let version: String
        let fingerprint: String
        let vectors: [[Float]]
    }
    let paths: AppPaths
    let version: String

    private func directory(_ scope: RecordingPrivacy) -> URL {
        paths.appSupport.appendingPathComponent("SearchIndex/\(scope.rawValue)", isDirectory: true)
    }

    private func filename(_ id: String) -> String {
        TranscriptFingerprint.make(from: Data(id.utf8)) + ".vectors"
    }

    func prune(scope: RecordingPrivacy, ids: Set<String>) throws {
        let dir = directory(scope)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let keep = Set(ids.map(filename))
        for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            where file.pathExtension == "vectors" && !keep.contains(file.lastPathComponent) {
            try FileManager.default.removeItem(at: file)
        }
    }

    func vectors(scope: RecordingPrivacy, id: String, fingerprint: String, passages: [String],
                 embed: (String) throws -> [Float]) throws -> [[Float]] {
        let url = directory(scope).appendingPathComponent(filename(id))
        if let data = try? Data(contentsOf: url),
           let entry = try? PropertyListDecoder().decode(Entry.self, from: data),
           entry.version == version, entry.fingerprint == fingerprint, entry.vectors.count == passages.count {
            return entry.vectors
        }
        let vectors = try passages.map { text in
            try Task.checkCancellation()
            return try embed(text)
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(Entry(version: version, fingerprint: fingerprint, vectors: vectors))
        try data.write(to: url, options: .atomic)
        return vectors
    }

    static func normalize(_ vector: [Float]) -> [Float] {
        let length = sqrt(vector.reduce(Float.zero) { $0 + $1 * $1 })
        guard length.isFinite, length > 0 else { return [] }
        return vector.map { $0 / length }
    }

    static func similarity(_ lhs: [Float], _ rhs: [Float]) -> Double {
        guard !lhs.isEmpty, lhs.count == rhs.count else { return 0 }
        var dot: Float = 0
        for i in lhs.indices { dot += lhs[i] * rhs[i] }
        return dot.isFinite ? Double(dot) : 0
    }
}

final class MultilingualEncoder {
    private let model: NLContextualEmbedding
    private var baselines: [[Float]] = []
    var version: String { "centered-v2:\(model.modelIdentifier):\(model.revision)" }
    var available: Bool { model.hasAvailableAssets }

    init() throws {
        guard let model = NLContextualEmbedding(language: .english),
              model.languages.contains(.swedish) else { throw SemanticIndexError.unavailable }
        self.model = model
    }

    func download() async throws {
        if available { return }
        guard try await model.requestAssets() == .available else { throw SemanticIndexError.unavailable }
    }

    func embed(_ text: String) throws -> [Float] {
        guard available else { throw SemanticIndexError.unavailable }
        // Remove the language-specific background shared by otherwise unrelated passages.
        if baselines.isEmpty {
            baselines = try [
                ["we discussed this at the meeting yesterday", "what did we decide about the next step?",
                 "yes, they are going to do that.", "as we talked about, the next thing to do is this.", "what happens afterwards?"],
                ["vi diskuterade det här på mötet igår", "vad beslutade vi om nästa steg?",
                 "ja, de kommer att göra det.", "som vi pratade om så är nästa sak att göra det här.", "vad händer efteråt?"]
            ].map { examples in
                var mean = [Float](repeating: 0, count: model.dimension)
                for example in examples {
                    try Task.checkCancellation()
                    let vector = try pooled(example)
                    for i in vector.indices { mean[i] += vector[i] / Float(examples.count) }
                }
                return mean
            }
        }
        let vector = try pooled(text)
        guard !vector.isEmpty, let baseline = baselines.max(by: {
            SemanticIndex.similarity(vector, $0) < SemanticIndex.similarity(vector, $1)
        }) else { return [] }
        return SemanticIndex.normalize(zip(vector, baseline).map(-))
    }

    private func pooled(_ text: String) throws -> [Float] {
        let input = String(text.prefix(750))
        let result = try model.embeddingResult(for: input, language: nil)
        var pooled = [Float](repeating: 0, count: model.dimension)
        result.enumerateTokenVectors(in: input.startIndex..<input.endIndex) { vector, _ in
            guard vector.count == pooled.count else { return true }
            for i in vector.indices { pooled[i] += Float(vector[i]) }
            return true
        }
        return SemanticIndex.normalize(pooled)
    }

    deinit { model.unload() }
}
