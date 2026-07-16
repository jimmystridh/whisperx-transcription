import AVFoundation
@preconcurrency import FluidAudio
import Foundation

struct DiarizationSegment: Sendable {
    let start: Double
    let end: Double
    let speaker: String
}

actor DiarizationEngine {
    private var diarizer: OfflineDiarizerManager?
    private var isInitialized: Bool = false

    nonisolated func initialize() async throws {
        let modelsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("WhisperBar/DiarizationModels")

        try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)

        let manager = OfflineDiarizerManager()
        try await manager.prepareModels(directory: modelsDir)

        await self.setDiarizer(manager)
    }

    private func setDiarizer(_ manager: OfflineDiarizerManager) {
        self.diarizer = manager
        self.isInitialized = true
    }

    nonisolated func diarize(
        audioURL: URL,
        minSpeakers: Int? = nil,
        maxSpeakers: Int? = nil
    ) async throws -> [DiarizationSegment] {
        guard let diarizer = await self.getDiarizer() else {
            throw DiarizationError.notInitialized
        }

        let samples = try await self.loadAudio(from: audioURL)

        let result = try await diarizer.process(audio: samples)

        return result.segments.map { segment in
            DiarizationSegment(
                start: Double(segment.startTimeSeconds),
                end: Double(segment.endTimeSeconds),
                speaker: segment.speakerId
            )
        }
    }

    private func getDiarizer() -> OfflineDiarizerManager? {
        self.diarizer
    }

    nonisolated private func loadAudio(from url: URL) async throws -> [Float] {
        let audioFile = try AVAudioFile(forReading: url)
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        )!

        let frameCount = AVAudioFrameCount(audioFile.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: audioFile.processingFormat, frameCapacity: frameCount) else {
            throw DiarizationError.audioLoadFailed
        }

        try audioFile.read(into: buffer)

        let converter = AVAudioConverter(from: audioFile.processingFormat, to: format)!
        let ratio = 16000.0 / audioFile.processingFormat.sampleRate
        let outputFrameCount = AVAudioFrameCount(Double(frameCount) * ratio)
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: outputFrameCount) else {
            throw DiarizationError.audioLoadFailed
        }

        var error: NSError?
        converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            outStatus.pointee = .haveData
            return buffer
        }

        if let error = error {
            throw error
        }

        guard let floatData = outputBuffer.floatChannelData else {
            throw DiarizationError.audioLoadFailed
        }

        return Array(UnsafeBufferPointer(start: floatData[0], count: Int(outputBuffer.frameLength)))
    }
}

enum DiarizationError: LocalizedError {
    case notInitialized
    case audioLoadFailed
    case diarizationFailed(String)

    var errorDescription: String? {
        switch self {
        case .notInitialized:
            "Diarization engine not initialized."
        case .audioLoadFailed:
            "Failed to load audio file."
        case let .diarizationFailed(reason):
            "Diarization failed: \(reason)"
        }
    }
}
