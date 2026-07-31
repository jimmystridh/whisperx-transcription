import Foundation
import XCTest

@testable import WhisperBar

@MainActor
final class DraftModelBenchmarkTests: XCTestCase {
    func testBaseModelProducesNonemptyDraftFasterThanRealtime() async throws {
        guard ProcessInfo.processInfo.environment["WHISPERBAR_RUN_DRAFT_BENCHMARK"] == "1" else {
            throw XCTSkip("Set WHISPERBAR_RUN_DRAFT_BENCHMARK=1 to benchmark the fast draft model.")
        }
        guard let audioPath = ProcessInfo.processInfo.environment["WHISPERBAR_DRAFT_BENCHMARK_AUDIO"] else {
            throw XCTSkip("Set WHISPERBAR_DRAFT_BENCHMARK_AUDIO to a representative recording.")
        }

        let audioURL = URL(fileURLWithPath: audioPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))
        let livePaths = AppPaths.live
        let temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let paths = AppPaths(
            projectRoot: temporaryRoot,
            appSupport: livePaths.appSupport,
            stateDirectory: temporaryRoot.appendingPathComponent("state", isDirectory: true)
        )
        let manager = ModelManager(paths: paths)
        let engine = WhisperKitEngine(modelManager: manager)

        let startedAt = Date()
        try await engine.loadModel(
            WhisperModel.base.rawValue,
            computeDevice: .automatic,
            onProgress: nil
        )
        let output = try await engine.transcribe(
            audioURL: audioURL,
            language: nil,
            onProgress: nil
        )
        let elapsed = Date().timeIntervalSince(startedAt)
        let audioDuration = output.result.audioDuration
        let realtimeFactor = audioDuration / elapsed
        let text = output.result.segments.map(\.text).joined(separator: " ")

        print(
            String(
                format: "FAST_DRAFT_BENCHMARK elapsed=%.2fs audio=%.2fs speed=%.2fx realtime chars=%d",
                elapsed,
                audioDuration,
                realtimeFactor,
                text.count
            )
        )
        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertGreaterThan(audioDuration, 0)
        XCTAssertLessThan(elapsed, audioDuration)
    }
}
