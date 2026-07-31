import Foundation
import XCTest

@testable import WhisperBar

final class TwoPassModelIntegrationTests: XCTestCase {
    @MainActor
    func testRealModelsPublishDraftThenReplaceItWithSelectedFinalModel() async throws {
        guard ProcessInfo.processInfo.environment["WHISPERBAR_RUN_TWO_PASS_INTEGRATION"] == "1" else {
            throw XCTSkip("Set WHISPERBAR_RUN_TWO_PASS_INTEGRATION=1 to validate both Core ML passes.")
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhisperBarTwoPass-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let livePaths = AppPaths.live
        let paths = AppPaths(
            projectRoot: root,
            appSupport: livePaths.appSupport,
            stateDirectory: root.appendingPathComponent("state", isDirectory: true)
        )
        try paths.createRuntimeDirectories()
        let sourceURL = paths.incoming.appendingPathComponent("two-pass-validation.m4a")
        try Self.synthesize(to: sourceURL)

        let pipeline = TranscriptionPipeline(
            modelManager: ModelManager(paths: paths),
            paths: paths,
            modelIdleTimeout: .seconds(60)
        )
        pipeline.settings.enableFastDraft = true
        pipeline.settings.draftModelName = WhisperModel.base.rawValue
        pipeline.settings.modelName = WhisperModel.largeV3Turbo.rawValue
        pipeline.settings.computeDevice = .cpuAndGPU
        pipeline.settings.language = .swedish
        pipeline.settings.enableDiarization = false
        pipeline.settings.outputFormats = [.txt, .json]

        let startedAt = Date()
        pipeline.enqueue(sourceURL)
        let draft = try await Self.waitForHistory(paths.historyFile, phase: .draft)
        let draftReadyAfter = Date().timeIntervalSince(startedAt)
        let draftRecord = try XCTUnwrap(draft.first)
        let draftText = try String(
            contentsOf: URL(fileURLWithPath: draftRecord.transcriptPath),
            encoding: .utf8
        )
        XCTAssertFalse(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertEqual(draftRecord.modelName, WhisperModel.base.rawValue)

        let final = try await Self.waitForHistory(paths.historyFile, phase: .final)
        try await Self.waitUntilIdle(pipeline)
        let finalReadyAfter = Date().timeIntervalSince(startedAt)
        let finalRecord = try XCTUnwrap(final.first)
        let finalText = try String(
            contentsOf: URL(fileURLWithPath: finalRecord.transcriptPath),
            encoding: .utf8
        )

        print(String(
            format: "TWO_PASS_TIMING draft=%.2fs final=%.2fs",
            draftReadyAfter,
            finalReadyAfter
        ))
        XCTAssertEqual(final.count, 1)
        XCTAssertEqual(finalRecord.id, draftRecord.id)
        XCTAssertEqual(finalRecord.transcriptPath, draftRecord.transcriptPath)
        XCTAssertEqual(finalRecord.modelName, WhisperModel.largeV3Turbo.rawValue)
        XCTAssertFalse(finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sourceURL.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: paths.archive.appendingPathComponent(sourceURL.lastPathComponent).path
        ))

        pipeline.cancelAll()
        await pipeline.releaseModelsAfterCurrentJobStops()
    }

    private static func synthesize(to destination: URL) throws {
        let process = Process()
        let standardError = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = [
            "-v", "Alva",
            "-r", "165",
            "-o", destination.path,
            "Hej, det här är en tidig utskrift som snabbt ska bli tillgänglig för granskning. Därefter skapar den noggranna modellen den slutliga transkriberingen.",
        ]
        process.standardError = standardError
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = standardError.fileHandleForReading.readDataToEndOfFile()
            throw TwoPassIntegrationError.synthesisFailed(
                String(data: data, encoding: .utf8) ?? "Speech synthesis failed"
            )
        }
    }

    @MainActor
    private static func waitForHistory(
        _ historyURL: URL,
        phase: TranscriptPhase,
        timeout: Duration = .seconds(600)
    ) async throws -> [Transcript] {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if let data = try? Data(contentsOf: historyURL),
               let history = try? JSONDecoder().decode([String: [Transcript]].self, from: data),
               history["transcripts"]?.first?.transcriptPhase == phase
            {
                return history["transcripts"] ?? []
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw TwoPassIntegrationError.timeout("Timed out waiting for the \(phase.rawValue) transcript")
    }

    @MainActor
    private static func waitUntilIdle(
        _ pipeline: TranscriptionPipeline,
        timeout: Duration = .seconds(60)
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if !pipeline.isProcessing, pipeline.currentFile == nil {
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw TwoPassIntegrationError.timeout("Pipeline did not become idle")
    }
}

private enum TwoPassIntegrationError: LocalizedError {
    case synthesisFailed(String)
    case timeout(String)

    var errorDescription: String? {
        switch self {
        case let .synthesisFailed(message), let .timeout(message): message
        }
    }
}
