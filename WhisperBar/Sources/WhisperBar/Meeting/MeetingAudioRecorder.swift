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
    let duration: TimeInterval?

    init(
        url: URL,
        presentationTime: CMTime?,
        peakAmplitude: Float? = nil,
        duration: TimeInterval? = nil
    ) {
        self.url = url
        self.presentationTime = presentationTime
        self.peakAmplitude = peakAmplitude
        self.duration = duration
    }

    var hasAudibleAudio: Bool {
        self.peakAmplitude.map { $0 >= Self.audibleAmplitudeThreshold } ?? true
    }

    static func preferredMic(stream: Self?, fallback: Self?) -> Self? {
        guard let stream, stream.hasAudibleAudio else { return fallback ?? stream }
        guard let fallback, fallback.hasAudibleAudio,
              let a = stream.duration, let b = fallback.duration, b > a + 1 else { return stream }
        return fallback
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
    @Published private(set) var microphoneState = MeetingMicrophoneState.systemDefault
    @Published private(set) var recordingMicrophone: MicrophoneDevice?
    @Published private(set) var healthWarning: String?
    @Published private(set) var timeline = CaptureTimeline(start: .now)
    @Published private(set) var bookmarkCount = 0
    private var report = CaptureReport(retention: .mix)

    func togglePause(at time: Date = .now) {
        guard let currentTarget else { return }
        if let pause = timeline.pausedAt {
            liveAudioBuffer?.skipPause(max(0, time.timeIntervalSince(pause)))
            health = CaptureHealth(start: time, includesSystem: currentTarget.includesSystemAudio)
        }
        timeline.toggle(at: time)
        microphoneGate.isPaused = timeline.pausedAt != nil
        audioLevels = .silent
        healthWarning = nil
    }

    func bookmark() {
        guard isRecording, timeline.pausedAt == nil else { return }
        report.bookmarks.append(timeline.elapsed(at: .now))
        bookmarkCount = report.bookmarks.count
    }
    private var health: CaptureHealth?
    private var healthMonitor: Task<Void, Never>?

    var microphoneStateProvider: (@MainActor (MeetingCaptureTarget) -> MeetingMicrophoneState)?

    private let paths: AppPaths
    private let liveAudioBuffer: LiveMeetingAudioBuffer?
    private let liveTranscriber: LiveMeetingTranscriber?
    private let captureQueue = DispatchQueue(label: "com.whisperx.whisperbar.meeting-audio")
    private let logger = Logger(subsystem: "com.whisperx.whisperbar", category: "meeting-audio")

    private var stream: SCStream?
    private var streamOutput: MeetingAudioStreamOutput?
    private var fallbackMicrophone: FallbackMicrophoneRecorder?
    private var levelReporter: MeetingAudioLevelReporter?
    private let microphoneGate = MicrophoneGate()
    private let liveMicrophoneFeed = LiveMicrophoneFeed()
    private var microphoneSwitchTask: Task<Void, Never>?
    private var sessionDirectory: URL?
    private(set) var currentTarget: MeetingCaptureTarget?
    private(set) var startedAt: Date?
    private(set) var lastCaptureSummary: MeetingAudioCaptureSummary?
    private(set) var lastLiveDraftHandoff: LiveDraftHandoff?

    var isRecording: Bool {
        self.currentTarget != nil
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
        try Task.checkCancellation()

        let display = target.includesSystemAudio ? try await Self.resolveDisplay(target: target) : nil
        try Task.checkCancellation()
        let microphoneState = target.isManual ? .systemDefault : self.microphoneStateProvider?(target) ?? .systemDefault
        let microphone: MicrophoneDevice?
        if let selected = target.manualOptions?.microphone {
            guard let available = MicrophoneDevices.inputDevices().first(where: { $0.uid == selected.uid }) else {
                throw MeetingRecordingError.microphoneUnavailable(selected.name)
            }
            microphone = available
        } else {
            microphone = self.microphoneDevice(named: microphoneState.deviceName)
        }
        self.microphoneState = microphoneState
        self.microphoneGate.isMuted = microphoneState.isMuted
        let sessionDirectory = self.paths.meetingCaptureTemp
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)

        let systemAudioURL = sessionDirectory.appendingPathComponent("system.caf")
        let microphoneURL = sessionDirectory.appendingPathComponent("microphone.caf")
        let fallbackMicrophoneURL = sessionDirectory.appendingPathComponent("microphone-fallback.caf")
        let levelReporter = MeetingAudioLevelReporter { [weak self] levels in
            guard let self, self.isRecording, self.timeline.pausedAt == nil else { return }
            self.audioLevels = levels
            self.health?.record(levels, at: .now)
            self.report.measure(levels, elapsed: self.timeline.elapsed(at: .now))
        }
        let streamOutput = MeetingAudioStreamOutput(
            queue: self.captureQueue,
            systemAudioURL: systemAudioURL,
            microphoneURL: microphoneURL,
            liveAudioBuffer: self.liveAudioBuffer,
            levelReporter: levelReporter,
            microphoneGate: self.microphoneGate,
            liveMicrophoneFeed: self.liveMicrophoneFeed
        )

        let stream = display.map { display in
            SCStream(
                filter: SCContentFilter(display: display, excludingApplications: [], exceptingWindows: []),
                configuration: Self.streamConfiguration(
                    microphone: microphone,
                    captureMicrophone: !target.isManual
                ),
                delegate: streamOutput
            )
        }

        do {
            try stream?.addStreamOutput(
                streamOutput,
                type: .audio,
                sampleHandlerQueue: self.captureQueue
            )

            let prefersStreamMicrophone: Bool
            if #available(macOS 15, *), let stream, !target.isManual {
                try stream.addStreamOutput(
                    streamOutput,
                    type: .microphone,
                    sampleHandlerQueue: self.captureQueue
                )
                prefersStreamMicrophone = true
            } else {
                prefersStreamMicrophone = false
            }

            let startedAt = Date()
            let kind = target.manualOptions?.preset?.kind ?? (target.isManual ? .other : .meeting)
            report = CaptureReport(retention: .policy(for: kind))
            bookmarkCount = 0
            timeline = CaptureTimeline(start: startedAt)
            microphoneGate.isPaused = false
            self.liveMicrophoneFeed.reset(
                at: startedAt,
                initialSource: prefersStreamMicrophone ? nil : .fallback
            )
            self.liveTranscriber?.startSession(target: target, startedAt: startedAt)
            let fallbackMicrophone = FallbackMicrophoneRecorder(
                url: fallbackMicrophoneURL,
                liveAudioBuffer: self.liveAudioBuffer,
                levelReporter: levelReporter,
                microphoneGate: self.microphoneGate,
                liveMicrophoneFeed: self.liveMicrophoneFeed,
                pinnedDeviceUID: target.isManual ? microphone?.uid : nil
            )
            try fallbackMicrophone.start(deviceID: microphone?.id)
            self.fallbackMicrophone = fallbackMicrophone
            self.recordingMicrophone = microphone ?? MicrophoneDevices.inputDevices().first {
                $0.id == MicrophoneDevices.defaultInputDeviceID()
            }

            self.stream = stream
            self.streamOutput = streamOutput
            self.levelReporter = levelReporter
            self.sessionDirectory = sessionDirectory
            self.currentTarget = target
            self.startedAt = startedAt
            try await stream?.startCapture()
            self.monitorHealth(start: startedAt, target: target)
            if !target.isManual {
                self.updateMicrophone(self.microphoneStateProvider?(target) ?? .systemDefault)
            }
        } catch {
            self.liveTranscriber?.cancelSession()
            self.fallbackMicrophone?.stop()
            self.fallbackMicrophone = nil
            self.stream = nil
            self.streamOutput = nil
            self.levelReporter?.stop()
            self.levelReporter = nil
            self.audioLevels = .silent
            self.resetMicrophone()
            self.sessionDirectory = nil
            self.currentTarget = nil
            self.startedAt = nil
            try? FileManager.default.removeItem(at: sessionDirectory)
            throw error
        }
    }

    func updateMicrophone(_ state: MeetingMicrophoneState) {
        guard let target = self.currentTarget, !target.isManual, state != self.microphoneState else { return }
        let deviceChanged = state.deviceName != self.microphoneState.deviceName
        if state.isMuted != self.microphoneState.isMuted {
            self.logger.notice(
                "\(state.isMuted ? "Muting" : "Unmuting", privacy: .public) the recorded microphone to match Google Meet"
            )
        }
        self.microphoneGate.isMuted = state.isMuted
        self.microphoneState = state
        guard deviceChanged else { return }

        let previousSwitch = self.microphoneSwitchTask
        self.microphoneSwitchTask = Task { @MainActor [weak self] in
            await previousSwitch?.value
            await self?.switchMicrophone(to: state.deviceName)
        }
    }

    private func monitorHealth(start: Date, target: MeetingCaptureTarget) {
        health = CaptureHealth(start: start, includesSystem: target.includesSystemAudio)
        healthMonitor = Task { @MainActor [weak self] in
            var notified = Set<String>()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled, self.isRecording else { return }
                guard self.timeline.pausedAt == nil else { continue }
                let devices = MicrophoneDevices.inputDevices()
                if let input = self.recordingMicrophone, !devices.contains(where: { $0.uid == input.uid }) {
                    if let id = MicrophoneDevices.defaultInputDeviceID(), let replacement = devices.first(where: { $0.id == id }) {
                        do {
                            try self.fallbackMicrophone?.switchDevice(to: id)
                            if #available(macOS 15, *), !target.isManual {
                                try? await self.stream?.updateConfiguration(Self.streamConfiguration(microphone: replacement))
                            }
                            guard !Task.isCancelled, self.isRecording else { return }
                            self.recordingMicrophone = replacement
                            let message = "\(input.name) disconnected. Switched to \(replacement.name)."
                            self.report.warn(message)
                            NotificationManager.shared.notifyCaptureWarning(message)
                        } catch {
                            let message = "Microphone recovery failed. Retrying…"
                            self.report.warn(message)
                            if notified.insert(message).inserted { NotificationManager.shared.notifyCaptureWarning(message) }
                        }
                    } else {
                        let message = "Microphone disconnected. Waiting for an available input."
                        self.report.warn(message)
                        if notified.insert(message).inserted { NotificationManager.shared.notifyCaptureWarning(message) }
                    }
                }
                let free = try? self.sessionDirectory?.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage
                let warning = self.health?.warning(at: .now, muted: self.microphoneState.isMuted, freeBytes: free)
                if self.healthWarning != warning { self.healthWarning = warning }
                if let warning, notified.insert(warning).inserted {
                    self.report.warn(warning)
                    NotificationManager.shared.notifyCaptureWarning(warning)
                }
            }
        }
    }

    private func switchMicrophone(to deviceName: String?) async {
        guard self.isRecording, let stream = self.stream else { return }
        let microphone = self.microphoneDevice(named: deviceName)
        guard microphone?.uid != self.recordingMicrophone?.uid else { return }

        if #available(macOS 15, *) {
            do {
                try await stream.updateConfiguration(Self.streamConfiguration(microphone: microphone))
            } catch {
                self.logger.error("Could not switch the captured microphone: \(error.localizedDescription, privacy: .public)")
            }
        }
        do {
            try self.fallbackMicrophone?.switchDevice(to: microphone?.id ?? MicrophoneDevices.defaultInputDeviceID())
        } catch {
            self.logger.error("Could not switch the fallback microphone: \(error.localizedDescription, privacy: .public)")
        }
        self.recordingMicrophone = microphone
        self.logger.notice("Recording microphone: \(microphone?.name ?? "system default", privacy: .public)")
    }

    private func microphoneDevice(named deviceName: String?) -> MicrophoneDevice? {
        guard let deviceName else { return nil }
        let device = MicrophoneDeviceMatcher.device(named: deviceName, in: MicrophoneDevices.inputDevices())
        if device == nil {
            self.logger.error("Google Meet microphone \(deviceName, privacy: .public) has no matching input device")
        }
        return device
    }

    private func resetMicrophone() {
        healthMonitor?.cancel()
        healthMonitor = nil
        healthWarning = nil
        health = nil
        self.microphoneSwitchTask?.cancel()
        self.microphoneSwitchTask = nil
        self.microphoneGate.isMuted = false
        self.microphoneState = .systemDefault
        self.recordingMicrophone = nil
    }

    private static func streamConfiguration(
        microphone: MicrophoneDevice?,
        captureMicrophone: Bool = true
    ) -> SCStreamConfiguration {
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
            configuration.captureMicrophone = captureMicrophone
            if captureMicrophone {
                configuration.microphoneCaptureDeviceID = microphone?.uid
            }
        }
        return configuration
    }

    func stop() async throws -> URL {
        guard let streamOutput = self.streamOutput,
              let target = self.currentTarget,
              let startedAt = self.startedAt,
              let sessionDirectory = self.sessionDirectory
        else {
            throw MeetingRecordingError.notRecording
        }

        do {
            try await self.stream?.stopCapture()
        } catch {
            streamOutput.record(error: error)
        }

        self.fallbackMicrophone?.stop()
        let fallbackPart = self.fallbackMicrophone?.capturedPart
        self.fallbackMicrophone = nil

        let streamedParts = streamOutput.finish()
        let microphonePart = CapturedMeetingAudioPart.preferredMic(stream: streamedParts.microphone, fallback: fallbackPart)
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
        self.resetMicrophone()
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

        let captureDuration = timeline.elapsed(at: .now)
        do {
            let mix = sessionDirectory.appendingPathComponent("mix.m4a")
            try await MeetingAudioMixer.export(parts: parts, to: mix)
            self.lastLiveDraftHandoff = await self.liveTranscriber?.finishSession()
            report.finish(system: target.includesSystemAudio, micAudible: microphonePart?.hasAudibleAudio == true,
                          systemAudible: captureSummary.hasUsableSystemAudio, interrupted: streamOutput.captureError != nil)
            if let duration = microphonePart?.duration, duration + 3 < captureDuration {
                report.warn("Microphone track is shorter than the recording. Some speech may be missing.")
            }
            if let duration = streamedParts.systemAudio?.duration, duration + 3 < captureDuration {
                report.warn("System audio track is shorter than the recording.")
            }
            try report.retain(parts, paths: paths)
            let reference = liveTranscriber?.noteReference ?? TranscriptNoteReference(
                documentID: UUID().uuidString, baseName: destination.deletingPathExtension().lastPathComponent,
                originalFilename: destination.lastPathComponent, paths: paths)
            try TranscriptNoteRepository(paths: paths).update(reference) { $0.captureReport = report }
            if let preset = target.manualOptions?.preset {
                let intake = RecordingIntake(
                    preset: preset, baseName: reference.baseName, documentID: reference.documentID
                )
                try intake.publish(mix: mix, to: destination, paths: paths)
            } else {
                try CaptureLink(reference: reference, filename: destination.lastPathComponent)
                    .publish(mix: mix, destination: destination)
            }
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
        self.resetMicrophone()
        self.sessionDirectory = nil
        self.currentTarget = nil
        self.startedAt = nil
        self.lastCaptureSummary = nil
        self.lastLiveDraftHandoff = nil

        if let sessionDirectory {
            try? FileManager.default.removeItem(at: sessionDirectory)
        }
    }

    private static func resolveDisplay(target: MeetingCaptureTarget) async throws -> SCDisplay {
        let content = try await SCShareableContent.excludingDesktopWindows(
            true,
            onScreenWindowsOnly: false
        )
        if target.isManual {
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                ?? content.displays.first else { throw MeetingRecordingError.noDisplay }
            return display
        }
        guard let window = content.windows.first(where: { $0.windowID == target.windowID }) else {
            throw MeetingRecordingError.meetingWindowDisappeared
        }

        let display = content.displays.max { lhs, rhs in
            Self.intersectionArea(window.frame, lhs.frame) < Self.intersectionArea(window.frame, rhs.frame)
        }
        guard let display else { throw MeetingRecordingError.noDisplay }
        return display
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
        let prefix = target.manualOptions?.preset?.localOnly == true ? "LocalOnly-" : ""
        return "\(prefix)\(target.displayName) \(formatter.string(from: startedAt)).m4a"
    }
}

private final class MeetingAudioStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue: DispatchQueue
    private let systemWriter: CapturedAudioFileWriter
    private let microphoneWriter: CapturedAudioFileWriter
    private let liveAudioBuffer: LiveMeetingAudioBuffer?
    private let levelReporter: MeetingAudioLevelReporter
    private let microphoneGate: MicrophoneGate
    private let liveMicrophoneFeed: LiveMicrophoneFeed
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
        levelReporter: MeetingAudioLevelReporter,
        microphoneGate: MicrophoneGate,
        liveMicrophoneFeed: LiveMicrophoneFeed
    ) {
        self.queue = queue
        self.systemWriter = CapturedAudioFileWriter(url: systemAudioURL)
        self.microphoneWriter = CapturedAudioFileWriter(url: microphoneURL)
        self.liveAudioBuffer = liveAudioBuffer
        self.levelReporter = levelReporter
        self.microphoneGate = microphoneGate
        self.liveMicrophoneFeed = liveMicrophoneFeed
    }

    func stream(
        _: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard !microphoneGate.isPaused, sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }

        do {
            switch type {
            case .audio:
                if let buffer = try self.systemWriter.append(sampleBuffer) {
                    self.levelReporter.record(buffer, source: .system)
                    self.liveAudioBuffer?.append(buffer, source: .system)
                }
            case .microphone:
                if let buffer = try self.microphoneWriter.append(
                    sampleBuffer,
                    silenced: self.microphoneGate.isMuted
                ) {
                    self.levelReporter.record(buffer, source: .microphone)
                    if self.liveMicrophoneFeed.accepts(.screenCapture) {
                        self.liveAudioBuffer?.append(buffer, source: .microphone)
                    }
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
    private var formatAdapter: AudioFormatAdapter?
    private var firstPresentationTime: CMTime?
    private var frameCount: AVAudioFramePosition = 0
    private var peakAmplitude: Float = 0

    init(url: URL) {
        self.url = url
    }

    func append(_ sampleBuffer: CMSampleBuffer, silenced: Bool = false) throws -> AVAudioPCMBuffer? {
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
        if silenced {
            AudioBufferSilencer.silence(buffer)
        }

        if self.file == nil {
            let file = try AVAudioFile(
                forWriting: self.url,
                settings: format.settings,
                commonFormat: format.commonFormat,
                interleaved: format.isInterleaved
            )
            self.file = file
            self.formatAdapter = AudioFormatAdapter(outputFormat: file.processingFormat)
            self.firstPresentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        }

        if let formatAdapter = self.formatAdapter {
            let writable = try formatAdapter.adapt(buffer)
            try self.file?.write(from: writable)
            self.frameCount += AVAudioFramePosition(writable.frameLength)
        }
        if let bufferPeak = AudioSignalMeter.peakAmplitude(in: buffer) {
            self.peakAmplitude = max(self.peakAmplitude, bufferPeak)
        }
        return buffer
    }

    func finish() -> CapturedMeetingAudioPart? {
        let duration = file.map { Double($0.length) / $0.processingFormat.sampleRate }
        self.file = nil
        guard self.frameCount > 0 else { return nil }
        return CapturedMeetingAudioPart(
            url: self.url,
            presentationTime: self.firstPresentationTime,
            peakAmplitude: self.peakAmplitude, duration: duration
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
    private var formatAdapter: AudioFormatAdapter?
    private var wroteFrames = false
    private var peakAmplitude: Float = 0
    private let liveAudioBuffer: LiveMeetingAudioBuffer?
    private let levelReporter: MeetingAudioLevelReporter
    private let microphoneGate: MicrophoneGate
    private let liveMicrophoneFeed: LiveMicrophoneFeed
    private let engineLock = NSRecursiveLock()
    private var recordedDuration: TimeInterval?
    private var pinnedDeviceUID: String?
    private var isRunning = false
    private var isTapInstalled = false
    private var configurationObserver: NSObjectProtocol?

    var capturedPart: CapturedMeetingAudioPart? {
        self.lock.withLock {
            guard self.wroteFrames else { return nil }
            return CapturedMeetingAudioPart(url: self.url, presentationTime: nil, peakAmplitude: peakAmplitude,
                                            duration: recordedDuration)
        }
    }

    init(
        url: URL,
        liveAudioBuffer: LiveMeetingAudioBuffer? = nil,
        levelReporter: MeetingAudioLevelReporter,
        microphoneGate: MicrophoneGate,
        liveMicrophoneFeed: LiveMicrophoneFeed,
        pinnedDeviceUID: String? = nil
    ) {
        self.url = url
        self.liveAudioBuffer = liveAudioBuffer
        self.levelReporter = levelReporter
        self.microphoneGate = microphoneGate
        self.liveMicrophoneFeed = liveMicrophoneFeed
        self.pinnedDeviceUID = pinnedDeviceUID
    }

    func start(deviceID: AudioDeviceID?) throws {
        if let deviceID {
            try self.selectInputDevice(deviceID)
        }
        let format = self.engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw MeetingRecordingError.microphoneUnavailable(nil)
        }
        let file = try AVAudioFile(
            forWriting: self.url,
            settings: format.settings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
        self.lock.withLock {
            self.file = file
            self.formatAdapter = AudioFormatAdapter(outputFormat: file.processingFormat)
        }
        try self.engineLock.withLock {
            try self.startTap()
            self.isRunning = true
        }
        self.configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: self.engine,
            queue: nil
        ) { [weak self] _ in
            self?.restartAfterConfigurationChange()
        }
    }

    func switchDevice(to deviceID: AudioDeviceID?) throws {
        guard let deviceID else { return }
        try self.engineLock.withLock {
            guard self.isRunning else { return }
            self.removeTap()
            self.engine.stop()
            try self.selectInputDevice(deviceID)
            pinnedDeviceUID = MicrophoneDevices.inputDevices().first { $0.id == deviceID }?.uid
            try self.startTap()
        }
    }

    func stop() {
        if let configurationObserver = self.configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        self.engineLock.withLock {
            self.isRunning = false
            self.removeTap()
            self.engine.stop()
        }
        self.lock.withLock {
            recordedDuration = file.map { Double($0.length) / $0.processingFormat.sampleRate }
            self.file = nil
        }
    }

    private func restartAfterConfigurationChange() {
        self.engineLock.withLock {
            guard self.isRunning else { return }
            self.removeTap()
            if let pinnedDeviceUID {
                guard let device = MicrophoneDevices.inputDevices().first(where: { $0.uid == pinnedDeviceUID })
                else { return }
                self.engine.stop()
                guard (try? self.selectInputDevice(device.id)) != nil else { return }
            }
            try? self.startTap()
        }
    }

    private func startTap() throws {
        let input = self.engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw MeetingRecordingError.microphoneUnavailable(nil)
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        self.isTapInstalled = true
        self.engine.prepare()
        do {
            try self.engine.start()
        } catch {
            self.removeTap()
            self.engine.stop()
            throw error
        }
    }

    private func removeTap() {
        guard self.isTapInstalled else { return }
        self.engine.inputNode.removeTap(onBus: 0)
        self.isTapInstalled = false
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        guard !microphoneGate.isPaused else { return }
        if self.microphoneGate.isMuted {
            AudioBufferSilencer.silence(buffer)
        }
        self.levelReporter.record(buffer, source: .microphone)
        if self.liveMicrophoneFeed.accepts(.fallback) {
            self.liveAudioBuffer?.append(buffer, source: .microphone)
        }
        self.lock.withLock {
            do {
                guard let file = self.file, let formatAdapter = self.formatAdapter else { return }
                try file.write(from: formatAdapter.adapt(buffer))
                peakAmplitude = max(peakAmplitude, AudioSignalMeter.peakAmplitude(in: buffer) ?? 0)
                self.wroteFrames = self.wroteFrames || buffer.frameLength > 0
            } catch {
                self.wroteFrames = false
            }
        }
    }

    private func selectInputDevice(_ deviceID: AudioDeviceID) throws {
        guard let audioUnit = self.engine.inputNode.audioUnit else {
            throw MeetingRecordingError.microphoneSelectionFailed(kAudioUnitErr_Uninitialized)
        }
        var currentDevice: AudioDeviceID = 0
        var currentSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        if AudioUnitGetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &currentDevice,
            &currentSize
        ) == noErr, currentDevice == deviceID {
            return
        }
        var deviceID = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw MeetingRecordingError.microphoneSelectionFailed(status)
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
    case microphoneUnavailable(String?)
    case meetingWindowDisappeared
    case noDisplay
    case noAudioCaptured
    case unsupportedAudioFormat
    case audioBufferCopyFailed(OSStatus)
    case microphoneSelectionFailed(OSStatus)
    case cannotCreateExporter
    case exportFailed
    case mixFailed(underlying: Error, recoveryDirectory: URL)

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            "A recording is already active."
        case .notRecording:
            "No recording is active."
        case .microphonePermissionDenied:
            "Microphone access is required. Allow WhisperBar to use it in System Settings."
        case let .microphoneUnavailable(name):
            name.map { "The microphone “\($0)” is no longer available." } ?? "No microphone input is available."
        case .meetingWindowDisappeared:
            "The meeting window closed before recording could start."
        case .noDisplay:
            "No display was available for system audio capture."
        case .noAudioCaptured:
            "The recording ended before any audio was captured."
        case .unsupportedAudioFormat:
            "The captured meeting audio format is not supported."
        case let .audioBufferCopyFailed(status):
            "Could not copy captured audio (status \(status))."
        case let .microphoneSelectionFailed(status):
            "Could not select the meeting microphone (status \(status))."
        case .cannotCreateExporter:
            "Could not create the meeting audio exporter."
        case .exportFailed:
            "Could not export the mixed meeting audio."
        case let .mixFailed(underlying, recoveryDirectory):
            "Could not mix meeting audio: \(underlying.localizedDescription). Raw audio remains in \(recoveryDirectory.path)."
        }
    }
}
