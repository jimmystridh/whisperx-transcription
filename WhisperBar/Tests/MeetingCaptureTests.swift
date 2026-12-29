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

        #expect(MeetingWindowMatcher.meetingSoftware(for: teams) == .microsoftTeams)
        #expect(MeetingWindowMatcher.meetingSoftware(for: zoom) == .zoom)
    }

    @Test
    func recognizesGoogleMeetTitlesWithBrowserTabIndicators() {
        let playingAudio = Self.window(
            bundleIdentifier: "com.google.Chrome",
            title: "abc-defg-hij - Google Meet 🔊"
        )
        let recording = Self.window(
            bundleIdentifier: "com.google.Chrome",
            title: "Meet – wtx-rkxc-enz 🔴"
        )
        let edge = Self.window(
            bundleIdentifier: "com.microsoft.edgemac",
            title: "Google Meet – Weekly sync\u{200B}"
        )
        let meetRecordingInDrive = Self.window(
            bundleIdentifier: "com.google.Chrome",
            title: "mzs-kwpj-ntk (2026-11-04 09_32 GMT).mp4 - Google Drive 🔊"
        )

        #expect(MeetingWindowMatcher.meetingSoftware(for: playingAudio) == .googleMeet)
        #expect(MeetingWindowMatcher.meetingSoftware(for: recording) == .googleMeet)
        #expect(MeetingWindowMatcher.meetingSoftware(for: edge) == .googleMeet)
        #expect(MeetingWindowMatcher.meetingSoftware(for: meetRecordingInDrive) == nil)
    }

    @Test
    func ignoresSlackWindowTitlesWithoutCallAudio() {
        let huddleChannel = Self.window(
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            title: "huddle-planning (Channel) - Workspace - Slack"
        )
        let directMessage = Self.window(
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            title: "Callum Smith (DM) - Workspace - 3 new items - Slack"
        )

        #expect(MeetingWindowMatcher.meetingSoftware(for: huddleChannel) == nil)
        #expect(MeetingWindowMatcher.meetingSoftware(for: directMessage) == nil)
        #expect(MeetingTargetResolver.resolve(
            windows: [huddleChannel, directMessage],
            audioProcesses: [],
            activeTarget: nil
        ) == nil)
    }

    @Test
    func detectsSlackHuddleFromSlackCallAudio() {
        let mainWindow = Self.window(
            windowID: 7,
            processID: 2583,
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            applicationName: "Slack",
            title: "Engineering (Channel) - Workspace - Slack"
        )
        let hiddenWindow = Self.window(
            windowID: 8,
            processID: 2583,
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            applicationName: "Slack",
            title: "",
            isOnScreen: false
        )
        let huddleAudio = Self.audio(
            processID: 2583,
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            input: true,
            output: true
        )

        let target = MeetingTargetResolver.resolve(
            windows: [hiddenWindow, mainWindow],
            audioProcesses: [huddleAudio],
            activeTarget: nil
        )

        #expect(target?.software == .slackHuddle)
        #expect(target?.windowID == 7)
        #expect(target?.processID == 2583)
        #expect(target?.windowTitle == "Engineering (Channel) - Workspace - Slack")
    }

    @Test
    func ignoresSlackAudioThatIsNotACall() {
        let mainWindow = Self.window(
            processID: 2583,
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            title: "Engineering (Channel) - Workspace - Slack"
        )
        let recordingClip = Self.audio(
            processID: 2583,
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            input: true,
            output: false
        )
        let notificationSound = Self.audio(
            processID: 2583,
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            input: false,
            output: true
        )

        #expect(MeetingTargetResolver.resolve(
            windows: [mainWindow],
            audioProcesses: [recordingClip],
            activeTarget: nil
        ) == nil)
        #expect(MeetingTargetResolver.resolve(
            windows: [mainWindow],
            audioProcesses: [notificationSound],
            activeTarget: nil
        ) == nil)
    }

    @Test
    func keepsSlackHuddleActiveWhileSlackPlaysCallAudio() {
        let huddle = MeetingCaptureTarget(
            software: .slackHuddle,
            windowID: 7,
            processID: 2583,
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            applicationName: "Slack",
            windowTitle: "Engineering (Channel) - Workspace - Slack"
        )
        let mutedHuddleAudio = Self.audio(
            processID: 2583,
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            input: false,
            output: true
        )

        #expect(MeetingTargetResolver.resolve(
            windows: [],
            audioProcesses: [mutedHuddleAudio],
            activeTarget: huddle
        ) == huddle)
        #expect(MeetingTargetResolver.resolve(
            windows: [],
            audioProcesses: [],
            activeTarget: huddle
        ) == nil)
    }

    @Test
    func keepsGoogleMeetActiveAfterSwitchingTabsWhileBrowserUsesMicrophone() {
        let meeting = Self.target()
        let otherTab = Self.window(
            processID: 42,
            bundleIdentifier: "com.google.Chrome",
            title: "Inbox - Gmail"
        )
        let microphone = Self.audio(
            processID: 42,
            bundleIdentifier: "com.google.Chrome",
            input: true,
            output: true
        )

        #expect(MeetingTargetResolver.resolve(
            windows: [otherTab],
            audioProcesses: [microphone],
            activeTarget: meeting
        ) == meeting)
    }

    @Test
    func endsHiddenGoogleMeetWhenBrowserOnlyPlaysAudio() {
        let otherTab = Self.window(
            processID: 42,
            bundleIdentifier: "com.google.Chrome",
            title: "Music - YouTube"
        )
        let playback = Self.audio(
            processID: 42,
            bundleIdentifier: "com.google.Chrome",
            input: false,
            output: true
        )

        #expect(MeetingTargetResolver.resolve(
            windows: [otherTab],
            audioProcesses: [playback],
            activeTarget: Self.target()
        ) == nil)
    }

    @Test
    func browserMicrophoneAloneDoesNotStartAMeeting() {
        let otherTab = Self.window(
            processID: 42,
            bundleIdentifier: "com.google.Chrome",
            title: "Inbox - Gmail"
        )
        let microphone = Self.audio(
            processID: 42,
            bundleIdentifier: "com.google.Chrome",
            input: true,
            output: true
        )

        #expect(MeetingTargetResolver.resolve(
            windows: [otherTab],
            audioProcesses: [microphone],
            activeTarget: nil
        ) == nil)
    }

    @Test
    func attributesHelperAndAppShimAudioToTheMeetingBrowser() {
        let meetApp = MeetingCaptureTarget(
            software: .googleMeet,
            windowID: 10,
            processID: 77,
            bundleIdentifier: "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
            applicationName: "Google Meet",
            windowTitle: "Meet – 1-1"
        )
        let helper = Self.audio(
            processID: 1461,
            bundleIdentifier: "com.google.Chrome.helper",
            input: true,
            output: false
        )
        let otherApp = Self.audio(
            processID: 915,
            bundleIdentifier: "com.electron.wispr-flow",
            input: true,
            output: false
        )

        #expect(helper.belongs(to: meetApp))
        #expect(!otherApp.belongs(to: meetApp))
        #expect(MeetingTargetResolver.resolve(
            windows: [],
            audioProcesses: [otherApp],
            activeTarget: meetApp
        ) == nil)
    }

    @Test
    func refreshesActiveMeetingFromItsVisibleWindow() {
        let meeting = Self.target(windowID: 10)
        let renamed = Self.window(
            windowID: 20,
            processID: 42,
            bundleIdentifier: "com.google.Chrome",
            title: "Meet – Weekly sync"
        )

        let target = MeetingTargetResolver.resolve(
            windows: [renamed],
            audioProcesses: [],
            activeTarget: meeting
        )

        #expect(target?.windowID == 20)
        #expect(target?.meetingIdentity == meeting.meetingIdentity)
    }

    @Test
    func reportsAMeetingNameOnlyWhileRecording() {
        let target = Self.target()

        #expect(NativeTranscriptionStore.activeMeetingName(captureTarget: target, calendarTitle: "Lovisa") == "Lovisa")
        #expect(NativeTranscriptionStore.activeMeetingName(captureTarget: target, calendarTitle: "") == "Google Meet")
        #expect(NativeTranscriptionStore.activeMeetingName(captureTarget: nil, calendarTitle: "Lovisa") == nil)
        #expect(NativeTranscriptionStore.activeMeetingName(captureTarget: nil, calendarTitle: nil) == nil)
        #expect(NativeTranscriptionStore.activeMeetingName(
            captureTarget: target,
            meetingName: "Weekly sync",
            calendarTitle: "Lovisa"
        ) == "Weekly sync")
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
        #expect(detector.lastActiveTarget == nil)

        detector.target = nil
        await coordinator.scanNow()

        #expect(detector.lastActiveTarget == target)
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
    func manualMicrophoneRecordingDeliversAudioWithoutScreenCapturePermission() async {
        let microphone = MicrophoneDevice(id: 7, uid: "manual-mic-uid", name: "USB Microphone")
        let detector = FakeMeetingDetector(target: Self.target())
        let recorder = FakeMeetingRecorder(captureSummary: MeetingAudioCaptureSummary(
            capturedSystemAudio: false,
            capturedMicrophone: true
        ))
        let permission = FakeScreenCapturePermission()
        var deliveredURLs: [URL] = []
        let coordinator = MeetingCaptureCoordinator(
            detector: detector,
            recorder: recorder,
            startConfirmationCount: 1,
            endConfirmationCount: 1,
            screenCaptureAccessGranted: { permission.isGranted },
            requestScreenCaptureAccess: { permission.requestAccess() }
        ) { deliveredURLs.append($0) }

        await coordinator.startManualRecording(microphone: microphone, includeSystemAudio: false)
        #expect(coordinator.isRecording)
        #expect(recorder.lastStartedTarget?.isManual == true)
        #expect(recorder.lastStartedTarget?.includesSystemAudio == false)
        #expect(recorder.lastStartedTarget?.manualOptions?.microphone == microphone)
        #expect(permission.requestCount == 0)

        await coordinator.scanNow()
        detector.target = nil
        await coordinator.scanNow()
        #expect(coordinator.isRecording)
        #expect(recorder.startCount == 1)
        #expect(recorder.stopCount == 0)

        await coordinator.stopRecording()
        #expect(coordinator.state == .stopped)
        #expect(deliveredURLs == [recorder.outputURL])
        #expect(coordinator.warning == nil)
    }

    @MainActor
    @Test
    func manualRecordingSurvivesDisablingDetectionAndCanBeAborted() async {
        let detector = FakeMeetingDetector(target: nil)
        let recorder = FakeMeetingRecorder()
        var deliveredURLs: [URL] = []
        let coordinator = MeetingCaptureCoordinator(
            detector: detector,
            recorder: recorder,
            screenCaptureAccessGranted: { true }
        ) { deliveredURLs.append($0) }

        coordinator.startMonitoring()
        await coordinator.startManualRecording(microphone: nil, includeSystemAudio: false)
        #expect(coordinator.isMonitoring)
        #expect(coordinator.isRecording)

        await coordinator.stopMonitoring()
        #expect(!coordinator.isMonitoring)
        #expect(coordinator.isRecording)

        await coordinator.abortRecording()
        #expect(coordinator.state == .stopped)
        #expect(recorder.abortCount == 1)
        #expect(recorder.stopCount == 0)
        #expect(deliveredURLs.isEmpty)
    }

    @MainActor
    @Test
    func manualSystemAudioRecordingRequiresScreenCapturePermission() async {
        let detector = FakeMeetingDetector(target: nil)
        let recorder = FakeMeetingRecorder()
        let permission = FakeScreenCapturePermission()
        let coordinator = MeetingCaptureCoordinator(
            detector: detector,
            recorder: recorder,
            screenCaptureAccessGranted: { permission.isGranted },
            requestScreenCaptureAccess: { permission.requestAccess() }
        ) { _ in }

        await coordinator.startManualRecording(microphone: nil, includeSystemAudio: true)
        #expect(permission.requestCount == 1)
        #expect(recorder.startCount == 0)
        #expect(!coordinator.isRecording)
        let permissionError = coordinator.state
        await coordinator.scanNow()
        #expect(coordinator.state == permissionError)

        permission.isGranted = true
        await coordinator.startManualRecording(microphone: nil, includeSystemAudio: true)
        #expect(coordinator.isRecording)
        #expect(recorder.lastStartedTarget?.isManual == true)
        #expect(recorder.lastStartedTarget?.includesSystemAudio == true)
        await coordinator.abortRecording()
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
    func recoversOrphanTracksWithoutDeletingOrSendingThem() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(projectRoot: root, appSupport: root.appendingPathComponent("support"),
                             stateDirectory: root.appendingPathComponent("state"))
        try paths.createRuntimeDirectories()
        let folder = paths.meetingCaptureTemp.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mic = folder.appendingPathComponent("microphone-fallback.caf")
        let other = folder.appendingPathComponent("microphone.caf")
        try Self.writeTone(to: mic, frequency: 660)
        try Data("interrupted".utf8).write(to: other)
        let item = try #require(CaptureRecovery.scan(paths: paths).first)
        #expect(CaptureRecovery.bestTracks(item.tracks).count == 1)
        let url = try await item.recover(paths: paths)
        #expect(try RecordingIntake.read(for: url)?.preset.localOnly == true)
        #expect(FileManager.default.fileExists(atPath: mic.path))
        #expect(CaptureRecovery.scan(paths: paths).isEmpty)
        let player = RecordingPlayer()
        player.load(url)
        #expect(player.duration >= 0.2)
        player.seek(0.1)
        #expect(player.position == 0.1)
        player.seek(999)
        #expect(player.position == player.duration)
        player.load(nil)
        #expect(player.duration == 0)
    }

    @Test
    func healthDistinguishesSilenceMuteStallsAndLowDisk() {
        let start = Date()
        var health = CaptureHealth(start: start, includesSystem: true)
        let time = start.addingTimeInterval(31)
        health.record(MeetingAudioLevels(systemAmplitude: 0.2, microphoneAmplitude: 0), at: time)
        #expect(health.warning(at: time, muted: false, freeBytes: nil)?.contains("microphone") == true)
        #expect(health.warning(at: time, muted: true, freeBytes: nil) == nil)
        #expect(health.warning(at: time.addingTimeInterval(12), muted: false, freeBytes: nil)?.contains("stopped") == true)
        #expect(health.warning(at: time, muted: false, freeBytes: 100)?.contains("1 GB") == true)
        var manual = CaptureHealth(start: start, includesSystem: false)
        manual.record(MeetingAudioLevels(systemAmplitude: 0, microphoneAmplitude: 0.2), at: time)
        #expect(manual.warning(at: time, muted: false, freeBytes: nil) == nil)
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
        windowID: UInt32 = 1,
        processID: Int32 = 42,
        bundleIdentifier: String,
        applicationName: String = "Test",
        title: String,
        isOnScreen: Bool = true
    ) -> MeetingWindowDescriptor {
        MeetingWindowDescriptor(
            windowID: windowID,
            processID: processID,
            bundleIdentifier: bundleIdentifier,
            applicationName: applicationName,
            title: title,
            isOnScreen: isOnScreen,
            isActive: isOnScreen,
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800)
        )
    }

    private static func audio(
        processID: Int32,
        bundleIdentifier: String,
        input: Bool,
        output: Bool
    ) -> MeetingAudioProcess {
        MeetingAudioProcess(
            processID: processID,
            bundleIdentifier: bundleIdentifier,
            isCapturingInput: input,
            isPlayingOutput: output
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
    private(set) var lastActiveTarget: MeetingCaptureTarget?

    init(target: MeetingCaptureTarget?) {
        self.target = target
    }

    func detectMeeting(activeTarget: MeetingCaptureTarget?) async throws -> MeetingCaptureTarget? {
        self.detectCount += 1
        self.lastActiveTarget = activeTarget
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
    private(set) var lastStartedTarget: MeetingCaptureTarget?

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

    func start(target: MeetingCaptureTarget) async throws {
        self.startCount += 1
        self.lastStartedTarget = target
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
