import Foundation
import Testing

@testable import WhisperBar

@Suite
struct LanguageDetectionTests {
    @Test
    func samplesBeginningMiddleAndLaterAudioForLongRecordings() {
        let sampleRate = 16_000
        let sampleCount = 180 * sampleRate

        let ranges = LanguageDetectionStrategy.sampleRanges(
            sampleCount: sampleCount,
            sampleRate: sampleRate
        )

        #expect(ranges.count == 3)
        #expect(ranges.map(\.lowerBound) == [
            30 * sampleRate,
            75 * sampleRate,
            90 * sampleRate,
        ])
        #expect(ranges.allSatisfy { $0.count == 30 * sampleRate })
    }

    @Test
    func usesFewerRepresentativeSamplesForShorterAudio() {
        let sampleRate = 16_000

        let medium = LanguageDetectionStrategy.sampleRanges(
            sampleCount: 90 * sampleRate,
            sampleRate: sampleRate
        )
        let short = LanguageDetectionStrategy.sampleRanges(
            sampleCount: 45 * sampleRate,
            sampleRate: sampleRate
        )

        #expect(medium.count == 2)
        #expect(short.count == 1)
        #expect(short[0].lowerBound == 5 * sampleRate)
        #expect(short[0].count == 30 * sampleRate)
    }

    @Test
    func majorityVoteOverridesOneConfidentWrongSample() {
        let decision = LanguageDetectionStrategy.decide(from: [
            LanguageDetectionObservation(
                language: "no",
                confidence: 0.69,
                probabilities: ["no": 0.69, "sv": 0.25]
            ),
            LanguageDetectionObservation(
                language: "sv",
                confidence: 0.91,
                probabilities: ["no": 0.04, "sv": 0.91]
            ),
            LanguageDetectionObservation(
                language: "sv",
                confidence: 0.88,
                probabilities: ["no": 0.06, "sv": 0.88]
            ),
        ])

        #expect(decision?.language == "sv")
        #expect(decision?.winningVotes == 2)
        #expect(decision?.sampleCount == 3)
    }
}
