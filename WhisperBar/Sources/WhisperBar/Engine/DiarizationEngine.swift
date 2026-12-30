import Foundation
import SpeakerKit
import WhisperKit

struct DiarizationOutput: Sendable {
    let segments: [AppTranscriptionSegment]
    let speakerCount: Int
    var embeddings: [String: [Float]] = [:]
}

actor DiarizationEngine {
    private let paths: AppPaths
    private var speakerKit: SpeakerKit?

    init(paths: AppPaths = .live) {
        self.paths = paths
    }

    func diarize(
        audioSamples: [Float],
        transcription: [TranscriptionResult],
        numberOfSpeakers: Int?,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> DiarizationOutput {
        let speakerKit = try await self.loadSpeakerKit(onProgress: onProgress)
        try Task.checkCancellation()

        let options = PyannoteDiarizationOptions(
            numberOfSpeakers: numberOfSpeakers,
            useExclusiveReconciliation: true
        )
        let diarization = try await speakerKit.diarize(
            audioArray: audioSamples,
            options: options
        ) { progress in
            onProgress?(
                progress.fractionCompleted,
                "Identifying speakers… \(Int(progress.fractionCompleted * 100))%"
            )
        }
        try Task.checkCancellation()

        let speakerSegments = diarization
            .addSpeakerInfo(to: transcription, strategy: .subsegment)
            .flatMap { $0 }
        let segments = speakerSegments.map(Self.convert)

        guard !segments.isEmpty else {
            throw DiarizationError.noAlignedSegments
        }

        return DiarizationOutput(
            segments: segments,
            speakerCount: diarization.speakerCount,
            embeddings: Dictionary(uniqueKeysWithValues: diarization.speakerCentroidEmbeddings.map {
                (String(format: "SPEAKER_%02d", $0.key), $0.value)
            })
        )
    }

    func unloadModels() async {
        await self.speakerKit?.unloadModels()
        self.speakerKit = nil
    }

    private func loadSpeakerKit(
        onProgress: (@Sendable (Double, String) -> Void)?
    ) async throws -> SpeakerKit {
        if let speakerKit = self.speakerKit {
            return speakerKit
        }

        onProgress?(0, "Preparing SpeakerKit models…")
        let config = PyannoteConfig(
            downloadBase: self.paths.speakerModels.path,
            download: true,
            load: true,
            verbose: false
        )
        let speakerKit = try await SpeakerKit(config)
        self.speakerKit = speakerKit
        onProgress?(0.05, "SpeakerKit models ready")
        return speakerKit
    }

    private static func convert(_ segment: SpeakerSegment) -> AppTranscriptionSegment {
        let fallbackSpeaker = self.label(for: segment.speaker)
        let words = segment.speakerWords.map { speakerWord in
            AppWordTiming(
                word: speakerWord.wordTiming.word,
                start: Double(speakerWord.wordTiming.start),
                end: Double(speakerWord.wordTiming.end),
                speaker: self.label(for: speakerWord.speaker)
            )
        }
        let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)

        return AppTranscriptionSegment(
            start: Double(segment.startTime),
            end: Double(segment.endTime),
            text: text,
            words: words,
            speaker: words.compactMap(\.speaker).first ?? fallbackSpeaker
        )
    }

    private static func label(for speaker: SpeakerInfo) -> String? {
        guard let id = speaker.speakerId else { return nil }
        return String(format: "SPEAKER_%02d", id)
    }
}

enum DiarizationError: LocalizedError {
    case noAlignedSegments

    var errorDescription: String? {
        switch self {
        case .noAlignedSegments:
            "SpeakerKit returned no word-aligned speaker segments."
        }
    }
}
