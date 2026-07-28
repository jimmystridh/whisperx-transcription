import Accelerate
@preconcurrency import AVFoundation
import Combine
@preconcurrency import ScreenCaptureKit
import CoreMedia
import Foundation
import OSLog

struct CapturedMeetingAudioPart {
    static let audibleAmplitudeThreshold: Float = 0.0001

    let url: URL
    let presentationTime: CMTime?
    let peakAmplitude: Float?

    init(
        url: URL,
        presentationTime: CMTime?,
        peakAmplitude: Float? = nil
    ) {
        self.url = url
        self.presentationTime = presentationTime
        self.peakAmplitude = peakAmplitude
    }

    var hasAudibleAudio: Bool {
        self.peakAmplitude.map { $0 >= Self.audibleAmplitudeThreshold } ?? true
    }
}

struct MeetingAudioCaptureSummary: Equatable, Sendable {
    let capturedSystemAudio: Bool
    let capturedMicrophone: Bool
    let systemAudioWasAudible: Bool

    init(
        capturedSystemAudio: Bool,
        capturedMicrophone: Bool,
        systemAudioWasAudible: Bool? = nil
    ) {
        self.capturedSystemAudio = capturedSystemAudio
        self.capturedMicrophone = capturedMicrophone
        self.systemAudioWasAudible = systemAudioWasAudible ?? capturedSystemAudio
    }

    var hasUsableSystemAudio: Bool {
        self.capturedSystemAudio && self.systemAudioWasAudible
    }
}

struct MeetingAudioLevels: Equatable, Sendable {
    static let silent = MeetingAudioLevels(
        systemAmplitude: 0,
        microphoneAmplitude: 0
    )

    let systemAmplitude: Float
    let microphoneAmplitude: Float
}

@MainActor
final class MeetingAudioRecorder: ObservableObject {
    @Published private(set) var audioLevels = MeetingAudioLevels.silent

    private let paths: AppPaths
    private let liveAudioBuffer: LiveMeetingAudioBuffer?
    private let liveTranscriber: LiveMeetingTranscriber?
    private let captureQueue = DispatchQueue(label: "com.whisperx.whisperbar.meeting-audio")
    private let logger = Logger(subsystem: "com.whisperx.whisperbar", category: "meeting-audio")

    private var stream: SCStream?
    private var streamOutput: MeetingAudioStreamOutput?
    private var fallbackMicrophone: FallbackMicrophoneRecorder?
    private var levelReporter: MeetingAudioLevelReporter?
    private var sessionDirectory: URL?
    private(set) var currentTarget: MeetingCaptureTarget?
    private(set) var startedAt: Date?
    private(set) var lastCaptureSummary: MeetingAudioCaptureSummary?
    private(set) var lastLiveDraftHandoff: LiveDraftHandoff?

    var isRecording: Bool {
        self.stream != nil
    }

    init(
        paths: AppPaths = .live,
        liveAudioBuffer: LiveMeetingAudioBuffer? = nil,
        liveTranscriber: LiveMeetingTranscriber? = nil
    ) {
        self.paths = paths
        self.liveAudioBuffer = liveAudioBuffer
        self.liveTranscriber = liveTranscriber
    }

    func start(target: MeetingCaptureTarget) async throws {
        guard !self.isRecording else { throw MeetingRecordingError.alreadyRecording }
        self.lastCaptureSummary = nil
        self.lastLiveDraftHandoff = nil
        self.audioLevels = .silent
        guard await Self.requestMicrophoneAccess() else {
            throw MeetingRecordingError.microphonePermissionDenied
        }

        let resolved = try await Self.resolve(target: target)
        let sessionDirectory = self.paths.meetingCaptureTemp
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)

        let systemAudioURL = sessionDirectory.appendingPathComponent("system.caf")
        let microphoneURL = sessionDirectory.appendingPathComponent("microphone.caf")
        let fallbackMicrophoneURL = sessionDirectory.appendingPathComponent("microphone-fallback.caf")
        let levelReporter = MeetingAudioLevelReporter { [weak self] levels in
            guard self?.isRecording == true else { return }
            self?.audioLevels = levels
        }
        let streamOutput = MeetingAudioStreamOutput(
            queue: self.captureQueue,
            systemAudioURL: systemAudioURL,
            microphoneURL: microphoneURL,
            liveAudioBuffer: self.liveAudioBuffer,
            levelReporter: levelReporter
        )

        let configuration = SCStreamConfiguration()
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.queueDepth = 3
        configuration.showsCursor = false
        configuration.capturesAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.excludesCurrentProcessAudio = true
        if #available(macOS 15, *) {
            configuration.captureMicrophone = true
        }

        let filter = SCContentFilter(
            display: resolved.display,
            excludingApplications: [],
            exceptingWindows: []
        )
        let stream = SCStream(filter: filter, configuration: configuration, delegate: streamOutput)

        do {
            try stream.addStreamOutput(
                streamOutput,
                type: .audio,
                sampleHandlerQueue: self.captureQueue
            )

            if #available(macOS 15, *) {
                try stream.addStreamOutput(
                    streamOutput,
                    type: .microphone,
                    sampleHandlerQueue: self.captureQueue
                )
            }

            let startedAt = Date()
            self.liveTranscriber?.startSession(target: target, startedAt: startedAt)
            let fallbackMicrophone = FallbackMicrophoneRecorder(
                url: fallbackMicrophoneURL,
                liveAudioBuffer: self.liveAudioBuffer,
                levelReporter: levelReporter
            )
            try fallbackMicrophone.start()
            self.fallbackMicrophone = fallbackMicrophone

            self.stream = stream
            self.streamOutput = streamOutput
            self.levelReporter = levelReporter
            self.sessionDirectory = sessionDirectory
            self.currentTarget = target
            self.startedAt = startedAt
            try await stream.startCapture()
        } catch {
            self.liveTranscriber?.cancelSession()
            self.fallbackMicrophone?.stop()
            self.fallbackMicrophone = nil
            self.stream = nil
            self.streamOutput = nil
            self.levelReporter?.stop()
            self.levelReporter = nil
            self.audioLevels = .silent
            self.sessionDirectory = nil
            self.currentTarget = nil
            self.startedAt = nil
            try? FileManager.default.removeItem(at: sessionDirectory)
            throw error
        }
    }

    func stop() async throws -> URL {
        guard let stream = self.stream,
              let streamOutput = self.streamOutput,
              let target = self.currentTarget,
              let startedAt = self.startedAt,
              let sessionDirectory = self.sessionDirectory
        else {
            throw MeetingRecordingError.notRecording
        }

        do {
            try await stream.stopCapture()
        } catch {
            streamOutput.record(error: error)
        }

        self.fallbackMicrophone?.stop()
        let fallbackPart = self.fallbackMicrophone?.capturedPart
        self.fallbackMicrophone = nil

        let streamedParts = streamOutput.finish()
        let microphonePart = streamedParts.microphone ?? fallbackPart
        let parts = [streamedParts.systemAudio, microphonePart].compactMap { $0 }
        let captureSummary = MeetingAudioCaptureSummary(
            capturedSystemAudio: streamedParts.systemAudio != nil,
            capturedMicrophone: microphonePart != nil,
            systemAudioWasAudible: streamedParts.systemAudio?.hasAudibleAudio == true
        )
        self.lastCaptureSummary = captureSummary
        let systemPeak = streamedParts.systemAudio?.peakAmplitude ?? 0
        self.logger.info(
            """
            Capture finished: system frames=\(captureSummary.capturedSystemAudio), \
            system audible=\(captureSummary.systemAudioWasAudible), \
            system peak=\(String(systemPeak), privacy: .public), \
            microphone=\(captureSummary.capturedMicrophone)
            """
        )

        self.stream = nil
        self.streamOutput = nil
        self.levelReporter?.stop()
        self.levelReporter = nil
        self.audioLevels = .silent
        self.sessionDirectory = nil
        self.currentTarget = nil
        self.startedAt = nil

        guard !parts.isEmpty else {
            self.lastLiveDraftHandoff = await self.liveTranscriber?.finishSession()
            let error = streamOutput.captureError ?? MeetingRecordingError.noAudioCaptured
            throw error
        }

        let destination = self.paths.availableURL(
            in: self.paths.incoming,
            preferredName: Self.recordingFilename(target: target, startedAt: startedAt)
        )

        do {
            try await MeetingAudioMixer.export(parts: parts, to: destination)
            self.lastLiveDraftHandoff = await self.liveTranscriber?.finishSession()
            try? FileManager.default.removeItem(at: sessionDirectory)
            return destination
        } catch {
            self.lastLiveDraftHandoff = await self.liveTranscriber?.finishSession()
            throw MeetingRecordingError.mixFailed(
                underlying: error,
                recoveryDirectory: sessionDirectory
            )
        }
    }

    func abort() async {
        let stream = self.stream
        let streamOutput = self.streamOutput
        let sessionDirectory = self.sessionDirectory

        if let stream {
            try? await stream.stopCapture()
        }
        self.fallbackMicrophone?.stop()
        self.fallbackMicrophone = nil
        _ = streamOutput?.finish()
        self.liveTranscriber?.cancelSession()

        self.stream = nil
        self.streamOutput = nil
        self.levelReporter?.stop()
        self.levelReporter = nil
        self.audioLevels = .silent
        self.sessionDirectory = nil
        self.currentTarget = nil
        self.startedAt = nil
        self.lastCaptureSummary = nil
        self.lastLiveDraftHandoff = nil

        if let sessionDirectory {
            try? FileManager.default.removeItem(at: sessionDirectory)
        }
    }

    private static func resolve(target: MeetingCaptureTarget) async throws -> ResolvedMeetingTarget {
        let content = try await SCShareableContent.excludingDesktopWindows(
            true,
            onScreenWindowsOnly: false
        )
        guard let window = content.windows.first(where: { $0.windowID == target.windowID }) else {
            throw MeetingRecordingError.meetingWindowDisappeared
        }

        let display = content.displays.max { lhs, rhs in
            Self.intersectionArea(window.frame, lhs.frame) < Self.intersectionArea(window.frame, rhs.frame)
        }
        guard let display else { throw MeetingRecordingError.noDisplay }
        return ResolvedMeetingTarget(display: display)
    }

    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull else { return 0 }
        return intersection.width * intersection.height
    }

    private static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            true
        case .notDetermined:
            await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            false
        @unknown default:
            false
        }
    }

    static func recordingFilename(target: MeetingCaptureTarget, startedAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "\(target.displayName) \(formatter.string(from: startedAt)).m4a"
    }
}

private struct ResolvedMeetingTarget {
    let display: SCDisplay
}

private final class MeetingAudioStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue: DispatchQueue
    private let systemWriter: CapturedAudioFileWriter
    private let microphoneWriter: CapturedAudioFileWriter
    private let liveAudioBuffer: LiveMeetingAudioBuffer?
    private let levelReporter: MeetingAudioLevelReporter
    private let errorLock = NSLock()
    private var storedError: Error?

    var captureError: Error? {
        self.errorLock.withLock { self.storedError }
    }

    init(
        queue: DispatchQueue,
        systemAudioURL: URL,
        microphoneURL: URL,
        liveAudioBuffer: LiveMeetingAudioBuffer? = nil,
        levelReporter: MeetingAudioLevelReporter
    ) {
        self.queue = queue
        self.systemWriter = CapturedAudioFileWriter(url: systemAudioURL)
        self.microphoneWriter = CapturedAudioFileWriter(url: microphoneURL)
        self.liveAudioBuffer = liveAudioBuffer
        self.levelReporter = levelReporter
    }

    func stream(
        _: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }

        do {
            switch type {
            case .audio:
                if let buffer = try self.systemWriter.append(sampleBuffer) {
                    self.levelReporter.record(buffer, source: .system)
                    self.liveAudioBuffer?.append(buffer, source: .system)
                }
            case .microphone:
                if let buffer = try self.microphoneWriter.append(sampleBuffer) {
                    self.levelReporter.record(buffer, source: .microphone)
                }
            case .screen:
                break
            @unknown default:
                break
            }
        } catch {
            self.record(error: error)
        }
    }

    func stream(_: SCStream, didStopWithError error: Error) {
        self.record(error: error)
    }

    func record(error: Error) {
        self.errorLock.withLock {
            if self.storedError == nil {
                self.storedError = error
            }
        }
    }

    func finish() -> (
        systemAudio: CapturedMeetingAudioPart?,
        microphone: CapturedMeetingAudioPart?
    ) {
        self.queue.sync {
            (self.systemWriter.finish(), self.microphoneWriter.finish())
        }
    }
}

private final class CapturedAudioFileWriter {
    private let url: URL
    private var file: AVAudioFile?
    private var firstPresentationTime: CMTime?
    private var frameCount: AVAudioFramePosition = 0
    private var peakAmplitude: Float = 0

    init(url: URL) {
        self.url = url
    }

    func append(_ sampleBuffer: CMSampleBuffer) throws -> AVAudioPCMBuffer? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription),
              let format = AVAudioFormat(streamDescription: streamDescription)
        else {
            throw MeetingRecordingError.unsupportedAudioFormat
        }

        let sampleCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard sampleCount > 0,
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(sampleCount)
              )
        else {
            return nil
        }

        buffer.frameLength = AVAudioFrameCount(sampleCount)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(sampleCount),
            into: buffer.mutableAudioBufferList
        )
        guard status == noErr else {
            throw MeetingRecordingError.audioBufferCopyFailed(status)
        }

        if self.file == nil {
            self.file = try AVAudioFile(
                forWriting: self.url,
                settings: format.settings,
                commonFormat: format.commonFormat,
                interleaved: format.isInterleaved
            )
            self.firstPresentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        }

        try self.file?.write(from: buffer)
        self.frameCount += AVAudioFramePosition(sampleCount)
        if let bufferPeak = AudioSignalMeter.peakAmplitude(in: buffer) {
            self.peakAmplitude = max(self.peakAmplitude, bufferPeak)
        }
        return buffer
    }

    func finish() -> CapturedMeetingAudioPart? {
        self.file = nil
        guard self.frameCount > 0 else { return nil }
        return CapturedMeetingAudioPart(
            url: self.url,
            presentationTime: self.firstPresentationTime,
            peakAmplitude: self.peakAmplitude
        )
    }
}

enum AudioSignalMeter {
    static func peakAmplitude(in buffer: AVAudioPCMBuffer) -> Float? {
        guard buffer.frameLength > 0,
              buffer.format.commonFormat == .pcmFormatFloat32,
              let channels = buffer.floatChannelData
        else {
            return nil
        }

        let channelCount = Int(buffer.format.channelCount)
        guard channelCount > 0 else { return nil }

        var peak: Float = 0
        if buffer.format.isInterleaved {
            vDSP_maxmgv(
                channels[0],
                1,
                &peak,
                vDSP_Length(Int(buffer.frameLength) * channelCount)
            )
            return peak
        }

        for channel in 0 ..< channelCount {
            var channelPeak: Float = 0
            vDSP_maxmgv(
                channels[channel],
                1,
                &channelPeak,
                vDSP_Length(buffer.frameLength)
            )
            peak = max(peak, channelPeak)
        }
        return peak
    }
}

private enum MeetingAudioLevelSource {
    case system
    case microphone
}

private final class MeetingAudioLevelReporter: @unchecked Sendable {
    private struct State {
        var isActive = true
        var pendingSystemAmplitude: Float = 0
        var pendingMicrophoneAmplitude: Float = 0
        var lastPublishedAt: ContinuousClock.Instant?
    }

    private let lock = NSLock()
    private let clock = ContinuousClock()
    private let publishInterval = Duration.milliseconds(100)
    private let onUpdate: @MainActor @Sendable (MeetingAudioLevels) -> Void
    private var state = State()

    init(onUpdate: @escaping @MainActor @Sendable (MeetingAudioLevels) -> Void) {
        self.onUpdate = onUpdate
    }

    func record(_ buffer: AVAudioPCMBuffer, source: MeetingAudioLevelSource) {
        guard let peak = AudioSignalMeter.peakAmplitude(in: buffer) else { return }
        let now = self.clock.now
        let levels = self.lock.withLock { () -> MeetingAudioLevels? in
            guard self.state.isActive else { return nil }

            switch source {
            case .system:
                self.state.pendingSystemAmplitude = max(
                    self.state.pendingSystemAmplitude,
                    peak
                )
            case .microphone:
                self.state.pendingMicrophoneAmplitude = max(
                    self.state.pendingMicrophoneAmplitude,
                    peak
                )
            }

            if let lastPublishedAt = self.state.lastPublishedAt,
               now - lastPublishedAt < self.publishInterval
            {
                return nil
            }

            let levels = MeetingAudioLevels(
                systemAmplitude: self.state.pendingSystemAmplitude,
                microphoneAmplitude: self.state.pendingMicrophoneAmplitude
            )
            self.state.pendingSystemAmplitude = 0
            self.state.pendingMicrophoneAmplitude = 0
            self.state.lastPublishedAt = now
            return levels
        }

        guard let levels else { return }
        Task { @MainActor [onUpdate] in
            onUpdate(levels)
        }
    }

    func stop() {
        self.lock.withLock {
            self.state.isActive = false
        }
    }
}

private final class FallbackMicrophoneRecorder: @unchecked Sendable {
    private let url: URL
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var wroteFrames = false
    private let liveAudioBuffer: LiveMeetingAudioBuffer?
    private let levelReporter: MeetingAudioLevelReporter

    var capturedPart: CapturedMeetingAudioPart? {
        self.lock.withLock {
            guard self.wroteFrames else { return nil }
            return CapturedMeetingAudioPart(url: self.url, presentationTime: nil)
        }
    }

    init(
        url: URL,
        liveAudioBuffer: LiveMeetingAudioBuffer? = nil,
        levelReporter: MeetingAudioLevelReporter
    ) {
        self.url = url
        self.liveAudioBuffer = liveAudioBuffer
        self.levelReporter = levelReporter
    }

    func start() throws {
        let input = self.engine.inputNode
        let format = input.outputFormat(forBus: 0)
        self.file = try AVAudioFile(
            forWriting: self.url,
            settings: format.settings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.levelReporter.record(buffer, source: .microphone)
            self.liveAudioBuffer?.append(buffer, source: .microphone)
            self.lock.withLock {
                do {
                    try self.file?.write(from: buffer)
                    self.wroteFrames = self.wroteFrames || buffer.frameLength > 0
                } catch {
                    self.wroteFrames = false
                }
            }
        }
        self.engine.prepare()
        try self.engine.start()
    }

    func stop() {
        self.engine.inputNode.removeTap(onBus: 0)
        self.engine.stop()
        self.lock.withLock {
            self.file = nil
        }
    }
}

@MainActor
enum MeetingAudioMixer {
    static func export(parts: [CapturedMeetingAudioPart], to destination: URL) async throws {
        let composition = AVMutableComposition()
        let validPresentationTimes = parts.compactMap { part -> CMTime? in
            guard let time = part.presentationTime, time.isValid, time.isNumeric else { return nil }
            return time
        }
        let basePresentationTime = validPresentationTimes.min { CMTimeCompare($0, $1) < 0 }
        var inputParameters: [AVMutableAudioMixInputParameters] = []

        for part in parts {
            let asset = AVURLAsset(url: part.url)
            guard let sourceTrack = try await asset.loadTracks(withMediaType: .audio).first else {
                continue
            }
            let duration = try await asset.load(.duration)
            guard duration.seconds > 0,
                  let compositionTrack = composition.addMutableTrack(
                      withMediaType: .audio,
                      preferredTrackID: kCMPersistentTrackID_Invalid
                  )
            else {
                continue
            }

            let insertionTime: CMTime
            if let presentationTime = part.presentationTime,
               let basePresentationTime
            {
                insertionTime = max(
                    .zero,
                    CMTimeSubtract(presentationTime, basePresentationTime)
                )
            } else {
                insertionTime = .zero
            }

            try compositionTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: duration),
                of: sourceTrack,
                at: insertionTime
            )
            let parameters = AVMutableAudioMixInputParameters(track: compositionTrack)
            parameters.setVolume(parts.count > 1 ? 0.8 : 1, at: .zero)
            inputParameters.append(parameters)
        }

        guard !composition.tracks.isEmpty else {
            throw MeetingRecordingError.noAudioCaptured
        }

        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = inputParameters
        guard let exporter = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetAppleM4A
        ) else {
            throw MeetingRecordingError.cannotCreateExporter
        }

        exporter.audioMix = audioMix
        exporter.outputURL = destination
        exporter.outputFileType = .m4a
        await exporter.export()

        guard exporter.status == .completed else {
            throw exporter.error ?? MeetingRecordingError.exportFailed
        }
    }
}

enum MeetingRecordingError: LocalizedError {
    case alreadyRecording
    case notRecording
    case microphonePermissionDenied
    case meetingWindowDisappeared
    case noDisplay
    case noAudioCaptured
    case unsupportedAudioFormat
    case audioBufferCopyFailed(OSStatus)
    case cannotCreateExporter
    case exportFailed
    case mixFailed(underlying: Error, recoveryDirectory: URL)

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            "A meeting recording is already active."
        case .notRecording:
            "No meeting recording is active."
        case .microphonePermissionDenied:
            "Microphone access is required to record your side of the meeting."
        case .meetingWindowDisappeared:
            "The meeting window closed before recording could start."
        case .noDisplay:
            "The display containing the meeting could not be found."
        case .noAudioCaptured:
            "The meeting ended before any audio was captured."
        case .unsupportedAudioFormat:
            "The captured meeting audio format is not supported."
        case let .audioBufferCopyFailed(status):
            "Could not copy captured audio (status \(status))."
        case .cannotCreateExporter:
            "Could not create the meeting audio exporter."
        case .exportFailed:
            "Could not export the mixed meeting audio."
        case let .mixFailed(underlying, recoveryDirectory):
            "Could not mix meeting audio: \(underlying.localizedDescription). Raw audio remains in \(recoveryDirectory.path)."
        }
    }
}
