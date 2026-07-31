import Combine
import CoreGraphics
import Foundation
import OSLog
@preconcurrency import ScreenCaptureKit

@MainActor
protocol MeetingDetecting: AnyObject {
    func detectMeeting() async throws -> MeetingCaptureTarget?
}

@MainActor
protocol MeetingAudioRecording: AnyObject {
    var isRecording: Bool { get }
    var lastCaptureSummary: MeetingAudioCaptureSummary? { get }
    func start(target: MeetingCaptureTarget) async throws
    func stop() async throws -> URL
    func abort() async
}

extension MeetingDetector: MeetingDetecting {}
extension MeetingAudioRecorder: MeetingAudioRecording {}

enum MeetingPresenceEvent: Equatable, Sendable {
    case started(MeetingCaptureTarget)
    case ended(MeetingCaptureTarget)
}

struct MeetingPresenceTracker: Sendable {
    let startConfirmationCount: Int
    let endConfirmationCount: Int

    private(set) var activeTarget: MeetingCaptureTarget?
    private var pendingIdentity: String?
    private var pendingTarget: MeetingCaptureTarget?
    private var matchingScans = 0
    private var missingScans = 0

    init(startConfirmationCount: Int = 2, endConfirmationCount: Int = 3) {
        self.startConfirmationCount = max(1, startConfirmationCount)
        self.endConfirmationCount = max(1, endConfirmationCount)
    }

    mutating func observe(_ target: MeetingCaptureTarget?) -> MeetingPresenceEvent? {
        if let activeTarget {
            if let target, target.meetingIdentity == activeTarget.meetingIdentity {
                self.activeTarget = target
                self.missingScans = 0
                return nil
            }

            self.missingScans += 1
            guard self.missingScans >= self.endConfirmationCount else { return nil }
            self.reset()
            return .ended(activeTarget)
        }

        guard let target else {
            self.pendingIdentity = nil
            self.pendingTarget = nil
            self.matchingScans = 0
            return nil
        }

        if self.pendingIdentity == target.meetingIdentity {
            self.matchingScans += 1
            self.pendingTarget = target
        } else {
            self.pendingIdentity = target.meetingIdentity
            self.pendingTarget = target
            self.matchingScans = 1
        }

        guard self.matchingScans >= self.startConfirmationCount else { return nil }
        let confirmedTarget = self.pendingTarget ?? target
        self.activeTarget = confirmedTarget
        self.pendingIdentity = nil
        self.pendingTarget = nil
        self.matchingScans = 0
        self.missingScans = 0
        return .started(confirmedTarget)
    }

    mutating func reset() {
        self.activeTarget = nil
        self.pendingIdentity = nil
        self.pendingTarget = nil
        self.matchingScans = 0
        self.missingScans = 0
    }
}

enum MeetingCaptureState: Equatable, Sendable {
    case stopped
    case monitoring
    case starting(MeetingCaptureTarget)
    case recording(MeetingCaptureTarget, startedAt: Date)
    case finishing(MeetingCaptureTarget)
    case error(String)
}

@MainActor
final class MeetingCaptureCoordinator: ObservableObject {
    @Published private(set) var state: MeetingCaptureState = .stopped
    @Published private(set) var warning: String?

    private let detector: any MeetingDetecting
    private let recorder: any MeetingAudioRecording
    private let pollInterval: Duration
    private let screenCaptureAccessGranted: @MainActor @Sendable () -> Bool
    private let requestScreenCaptureAccess: @MainActor @Sendable () -> Bool
    private let onRecordingReady: @MainActor (URL) -> Void
    private let logger = Logger(subsystem: "com.whisperx.whisperbar", category: "meeting")
    private var presenceTracker: MeetingPresenceTracker
    private var monitorTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?
    private var suppressedMeetingIdentity: String?
    private var completedInitialScan = false

    var isMonitoring: Bool {
        self.monitorTask != nil
    }

    var isRecording: Bool {
        if case .recording = self.state { return true }
        return false
    }

    var currentTarget: MeetingCaptureTarget? {
        switch self.state {
        case let .starting(target), let .recording(target, _), let .finishing(target):
            target
        case .stopped, .monitoring, .error:
            nil
        }
    }

    init(
        detector: any MeetingDetecting,
        recorder: any MeetingAudioRecording,
        pollInterval: Duration = .seconds(2),
        startConfirmationCount: Int = 2,
        endConfirmationCount: Int = 3,
        screenCaptureAccessGranted: @escaping @MainActor @Sendable () -> Bool = {
            CGPreflightScreenCaptureAccess()
        },
        requestScreenCaptureAccess: @escaping @MainActor @Sendable () -> Bool = {
            CGRequestScreenCaptureAccess()
        },
        onRecordingReady: @escaping @MainActor (URL) -> Void
    ) {
        self.detector = detector
        self.recorder = recorder
        self.pollInterval = pollInterval
        self.screenCaptureAccessGranted = screenCaptureAccessGranted
        self.presenceTracker = MeetingPresenceTracker(
            startConfirmationCount: startConfirmationCount,
            endConfirmationCount: endConfirmationCount
        )
        self.onRecordingReady = onRecordingReady
        self.requestScreenCaptureAccess = requestScreenCaptureAccess
    }

    convenience init(paths: AppPaths = .live, onRecordingReady: @escaping @MainActor (URL) -> Void) {
        self.init(
            detector: MeetingDetector(),
            recorder: MeetingAudioRecorder(paths: paths),
            onRecordingReady: onRecordingReady
        )
    }

    func startMonitoring() {
        guard self.monitorTask == nil, self.permissionTask == nil else { return }

        guard self.screenCaptureAccessGranted() || self.requestScreenCaptureAccess() else {
            self.suspendForScreenCapturePermission()
            return
        }

        self.permissionTask?.cancel()
        self.permissionTask = nil
        self.state = .monitoring
        self.logger.info("Automatic meeting detection started")
        self.monitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.scanNow()
                do {
                    try await Task.sleep(for: self.pollInterval)
                } catch {
                    return
                }
            }
        }
    }

    func stopMonitoring(deliverRecording: Bool = true) async {
        self.monitorTask?.cancel()
        self.monitorTask = nil
        self.permissionTask?.cancel()
        self.permissionTask = nil

        if self.recorder.isRecording {
            if deliverRecording {
                await self.finishRecording(deliverRecording: true)
            } else {
                await self.discardRecording()
            }
        }
        self.presenceTracker.reset()
        self.suppressedMeetingIdentity = nil
        self.state = .stopped
        self.completedInitialScan = false
        self.logger.info("Automatic meeting detection stopped")
    }

    func stopRecording() async {
        guard self.recorder.isRecording else { return }
        await self.finishRecording(deliverRecording: true)
    }

    func abortRecording() async {
        guard self.recorder.isRecording else { return }
        await self.discardRecording()
    }

    func retryDetection() {
        self.permissionTask?.cancel()
        self.permissionTask = nil
        self.suppressedMeetingIdentity = nil
        self.presenceTracker.reset()
        if self.monitorTask == nil {
            self.startMonitoring()
        } else {
            self.state = .monitoring
        }
    }

    func scanNow() async {
        do {
            let detectedTarget = try await self.detector.detectMeeting()
            if !self.completedInitialScan {
                self.completedInitialScan = true
                self.logger.info("Meeting window scan is active")
            }

            if let suppressedMeetingIdentity = self.suppressedMeetingIdentity {
                if detectedTarget?.meetingIdentity == suppressedMeetingIdentity {
                    return
                }
                self.suppressedMeetingIdentity = nil
            }

            guard let event = self.presenceTracker.observe(detectedTarget) else {
                if !self.recorder.isRecording, self.state != .monitoring {
                    self.state = .monitoring
                }
                return
            }

            switch event {
            case let .started(target):
                await self.startRecording(target: target)
            case .ended:
                await self.finishRecording(deliverRecording: true)
            }
        } catch {
            if Self.isScreenCapturePermissionDenied(error) {
                self.suspendForScreenCapturePermission()
                return
            }
            self.logger.error("Meeting detection failed: \(error.localizedDescription, privacy: .public)")
            self.state = .error(error.localizedDescription)
        }
    }

    nonisolated static func isScreenCapturePermissionDenied(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == SCStreamErrorDomain
            && error.code == SCStreamError.Code.userDeclined.rawValue
    }

    private func suspendForScreenCapturePermission() {
        let message = "Screen & System Audio Recording access is required. WhisperBar will resume automatically after it is enabled in System Settings."
        self.logger.error("Meeting detection stopped because screen capture access was denied")
        self.state = .error(message)
        self.monitorTask?.cancel()
        self.monitorTask = nil
        self.waitForScreenCapturePermission()
    }

    private func waitForScreenCapturePermission() {
        self.permissionTask?.cancel()
        let pollInterval = self.pollInterval
        let screenCaptureAccessGranted = self.screenCaptureAccessGranted

        self.permissionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: pollInterval)
                } catch {
                    return
                }
                guard screenCaptureAccessGranted() else { continue }
                guard let self else { return }
                self.permissionTask = nil
                self.logger.info("Screen capture access granted; resuming meeting detection")
                self.startMonitoring()
                return
            }
        }
    }

    private func startRecording(target: MeetingCaptureTarget) async {
        self.warning = nil
        self.state = .starting(target)
        self.logger.info("Detected \(target.displayName, privacy: .public); starting audio capture")
        do {
            try await self.recorder.start(target: target)
            self.state = .recording(target, startedAt: Date())
            self.logger.info("Recording \(target.displayName, privacy: .public)")
        } catch {
            self.presenceTracker.reset()
            self.suppressedMeetingIdentity = target.meetingIdentity
            self.state = .error(error.localizedDescription)
            self.logger.error("Could not start meeting capture: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func finishRecording(deliverRecording: Bool) async {
        guard let target = self.currentTarget ?? self.presenceTracker.activeTarget else { return }
        self.state = .finishing(target)
        self.logger.info("Finishing \(target.displayName, privacy: .public) recording")
        self.suppressedMeetingIdentity = target.meetingIdentity
        self.presenceTracker.reset()

        do {
            let recordingURL = try await self.recorder.stop()
            if let summary = self.recorder.lastCaptureSummary,
               !summary.hasUsableSystemAudio
            {
                self.warning = "No meeting audio was captured. The recording contains microphone audio only."
                self.logger.error(
                    "Meeting recording contains microphone audio only; no usable system audio was captured"
                )
            }
            if deliverRecording {
                self.onRecordingReady(recordingURL)
            }
            self.state = self.isMonitoring ? .monitoring : .stopped
            self.logger.info("Meeting recording ready: \(recordingURL.lastPathComponent, privacy: .public)")
        } catch {
            self.state = .error(error.localizedDescription)
            self.logger.error("Could not finish meeting capture: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func discardRecording() async {
        guard let target = self.currentTarget ?? self.presenceTracker.activeTarget else { return }
        self.state = .finishing(target)
        self.logger.info("Aborting \(target.displayName, privacy: .public) recording")
        self.suppressedMeetingIdentity = target.meetingIdentity
        self.presenceTracker.reset()
        await self.recorder.abort()
        self.state = self.isMonitoring ? .monitoring : .stopped
        self.logger.info("Meeting recording aborted and discarded")
    }
}
