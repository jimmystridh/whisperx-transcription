@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit
import CoreMedia
import Foundation
import Testing

@testable import WhisperBar

@Suite
struct MeetingCaptureTests {
    @Test
    func recognizesActiveGoogleMeetBrowserWindows() {
        let meet = Self.window(
            bundleIdentifier: "com.google.Chrome",
            title: "abc-defg-hij - Google Meet"
        )
        let meetURL = Self.window(
            bundleIdentifier: "com.apple.Safari",
            title: "meet.google.com/abc-defg-hij"
        )
        let liveChromeTitle = Self.window(
            bundleIdentifier: "com.google.Chrome",
            title: "Meet – wtx-rkxc-enz"
        )

        #expect(MeetingWindowMatcher.meetingSoftware(for: meet) == .googleMeet)
        #expect(MeetingWindowMatcher.meetingSoftware(for: meetURL) == .googleMeet)
        #expect(MeetingWindowMatcher.meetingSoftware(for: liveChromeTitle) == .googleMeet)
    }

    @Test
    func recognizesActiveGoogleMeetChromeAppWindow() {
        let meetPWA = Self.window(
            bundleIdentifier: "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
            applicationName: "Google Meet",
            title: "Meet – 1-1"
        )

        #expect(MeetingWindowMatcher.meetingSoftware(for: meetPWA) == .googleMeet)
    }

    @Test
    func ignoresGoogleMeetHomeAndUnrelatedBrowserWindows() {
        let home = Self.window(
            bundleIdentifier: "com.google.Chrome",
            title: "Google Meet"
        )
        let unrelated = Self.window(
            bundleIdentifier: "com.google.Chrome",
            title: "Project planning - Google Drive"
        )
        let pwaHome = Self.window(
            bundleIdentifier: "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
            applicationName: "Google Meet",
            title: "Google Meet"
        )
        let unrelatedChromeApp = Self.window(
            bundleIdentifier: "com.google.Chrome.app.fmpnliohjhemenmnlpbfagaolkdacoja",
            applicationName: "Claude",
            title: "Meet – project notes"
        )

        #expect(MeetingWindowMatcher.meetingSoftware(for: home) == nil)
        #expect(MeetingWindowMatcher.meetingSoftware(for: unrelated) == nil)
        #expect(MeetingWindowMatcher.meetingSoftware(for: pwaHome) == nil)
        #expect(MeetingWindowMatcher.meetingSoftware(for: unrelatedChromeApp) == nil)
    }

    @Test
    func recognizesNativeMeetingApplications() {
        let teams = Self.window(
            bundleIdentifier: "com.microsoft.teams2",
            title: "Weekly meeting | Microsoft Teams"
        )
        let zoom = Self.window(
            bundleIdentifier: "us.zoom.xos",
            title: "Zoom Meeting"
        )
        let slack = Self.window(
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            title: "Huddle | Engineering"
        )

        #expect(MeetingWindowMatcher.meetingSoftware(for: teams) == .microsoftTeams)
        #expect(MeetingWindowMatcher.meetingSoftware(for: zoom) == .zoom)
        #expect(MeetingWindowMatcher.meetingSoftware(for: slack) == .slackHuddle)
    }

    @Test
    func presenceTrackerDebouncesStartAndEnd() {
        let target = Self.target()
        var tracker = MeetingPresenceTracker(
            startConfirmationCount: 2,
            endConfirmationCount: 3
        )

        #expect(tracker.observe(target) == nil)
        #expect(tracker.observe(target) == .started(target))
        #expect(tracker.observe(nil) == nil)
        #expect(tracker.observe(nil) == nil)
        #expect(tracker.observe(nil) == .ended(target))
    }

    @Test
    func presenceTrackerKeepsMeetingActiveWhenBrowserWindowChanges() {
        let original = Self.target(windowID: 10)
        let replacement = Self.target(windowID: 20)
        var tracker = MeetingPresenceTracker(
            startConfirmationCount: 1,
            endConfirmationCount: 1
        )

        #expect(tracker.observe(original) == .started(original))
        #expect(tracker.observe(replacement) == nil)
        #expect(tracker.activeTarget == replacement)
    }

    @Test
    func recognizesScreenCapturePermissionDenial() {
        let denial = NSError(
            domain: SCStreamErrorDomain,
            code: SCStreamError.Code.userDeclined.rawValue
        )

        #expect(MeetingCaptureCoordinator.isScreenCapturePermissionDenied(denial))
        #expect(!MeetingCaptureCoordinator.isScreenCapturePermissionDenied(
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
        ))
    }

    @MainActor
    @Test
    func coordinatorStartsAndFinishesRecordingWhenMeetingEnds() async {
        let target = Self.target()
        let detector = FakeMeetingDetector(target: target)
        let recorder = FakeMeetingRecorder()
        var deliveredURLs: [URL] = []
        let coordinator = MeetingCaptureCoordinator(
            detector: detector,
            recorder: recorder,
            startConfirmationCount: 1,
            endConfirmationCount: 1
        ) { deliveredURLs.append($0) }

        await coordinator.scanNow()
        #expect(recorder.startCount == 1)
        #expect(coordinator.isRecording)

        detector.target = nil
        await coordinator.scanNow()

        #expect(recorder.stopCount == 1)
        #expect(deliveredURLs == [recorder.outputURL])
        #expect(coordinator.state == .stopped)
    }

    @MainActor
    @Test
    func coordinatorWarnsWhenRecordingContainsMicrophoneOnly() async {
        let target = Self.target()
        let detector = FakeMeetingDetector(target: target)
        let recorder = FakeMeetingRecorder(
            captureSummary: MeetingAudioCaptureSummary(
                capturedSystemAudio: false,
                capturedMicrophone: true
            )
        )
        var deliveredURLs: [URL] = []
        let coordinator = MeetingCaptureCoordinator(
            detector: detector,
            recorder: recorder,
            startConfirmationCount: 1,
            endConfirmationCount: 1
        ) { deliveredURLs.append($0) }

        await coordinator.scanNow()
        detector.target = nil
        await coordinator.scanNow()

        #expect(deliveredURLs == [recorder.outputURL])
        #expect(coordinator.warning?.contains("microphone audio only") == true)
    }

    @MainActor
    @Test
    func manualStopDoesNotRestartWhileSameMeetingRemainsVisible() async {
        let target = Self.target()
        let detector = FakeMeetingDetector(target: target)
        let recorder = FakeMeetingRecorder()
        let coordinator = MeetingCaptureCoordinator(
            detector: detector,
            recorder: recorder,
            startConfirmationCount: 1,
            endConfirmationCount: 1
        ) { _ in }

        await coordinator.scanNow()
        await coordinator.stopRecording()
        await coordinator.scanNow()

        #expect(recorder.startCount == 1)
        #expect(recorder.stopCount == 1)
        #expect(!coordinator.isRecording)
    }

    @MainActor
    @Test
    func abortDiscardsRecordingWithoutDeliveringOrRestartingIt() async {
        let target = Self.target()
        let detector = FakeMeetingDetector(target: target)
        let recorder = FakeMeetingRecorder()
        var deliveredURLs: [URL] = []
        let coordinator = MeetingCaptureCoordinator(
            detector: detector,
            recorder: recorder,
            startConfirmationCount: 1,
            endConfirmationCount: 1
        ) { deliveredURLs.append($0) }

        await coordinator.scanNow()
        await coordinator.abortRecording()
        await coordinator.scanNow()

        #expect(recorder.abortCount == 1)
        #expect(recorder.stopCount == 0)
        #expect(deliveredURLs.isEmpty)
        #expect(!coordinator.isRecording)
    }

    @MainActor
    @Test
    func resumesDetectionAutomaticallyAfterScreenPermissionIsGranted() async throws {
        let target = Self.target()
        let detector = FakeMeetingDetector(target: target)
        detector.error = NSError(
            domain: SCStreamErrorDomain,
            code: SCStreamError.Code.userDeclined.rawValue
        )
        let recorder = FakeMeetingRecorder()
        let permission = FakeScreenCapturePermission()
        let coordinator = MeetingCaptureCoordinator(
            detector: detector,
            recorder: recorder,
            pollInterval: .milliseconds(10),
            startConfirmationCount: 1,
            endConfirmationCount: 1,
            screenCaptureAccessGranted: { permission.isGranted },
            requestScreenCaptureAccess: { permission.requestAccess() }
        ) { _ in }

        coordinator.startMonitoring()
        for _ in 0 ..< 100 {
            if case .error = coordinator.state { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!coordinator.isRecording)

        detector.error = nil
        permission.isGranted = true
        for _ in 0 ..< 100 where !coordinator.isRecording {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(coordinator.isRecording)
        #expect(recorder.startCount == 1)
        await coordinator.stopMonitoring(deliverRecording: false)
    }

    @MainActor
    @Test
    func requestsScreenCaptureAccessBeforeStartingDetection() async throws {
        let target = Self.target()
        let detector = FakeMeetingDetector(target: target)
        let recorder = FakeMeetingRecorder()
        let permission = FakeScreenCapturePermission(requestResult: true)
        let coordinator = MeetingCaptureCoordinator(
            detector: detector,
            recorder: recorder,
            pollInterval: .milliseconds(10),
            startConfirmationCount: 1,
            endConfirmationCount: 1,
            screenCaptureAccessGranted: { permission.isGranted },
            requestScreenCaptureAccess: { permission.requestAccess() }
        ) { _ in }

        coordinator.startMonitoring()
        for _ in 0 ..< 100 where !coordinator.isRecording {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(permission.requestCount == 1)
        #expect(detector.detectCount >= 1)
        #expect(coordinator.isRecording)
        await coordinator.stopMonitoring(deliverRecording: false)
    }

    @MainActor
    @Test
    func mixesSystemAndMicrophoneTracksIntoM4A() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let systemURL = directory.appendingPathComponent("system.caf")
        let microphoneURL = directory.appendingPathComponent("microphone.caf")
        let outputURL = directory.appendingPathComponent("meeting.m4a")
        try Self.writeTone(to: systemURL, frequency: 440)
        try Self.writeTone(to: microphoneURL, frequency: 660)

        try await MeetingAudioMixer.export(
            parts: [
                CapturedMeetingAudioPart(
                    url: systemURL,
                    presentationTime: CMTime(seconds: 10, preferredTimescale: 48_000)
                ),
                CapturedMeetingAudioPart(
                    url: microphoneURL,
                    presentationTime: CMTime(seconds: 10.02, preferredTimescale: 48_000)
                ),
            ],
            to: outputURL
        )

        let outputAsset = AVURLAsset(url: outputURL)
        let duration = try await outputAsset.load(.duration).seconds
        #expect(FileManager.default.fileExists(atPath: outputURL.path))
        #expect(duration >= 0.2)
    }

    @Test
    func distinguishesAudibleAndSilentSystemAudio() {
        let format = AVAudioFormat(
            standardFormatWithSampleRate: 48_000,
            channels: 2
        )!
        let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: 256
        )!
        buffer.frameLength = 256

        #expect(AudioSignalMeter.peakAmplitude(in: buffer) == 0)

        buffer.floatChannelData?[1][120] = 0.25

        #expect(AudioSignalMeter.peakAmplitude(in: buffer) == 0.25)
    }

    private static func window(
        bundleIdentifier: String,
        applicationName: String = "Test",
        title: String
    ) -> MeetingWindowDescriptor {
        MeetingWindowDescriptor(
            windowID: 1,
            processID: 42,
            bundleIdentifier: bundleIdentifier,
            applicationName: applicationName,
            title: title,
            isOnScreen: true,
            isActive: true,
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800)
        )
    }

    private static func target(windowID: UInt32 = 10) -> MeetingCaptureTarget {
        MeetingCaptureTarget(
            software: .googleMeet,
            windowID: windowID,
            processID: 42,
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            windowTitle: "abc-defg-hij - Google Meet"
        )
    }

    private static func writeTone(to url: URL, frequency: Double) throws {
        let sampleRate = 48_000.0
        let frameCount = AVAudioFrameCount(sampleRate * 0.25)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        let samples = buffer.floatChannelData![0]

        for frame in 0 ..< Int(frameCount) {
            samples[frame] = Float(sin(2 * Double.pi * frequency * Double(frame) / sampleRate) * 0.2)
        }
        try file.write(from: buffer)
    }
}

@MainActor
private final class FakeMeetingDetector: MeetingDetecting {
    var target: MeetingCaptureTarget?
    var error: Error?
    private(set) var detectCount = 0

    init(target: MeetingCaptureTarget?) {
        self.target = target
    }

    func detectMeeting() async throws -> MeetingCaptureTarget? {
        self.detectCount += 1
        if let error = self.error {
            throw error
        }
        return self.target
    }
}

@MainActor
private final class FakeScreenCapturePermission {
    var isGranted = false
    private(set) var requestCount = 0
    private let requestResult: Bool

    init(requestResult: Bool = false) {
        self.requestResult = requestResult
    }

    func requestAccess() -> Bool {
        self.requestCount += 1
        if self.requestResult {
            self.isGranted = true
        }
        return self.requestResult
    }
}

@MainActor
private final class FakeMeetingRecorder: MeetingAudioRecording {
    let outputURL = URL(fileURLWithPath: "/tmp/fake-meeting.m4a")
    let captureSummary: MeetingAudioCaptureSummary
    private(set) var isRecording = false
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var abortCount = 0

    var lastCaptureSummary: MeetingAudioCaptureSummary? {
        self.stopCount > 0 ? self.captureSummary : nil
    }

    init(
        captureSummary: MeetingAudioCaptureSummary = MeetingAudioCaptureSummary(
            capturedSystemAudio: true,
            capturedMicrophone: true
        )
    ) {
        self.captureSummary = captureSummary
    }

    func start(target _: MeetingCaptureTarget) async throws {
        self.startCount += 1
        self.isRecording = true
    }

    func stop() async throws -> URL {
        self.stopCount += 1
        self.isRecording = false
        return self.outputURL
    }

    func abort() async {
        self.abortCount += 1
        self.isRecording = false
    }
}
