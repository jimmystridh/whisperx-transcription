@preconcurrency import AVFoundation
import Foundation
import Testing

@testable import WhisperBar

@Suite
struct BrowserMeetBridgeTests {
    @Test
    func convertsChromeMicrophoneLabelsToDeviceNames() {
        #expect(ChromeMicrophoneLabel.deviceName(from: "Default - RODE NT-USB (19f7:0003)") == "RODE NT-USB")
        #expect(ChromeMicrophoneLabel.deviceName(from: "MacBook Pro Microphone (Built-in)") == "MacBook Pro Microphone")
        #expect(ChromeMicrophoneLabel.deviceName(from: "BlackHole 16ch (Virtual)") == "BlackHole 16ch")
        #expect(ChromeMicrophoneLabel.deviceName(from: "Aggregate Device (Aggregate)") == "Aggregate Device")
        #expect(ChromeMicrophoneLabel.deviceName(from: "AirPods Pro (Bluetooth)") == "AirPods Pro")
        #expect(ChromeMicrophoneLabel.deviceName(from: "Studio Mic (Left)") == "Studio Mic (Left)")
    }

    @Test
    func matchesMicrophoneDevicesByName() {
        let devices = [
            MicrophoneDevice(id: 136, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone"),
            MicrophoneDevice(id: 155, uid: "AppleUSBAudioEngine:RODE", name: "RODE NT-USB"),
        ]

        #expect(MicrophoneDeviceMatcher.device(named: "rode nt-usb", in: devices)?.id == 155)
        #expect(MicrophoneDeviceMatcher.device(named: "MacBook Pro Microphone", in: devices)?.id == 136)
        #expect(MicrophoneDeviceMatcher.device(named: "Jabra Evolve2", in: devices) == nil)
    }

    @Test
    func decodesExtensionReports() throws {
        let json = """
        {"version":1,"meetingCode":"oqu-rmnf-dea","title":"Meet – oqu-rmnf-dea","inCall":true,\
        "hasJoined":true,"microphoneMuted":true,\
        "microphone":{"label":"MacBook Pro Microphone (Built-in)","deviceId":"5db0bf8f3de5"},\
        "tabId":812,"closed":false}
        """
        let report = try JSONDecoder().decode(BrowserMeetReport.self, from: Data(json.utf8))

        #expect(report.tabID == 812)
        #expect(report.microphone?.deviceID == "5db0bf8f3de5")
        #expect(MeetingMicrophoneState(report: report) == MeetingMicrophoneState(
            deviceName: "MacBook Pro Microphone",
            isMuted: true
        ))
    }

    @Test
    func followsSystemDefaultWhenMeetUsesTheDefaultMicrophone() {
        let report = Self.report(microphone: .init(label: "Default - RODE NT-USB (19f7:0003)", deviceID: "default"))

        #expect(MeetingMicrophoneState(report: report).deviceName == nil)
    }

    @Test
    func onlyMutesWhileInTheCall() {
        let greenRoom = Self.report(inCall: false, hasJoined: false, muted: true)

        #expect(!MeetingMicrophoneState(report: greenRoom).isMuted)
    }

    @Test
    func matchesTheCallReportForTheRecordedMeeting() {
        let recorded = Self.report(tabID: 1, code: "abc-defg-hij", title: "Meet – Weekly sync", muted: true)
        let other = Self.report(tabID: 2, code: "xyz-wxyz-xyz", title: "Meet – xyz-wxyz-xyz", muted: false)
        let target = Self.target(title: "Meet – Weekly sync 🔊")
        let codeTarget = Self.target(title: "Meet – xyz-wxyz-xyz")

        #expect(BrowserMeetMatcher.callReport(for: target, in: [other, recorded]) == recorded)
        #expect(BrowserMeetMatcher.callReport(for: codeTarget, in: [recorded, other]) == other)
        #expect(BrowserMeetMatcher.callReport(for: Self.target(title: "Inbox - Gmail"), in: [recorded]) == recorded)
        #expect(BrowserMeetMatcher.callReport(for: Self.target(title: "Inbox - Gmail"), in: [recorded, other]) == nil)
    }

    @Test
    func ignoresBrowserReportsForOtherMeetingApps() {
        let slack = MeetingCaptureTarget(
            software: .slackHuddle,
            windowID: 7,
            processID: 2583,
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            applicationName: "Slack",
            windowTitle: "Engineering - Slack"
        )

        #expect(MeetingMicrophoneState.forTarget(slack, reports: [Self.report(muted: true)]) == .systemDefault)
    }

    @Test
    func endsGoogleMeetWhenTheExtensionReportsTheCallWasLeft() {
        let leftTab = Self.report(code: "oqu-rmnf-dea", title: "Meet – oqu-rmnf-dea", inCall: false, hasJoined: true)
        let window = MeetingWindowDescriptor(
            windowID: 3,
            processID: 1461,
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            title: "Meet – oqu-rmnf-dea",
            isOnScreen: true,
            isActive: true,
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800)
        )

        #expect(BrowserMeetMatcher.leftMeetingKeys(in: [leftTab]) == ["oqu-rmnf-dea"])
        #expect(MeetingTargetResolver.resolve(windows: [window], audioProcesses: [], activeTarget: nil) != nil)
        #expect(MeetingTargetResolver.resolve(
            windows: [window],
            audioProcesses: [],
            activeTarget: nil,
            browserReports: [leftTab]
        ) == nil)
    }

    @Test
    func detectsGoogleMeetAppCallsFromTheExtensionWhenTheTitleIsGeneric() {
        let meetApp = Self.meetAppWindow(title: "Google Meet 🔊")
        let chrome = MeetingWindowDescriptor(
            windowID: 9,
            processID: 29565,
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            title: "Administration Cloud",
            isOnScreen: true,
            isActive: true,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000)
        )
        let call = Self.report(code: "zgp-kibu-bzw", title: "Google Meet")
        let greenRoom = Self.report(code: "zgp-kibu-bzw", title: "Google Meet", inCall: false, hasJoined: false)

        #expect(MeetingTargetResolver.resolve(windows: [chrome, meetApp], audioProcesses: [], activeTarget: nil) == nil)
        #expect(MeetingTargetResolver.resolve(
            windows: [chrome, meetApp],
            audioProcesses: [],
            activeTarget: nil,
            browserReports: [greenRoom]
        ) == nil)

        let target = MeetingTargetResolver.resolve(
            windows: [chrome, meetApp],
            audioProcesses: [],
            activeTarget: nil,
            browserReports: [call]
        )
        #expect(target?.software == .googleMeet)
        #expect(target?.windowID == meetApp.windowID)
    }

    @Test
    func endsGoogleMeetAppCallsWhenTheExtensionReportsTheCallWasLeft() throws {
        let meetApp = Self.meetAppWindow(title: "Google Meet")
        let chromeMicrophone = MeetingAudioProcess(
            processID: 29565,
            bundleIdentifier: "com.google.Chrome",
            isCapturingInput: true,
            isPlayingOutput: true
        )
        let active = try #require(MeetingTargetResolver.resolve(
            windows: [meetApp],
            audioProcesses: [chromeMicrophone],
            activeTarget: nil,
            browserReports: [Self.report(title: "Google Meet")]
        ))

        #expect(MeetingTargetResolver.resolve(
            windows: [meetApp],
            audioProcesses: [chromeMicrophone],
            activeTarget: active
        ) == active)
        #expect(MeetingTargetResolver.resolve(
            windows: [meetApp],
            audioProcesses: [chromeMicrophone],
            activeTarget: active,
            browserReports: [Self.report(title: "Google Meet", inCall: false, hasJoined: true)]
        ) == nil)
    }

    @Test
    func keepsMeetingsThatAreStillActiveInAnotherTab() {
        let left = Self.report(tabID: 1, title: "Meet – oqu-rmnf-dea", inCall: false, hasJoined: true)
        let rejoined = Self.report(tabID: 2, title: "Meet – oqu-rmnf-dea", inCall: true, hasJoined: true)
        let greenRoom = Self.report(tabID: 3, title: "Meet – new-room-xyz", inCall: false, hasJoined: false)

        #expect(BrowserMeetMatcher.leftMeetingKeys(in: [left, rejoined, greenRoom]).isEmpty)
    }

    @Test
    func parsesExtensionHTTPRequests() throws {
        let body = #"{"tabId":1}"#
        let request = "POST /v1/meet HTTP/1.1\r\nHost: 127.0.0.1:47842\r\nOrigin: \(BrowserExtensionServer.allowedOrigin)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let data = Data(request.utf8)

        #expect(ExtensionHTTPRequest.parse(data.prefix(20)) == .incomplete)
        #expect(ExtensionHTTPRequest.parse(data.dropLast(3)) == .incomplete)
        #expect(ExtensionHTTPRequest.parse(Data("garbage\r\n\r\n".utf8)) == .invalid)
        guard case let .complete(parsed) = ExtensionHTTPRequest.parse(data) else {
            Issue.record("Expected a complete request")
            return
        }
        #expect(parsed.method == "POST")
        #expect(parsed.path == "/v1/meet")
        #expect(parsed.headers["origin"] == BrowserExtensionServer.allowedOrigin)
        #expect(String(data: parsed.body, encoding: .utf8) == body)
    }

    @Test
    func acceptsReportsOnlyFromTheWhisperBarExtension() throws {
        let body = try JSONEncoder().encode(Self.report())
        let request = { (origin: String, path: String) in
            ExtensionHTTPRequest(method: "POST", path: path, headers: ["origin": origin], body: body)
        }

        #expect(BrowserExtensionServer.outcome(for: request(BrowserExtensionServer.allowedOrigin, "/v1/meet"))
            == .accepted(Self.report()))
        #expect(BrowserExtensionServer.outcome(for: request("https://evil.example", "/v1/meet"))
            == .rejected(status: 403, reason: "unexpected origin"))
        #expect(BrowserExtensionServer.outcome(for: request(BrowserExtensionServer.allowedOrigin, "/other"))
            == .rejected(status: 404, reason: "unknown endpoint"))
        #expect(BrowserExtensionServer.outcome(for: ExtensionHTTPRequest(
            method: "POST",
            path: "/v1/meet",
            headers: ["origin": BrowserExtensionServer.allowedOrigin],
            body: Data("{}".utf8)
        )) == .rejected(status: 400, reason: "malformed report"))
    }

    @MainActor
    @Test
    func bridgeForgetsClosedAndStaleTabs() {
        let bridge = BrowserMeetingBridge()
        let start = Date(timeIntervalSince1970: 1_000)

        bridge.receive(Self.report(tabID: 1), at: start)
        bridge.receive(Self.report(tabID: 2), at: start.addingTimeInterval(1))
        #expect(bridge.reports.map(\.tabID) == [2, 1])
        #expect(bridge.isExtensionConnected(at: start.addingTimeInterval(2)))

        bridge.receive(Self.report(tabID: 2, closed: true), at: start.addingTimeInterval(2))
        #expect(bridge.reports.map(\.tabID) == [1])

        bridge.removeExpiredReports(now: start.addingTimeInterval(BrowserMeetingBridge.reportLifetime + 1))
        #expect(bridge.reports.isEmpty)
        #expect(!bridge.isExtensionConnected(at: start.addingTimeInterval(BrowserMeetingBridge.reportLifetime + 3)))
    }

    @Test
    func silencesMutedMicrophoneBuffers() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128))
        buffer.frameLength = 128
        buffer.floatChannelData?[0][10] = 0.5
        buffer.floatChannelData?[1][64] = -0.25

        AudioBufferSilencer.silence(buffer)

        #expect(AudioSignalMeter.peakAmplitude(in: buffer) == 0)
        #expect(buffer.frameLength == 128)
    }

    @Test
    func adaptsMicrophoneBuffersToTheRecordingFormat() throws {
        let recordingFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let bluetoothFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: bluetoothFormat, frameCapacity: 2_400))
        input.frameLength = 2_400
        for frame in 0 ..< 2_400 {
            input.floatChannelData?[0][frame] = Float(sin(Double(frame) * 0.05) * 0.3)
        }
        let adapter = AudioFormatAdapter(outputFormat: recordingFormat)

        let sameFormat = try #require(AVAudioPCMBuffer(pcmFormat: recordingFormat, frameCapacity: 16))
        #expect(try adapter.adapt(sameFormat) === sameFormat)

        let adapted = try adapter.adapt(input)
        #expect(adapted.format.isEqual(recordingFormat))
        #expect(adapted.frameLength > 4_000)
        #expect((AudioSignalMeter.peakAmplitude(in: adapted) ?? 0) > 0.1)
    }

    @Test
    func readsTheMeetingNameFromGoogleMeetTitles() {
        #expect(GoogleMeetTitle.meetingName(from: "Meet – Weekly sync 🔊") == "Weekly sync")
        #expect(GoogleMeetTitle.meetingName(from: "Meet - 1-1") == "1-1")
        #expect(GoogleMeetTitle.meetingName(from: "Google Meet — Board prep") == "Board prep")
        #expect(GoogleMeetTitle.meetingName(from: "Architecture review - Google Meet") == "Architecture review")
        #expect(GoogleMeetTitle.meetingName(from: "Meet – oqu-rmnf-dea") == nil)
        #expect(GoogleMeetTitle.meetingName(from: "meet.google.com/abc-defg-hij") == nil)
        #expect(GoogleMeetTitle.meetingName(from: "Google Meet") == nil)
        #expect(GoogleMeetTitle.meetingCode(in: "Meet – OQU-rmnf-dea") == "oqu-rmnf-dea")
    }

    @Test
    func readsTheMeetingNameFromGoogleMeetAppWindows() {
        #expect(GoogleMeetTitle.meetingName(from: "Google Meet - Meet – Morning-T") == "Morning-T")
        #expect(GoogleMeetTitle.meetingName(from: "Google Meet - Meet – oqu-rmnf-dea") == nil)
        #expect(GoogleMeetTitle.meetingName(from: "Meet\u{00A0}–\u{00A0}Innovationspaus") == "Innovationspaus")
        #expect(GoogleMeetTitle.meetingName(from: "\u{200E}Meet – Innovationspaus\u{200F}") == "Innovationspaus")
        #expect(GoogleMeetTitle.meetingName(from: "Google Meet - Meet") == nil)
        #expect(MeetingWindowMatcher.meetingSoftware(for: MeetingWindowDescriptor(
            windowID: 1,
            processID: 77,
            bundleIdentifier: "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
            applicationName: "Google Meet",
            title: "Meet\u{00A0}– Innovationspaus",
            isOnScreen: true,
            isActive: true,
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800)
        )) == .googleMeet)
    }

    @Test
    func matchesExtensionReportsToGoogleMeetAppWindows() {
        let report = Self.report(tabID: 4, code: "doa-cvey-ygs", title: "Meet – Morning-T", muted: true)
        let other = Self.report(tabID: 5, code: "xyz-wxyz-xyz", title: "Meet – Standup", muted: false)
        let appWindow = Self.target(title: "Google Meet - Meet – Morning-T")
        let left = Self.report(tabID: 4, code: "doa-cvey-ygs", title: "Meet – Morning-T", inCall: false, hasJoined: true)

        #expect(BrowserMeetMatcher.callReport(for: appWindow, in: [other, report]) == report)
        #expect(BrowserMeetMatcher.leftMeetingKeys(in: [left]) == ["morning-t", "doa-cvey-ygs"])
        #expect(GoogleMeetTitle.meetingKey(from: appWindow.windowTitle) == "morning-t")
    }

    @Test
    func liveTranscriptPrefersScreenCaptureMicrophoneAndHandsOverWhenItStops() {
        let feed = LiveMicrophoneFeed()
        let start = Date(timeIntervalSince1970: 1_000)
        feed.reset(at: start)

        #expect(!feed.accepts(.fallback, at: start.addingTimeInterval(0.5)))
        #expect(feed.accepts(.screenCapture, at: start.addingTimeInterval(1)))
        #expect(!feed.accepts(.fallback, at: start.addingTimeInterval(2)))
        #expect(feed.accepts(.screenCapture, at: start.addingTimeInterval(2.1)))
        #expect(!feed.accepts(.fallback, at: start.addingTimeInterval(4)))
        #expect(feed.accepts(.fallback, at: start.addingTimeInterval(5.2)))
        #expect(!feed.accepts(.screenCapture, at: start.addingTimeInterval(5.3)))
    }

    @Test
    func liveTranscriptUsesFallbackWhenScreenCaptureMicrophoneNeverStarts() {
        let feed = LiveMicrophoneFeed()
        let start = Date(timeIntervalSince1970: 1_000)
        feed.reset(at: start)

        #expect(!feed.accepts(.fallback, at: start.addingTimeInterval(2)))
        #expect(feed.accepts(.fallback, at: start.addingTimeInterval(3.1)))
        #expect(feed.accepts(.fallback, at: start.addingTimeInterval(3.2)))
    }

    @Test
    func identifiesTheMeetingFromTheExtensionReport() {
        let report = Self.report(code: "oqu-rmnf-dea", title: "Meet – Weekly sync")
        let windowShowingAnotherTab = Self.target(title: "Inbox - Gmail")

        #expect(MeetingIdentity.googleMeet(target: windowShowingAnotherTab, report: report)
            == MeetingIdentity(meetingCode: "oqu-rmnf-dea", meetingName: "Weekly sync"))
        #expect(MeetingIdentity.googleMeet(target: Self.target(title: "Meet – oqu-rmnf-dea"), report: nil)
            == MeetingIdentity(meetingCode: "oqu-rmnf-dea", meetingName: nil))
        #expect(MeetingIdentity.googleMeet(target: windowShowingAnotherTab, report: nil) == nil)
    }

    private static func report(
        tabID: Int = 1,
        code: String? = "abc-defg-hij",
        title: String = "Meet – abc-defg-hij",
        inCall: Bool = true,
        hasJoined: Bool = true,
        muted: Bool? = false,
        microphone: BrowserMeetReport.Microphone? = nil,
        closed: Bool? = false
    ) -> BrowserMeetReport {
        BrowserMeetReport(
            tabID: tabID,
            meetingCode: code,
            title: title,
            inCall: inCall,
            hasJoined: hasJoined,
            microphoneMuted: muted,
            microphone: microphone,
            closed: closed
        )
    }

    private static func meetAppWindow(title: String) -> MeetingWindowDescriptor {
        MeetingWindowDescriptor(
            windowID: 21,
            processID: 29601,
            bundleIdentifier: "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
            applicationName: "Google Meet",
            title: title,
            isOnScreen: true,
            isActive: false,
            frame: CGRect(x: 0, y: 0, width: 1280, height: 800)
        )
    }

    private static func target(title: String) -> MeetingCaptureTarget {
        MeetingCaptureTarget(
            software: .googleMeet,
            windowID: 3,
            processID: 1461,
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            windowTitle: title
        )
    }
}
