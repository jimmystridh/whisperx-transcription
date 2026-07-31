import Foundation

struct LanguageDetectionObservation: Sendable {
    let language: String
    let confidence: Double
    let probabilities: [String: Double]
}

struct LanguageDetectionDecision: Sendable {
    let language: String
    let confidence: Double
    let winningVotes: Int
    let sampleCount: Int
    let observations: [LanguageDetectionObservation]
}

enum LanguageDetectionStrategy {
    static let sampleDuration: TimeInterval = 30

    static func sampleRanges(
        sampleCount: Int,
        sampleRate: Int
    ) -> [Range<Int>] {
        guard sampleCount > 0, sampleRate > 0 else { return [] }

        let windowLength = min(sampleCount, Int(sampleDuration * Double(sampleRate)))
        let maximumStart = sampleCount - windowLength
        let duration = Double(sampleCount) / Double(sampleRate)
        let proposedStarts: [Int]

        if duration > 120 {
            proposedStarts = [
                30 * sampleRate,
                maximumStart / 2,
                sampleCount - 90 * sampleRate,
            ]
        } else if duration > 60 {
            proposedStarts = [
                10 * sampleRate,
                maximumStart / 2,
            ]
        } else {
            proposedStarts = [
                min(5 * sampleRate, maximumStart),
            ]
        }

        var starts: [Int] = []
        for proposedStart in proposedStarts {
            let start = min(max(0, proposedStart), maximumStart)
            if !starts.contains(start) {
                starts.append(start)
            }
        }

        return starts.map { $0 ..< ($0 + windowLength) }
    }

    static func decide(
        from observations: [LanguageDetectionObservation]
    ) -> LanguageDetectionDecision? {
        guard !observations.isEmpty else { return nil }

        let voteCounts = Dictionary(grouping: observations, by: \.language)
            .mapValues(\.count)
        guard let winningVoteCount = voteCounts.values.max() else { return nil }

        let candidates = voteCounts
            .filter { $0.value == winningVoteCount }
            .map(\.key)
        let selectedLanguage = candidates.max { lhs, rhs in
            let lhsSupport = self.support(for: lhs, observations: observations)
            let rhsSupport = self.support(for: rhs, observations: observations)
            if lhsSupport == rhsSupport {
                return lhs > rhs
            }
            return lhsSupport < rhsSupport
        } ?? observations[0].language

        let confidence = self.support(
            for: selectedLanguage,
            observations: observations
        ) / Double(observations.count)

        return LanguageDetectionDecision(
            language: selectedLanguage,
            confidence: min(1, max(0, confidence)),
            winningVotes: winningVoteCount,
            sampleCount: observations.count,
            observations: observations
        )
    }

    private static func support(
        for language: String,
        observations: [LanguageDetectionObservation]
    ) -> Double {
        observations.reduce(0) { total, observation in
            if let probability = observation.probabilities[language] {
                return total + probability
            }
            return total + (observation.language == language ? observation.confidence : 0)
        }
    }
}
