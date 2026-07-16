import Foundation

struct SpeakerAssigner: Sendable {
    func assignSpeakers(
        to segments: [AppTranscriptionSegment],
        using diarizationSegments: [DiarizationSegment]
    ) -> [AppTranscriptionSegment] {
        segments.map { segment in
            var updatedSegment = segment
            updatedSegment.speaker = self.findSpeaker(for: segment, in: diarizationSegments)

            if !segment.words.isEmpty {
                let updatedWords = segment.words.map { word in
                    var updatedWord = word
                    updatedWord.speaker = self.findSpeaker(
                        start: word.start,
                        end: word.end,
                        in: diarizationSegments
                    )
                    return updatedWord
                }

                return AppTranscriptionSegment(
                    start: segment.start,
                    end: segment.end,
                    text: segment.text,
                    words: updatedWords,
                    speaker: updatedSegment.speaker
                )
            }

            return AppTranscriptionSegment(
                start: segment.start,
                end: segment.end,
                text: segment.text,
                words: segment.words,
                speaker: updatedSegment.speaker
            )
        }
    }

    private func findSpeaker(
        for segment: AppTranscriptionSegment,
        in diarizationSegments: [DiarizationSegment]
    ) -> String? {
        self.findSpeaker(start: segment.start, end: segment.end, in: diarizationSegments)
    }

    private func findSpeaker(
        start: Double,
        end: Double,
        in diarizationSegments: [DiarizationSegment]
    ) -> String? {
        var speakerOverlaps: [String: Double] = [:]

        for diarSegment in diarizationSegments {
            let overlapStart = max(start, diarSegment.start)
            let overlapEnd = min(end, diarSegment.end)
            let overlap = max(0, overlapEnd - overlapStart)

            if overlap > 0 {
                speakerOverlaps[diarSegment.speaker, default: 0] += overlap
            }
        }

        guard let bestMatch = speakerOverlaps.max(by: { $0.value < $1.value }) else {
            return nil
        }

        let segmentDuration = end - start
        let overlapRatio = bestMatch.value / max(0.001, segmentDuration)

        guard overlapRatio > 0.1 else {
            return nil
        }

        return bestMatch.key
    }
}

extension SpeakerAssigner {
    func normalizedSpeakerLabels(_ segments: [AppTranscriptionSegment]) -> [AppTranscriptionSegment] {
        var speakerMapping: [String: String] = [:]
        var nextSpeakerNumber = 0

        for segment in segments {
            if let speaker = segment.speaker, speakerMapping[speaker] == nil {
                speakerMapping[speaker] = String(format: "SPEAKER_%02d", nextSpeakerNumber)
                nextSpeakerNumber += 1
            }
        }

        return segments.map { segment in
            guard let originalSpeaker = segment.speaker,
                  let normalizedSpeaker = speakerMapping[originalSpeaker]
            else {
                return segment
            }

            let normalizedWords = segment.words.map { word in
                var updatedWord = word
                if let wordSpeaker = word.speaker {
                    updatedWord.speaker = speakerMapping[wordSpeaker] ?? wordSpeaker
                }
                return updatedWord
            }

            return AppTranscriptionSegment(
                start: segment.start,
                end: segment.end,
                text: segment.text,
                words: normalizedWords,
                speaker: normalizedSpeaker
            )
        }
    }
}
