@preconcurrency import ScreenCaptureKit
import AppKit
import CoreAudio
import Foundation

enum MeetingSoftware: String, CaseIterable, Codable, Sendable {
    case googleMeet
    case microsoftTeams
    case zoom
    case webex
    case slackHuddle
    case manual

    var displayName: String {
        switch self {
        case .googleMeet: "Google Meet"
        case .microsoftTeams: "Microsoft Teams"
        case .zoom: "Zoom"
        case .webex: "Webex"
        case .slackHuddle: "Slack Huddle"
        case .manual: "Manual Recording"
        }
    }
}

struct MeetingWindowDescriptor: Equatable, Sendable {
    let windowID: UInt32
    let processID: Int32
    let bundleIdentifier: String
    let applicationName: String
    let title: String
    let isOnScreen: Bool
    let isActive: Bool
    let frame: CGRect
}

struct MeetingAudioProcess: Equatable, Sendable {
    let processID: Int32
    let bundleIdentifier: String
    let isCapturingInput: Bool
    let isPlayingOutput: Bool

    func belongs(to target: MeetingCaptureTarget) -> Bool {
        self.processID == target.processID
            || ApplicationFamily.key(for: self.bundleIdentifier)
            == ApplicationFamily.key(for: target.bundleIdentifier)
    }
}

struct ManualRecordingOptions: Equatable, Sendable {
    let microphone: MicrophoneDevice?
    let includeSystemAudio: Bool
    var preset: RecordingPreset?
}

struct MeetingCaptureTarget: Equatable, Sendable, Identifiable {
    let software: MeetingSoftware
    let windowID: UInt32
    let processID: Int32
    let bundleIdentifier: String
    let applicationName: String
    let windowTitle: String
    private(set) var manualOptions: ManualRecordingOptions?

    var isManual: Bool { self.software == .manual }
    var includesSystemAudio: Bool { self.manualOptions?.includeSystemAudio ?? !self.isManual }

    var id: String {
        "\(self.bundleIdentifier):\(self.processID):\(self.windowID)"
    }

    var meetingIdentity: String {
        "\(self.software.rawValue):\(self.processID)"
    }

    var displayName: String {
        self.manualOptions?.preset?.name ?? self.software.displayName
    }
}

extension MeetingCaptureTarget {
    static func manual(microphone: MicrophoneDevice?, includeSystemAudio: Bool, preset: RecordingPreset? = nil) -> Self {
        Self(
            software: .manual,
            windowID: 0,
            processID: 0,
            bundleIdentifier: "com.whisperx.whisperbar",
            applicationName: "WhisperBar",
            windowTitle: MeetingSoftware.manual.displayName,
            manualOptions: ManualRecordingOptions(
                microphone: microphone,
                includeSystemAudio: includeSystemAudio, preset: preset
            )
        )
    }

    init(window: MeetingWindowDescriptor, software: MeetingSoftware) {
        self.init(
            software: software,
            windowID: window.windowID,
            processID: window.processID,
            bundleIdentifier: window.bundleIdentifier,
            applicationName: window.applicationName,
            windowTitle: window.title.isEmpty ? software.displayName : window.title
        )
    }
}

enum ApplicationFamily {
    static let slack = "com.tinyspeck.slackmacgap"

    static func key(for bundleIdentifier: String) -> String {
        var key = bundleIdentifier.lowercased()
        for marker in [".helper", ".app."] {
            if let range = key.range(of: marker) {
                key = String(key[..<range.lowerBound])
            }
        }
        return key
    }
}

enum MeetingWindowMatcher {
    private static let browserBundleIdentifiers: Set<String> = [
        "com.apple.safari",
        "com.brave.browser",
        "com.google.chrome",
        "com.google.chrome.beta",
        "com.google.chrome.canary",
        "com.microsoft.edgemac",
        "company.thebrowser.browser",
        "org.chromium.chromium",
        "org.mozilla.firefox",
    ]
    private static let titleDashes = ["-", "–", "—"]

    static func isBrowser(_ bundleIdentifier: String) -> Bool {
        self.browserBundleIdentifiers.contains(bundleIdentifier.lowercased())
    }

    static func isBrowserFamily(_ bundleIdentifier: String) -> Bool {
        self.browserBundleIdentifiers.contains(ApplicationFamily.key(for: bundleIdentifier))
    }

    static func meetingSoftware(for window: MeetingWindowDescriptor) -> MeetingSoftware? {
        let bundleIdentifier = window.bundleIdentifier.lowercased()
        let title = self.normalizedTitle(window.title)
        let isBrowser = self.isBrowser(window.bundleIdentifier)

        guard !title.isEmpty else { return nil }

        if isBrowser || self.isGoogleMeetApp(window),
           self.isGoogleMeetCallTitle(title)
        {
            return .googleMeet
        }

        if bundleIdentifier.contains("teams"),
           self.containsCallIndicator(title, productName: "teams")
        {
            return .microsoftTeams
        }

        if bundleIdentifier.contains("zoom"),
           self.containsAny(title, ["zoom meeting", "zoom webinar", "meeting - zoom"])
        {
            return .zoom
        }

        if bundleIdentifier.contains("webex"),
           self.containsAny(title, ["meeting", "webinar", "event"])
        {
            return .webex
        }

        if isBrowser,
           title.contains("microsoft teams"),
           self.containsAny(title, ["meeting", "call"])
        {
            return .microsoftTeams
        }

        return nil
    }

    static func isGoogleMeetApp(_ window: MeetingWindowDescriptor) -> Bool {
        window.bundleIdentifier.lowercased().hasPrefix("com.google.chrome.app.")
            && window.applicationName.localizedCaseInsensitiveCompare("Google Meet") == .orderedSame
    }

    static func isCallSized(_ window: MeetingWindowDescriptor) -> Bool {
        window.frame.width >= 240 && window.frame.height >= 160
    }

    static func isMoreProminent(_ lhs: MeetingWindowDescriptor, than rhs: MeetingWindowDescriptor) -> Bool {
        let lhsVisibility = (lhs.isActive ? 2 : 0) + (lhs.isOnScreen ? 1 : 0)
        let rhsVisibility = (rhs.isActive ? 2 : 0) + (rhs.isOnScreen ? 1 : 0)
        if lhsVisibility != rhsVisibility {
            return lhsVisibility > rhsVisibility
        }
        return lhs.frame.width * lhs.frame.height > rhs.frame.width * rhs.frame.height
    }

    static func matches(in windows: [MeetingWindowDescriptor]) -> [MeetingCaptureTarget] {
        windows
            .compactMap { window -> (MeetingWindowDescriptor, MeetingSoftware)? in
                guard self.isCallSized(window),
                      let software = self.meetingSoftware(for: window)
                else {
                    return nil
                }
                return (window, software)
            }
            .sorted { self.isMoreProminent($0.0, than: $1.0) }
            .map { MeetingCaptureTarget(window: $0.0, software: $0.1) }
    }

    static func normalizedTitle(_ title: String) -> String {
        self.cleanedTitle(title).lowercased()
    }

    static func cleanedTitle(_ title: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in title.unicodeScalars where scalar.properties.generalCategory != .format {
            scalars.append(scalar.properties.isWhitespace ? " " : scalar)
        }
        while let last = scalars.last, last == " " || self.isTabIndicator(last) {
            scalars.removeLast()
        }
        return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isTabIndicator(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isEmojiPresentation
            || scalar.properties.generalCategory == .otherSymbol
            || scalar == "\u{FE0F}"
    }

    private static func isGoogleMeetCallTitle(_ title: String) -> Bool {
        guard title != "google meet", title != "meet" else { return false }
        if title.contains("meet.google.com/") { return true }
        return self.titleDashes.contains { dash in
            title.hasPrefix("meet \(dash) ")
                || title.hasPrefix("google meet \(dash) ")
                || title.hasSuffix(" \(dash) google meet")
        }
    }

    private static func containsCallIndicator(_ title: String, productName: String) -> Bool {
        title.contains(productName)
            && self.containsAny(title, ["meeting", "call", "webinar"])
    }

    private static func containsAny(_ value: String, _ candidates: [String]) -> Bool {
        candidates.contains { value.contains($0) }
    }
}

enum MeetingTargetResolver {
    static func resolve(
        windows: [MeetingWindowDescriptor],
        audioProcesses: [MeetingAudioProcess],
        activeTarget: MeetingCaptureTarget?,
        browserReports: [BrowserMeetReport] = []
    ) -> MeetingCaptureTarget? {
        let leftMeetingKeys = BrowserMeetMatcher.leftMeetingKeys(in: browserReports)
        let titleMatches = MeetingWindowMatcher.matches(in: windows).filter { target in
            target.software != .googleMeet
                || GoogleMeetTitle.meetingKey(from: target.windowTitle).map { !leftMeetingKeys.contains($0) } ?? true
        }
        let googleMeetCall = self.googleMeetCall(windows: windows, browserReports: browserReports)
        let candidates = titleMatches + [googleMeetCall].compactMap(\.self)

        if let activeTarget {
            if let refreshed = candidates.first(where: { $0.meetingIdentity == activeTarget.meetingIdentity }) {
                return refreshed
            }
            let extensionReportsCallLeft = activeTarget.software == .googleMeet
                && !browserReports.contains(where: \.inCall)
                && browserReports.contains(where: \.hasLeftCall)
            if !extensionReportsCallLeft,
               audioProcesses.contains(where: { self.keepsCallAlive($0, for: activeTarget) })
            {
                return activeTarget
            }
        }

        return candidates.first
            ?? self.slackHuddle(windows: windows, audioProcesses: audioProcesses)
    }

    private static func keepsCallAlive(
        _ process: MeetingAudioProcess,
        for target: MeetingCaptureTarget
    ) -> Bool {
        guard process.belongs(to: target) else { return false }
        let playbackIsCallAudio = !MeetingWindowMatcher.isBrowserFamily(target.bundleIdentifier)
        return process.isCapturingInput || (playbackIsCallAudio && process.isPlayingOutput)
    }

    /// The Google Meet app can title its window plain "Google Meet" during a call,
    /// so the extension's in-call report identifies the call instead of the title.
    private static func googleMeetCall(
        windows: [MeetingWindowDescriptor],
        browserReports: [BrowserMeetReport]
    ) -> MeetingCaptureTarget? {
        let calls = browserReports.filter(\.inCall)
        guard !calls.isEmpty else { return nil }
        let meetWindows = windows
            .filter { MeetingWindowMatcher.isCallSized($0) }
            .filter { MeetingWindowMatcher.isGoogleMeetApp($0) || MeetingWindowMatcher.isBrowser($0.bundleIdentifier) }
            .sorted { MeetingWindowMatcher.isMoreProminent($0, than: $1) }
        let callTitles = Set(calls.map(\.normalizedTitle).filter { !$0.isEmpty })
        let window = meetWindows.first { callTitles.contains(MeetingWindowMatcher.normalizedTitle($0.title)) }
            ?? meetWindows.first(where: MeetingWindowMatcher.isGoogleMeetApp)
            ?? meetWindows.first
        return window.map { MeetingCaptureTarget(window: $0, software: .googleMeet) }
    }

    private static func slackHuddle(
        windows: [MeetingWindowDescriptor],
        audioProcesses: [MeetingAudioProcess]
    ) -> MeetingCaptureTarget? {
        guard let slack = audioProcesses.first(where: {
            ApplicationFamily.key(for: $0.bundleIdentifier) == ApplicationFamily.slack
                && $0.isCapturingInput
                && $0.isPlayingOutput
        }) else {
            return nil
        }

        let slackWindows = windows.filter {
            $0.processID == slack.processID
                || ApplicationFamily.key(for: $0.bundleIdentifier) == ApplicationFamily.slack
        }
        guard let window = slackWindows.max(by: { self.huddleWindowRank($0) < self.huddleWindowRank($1) }) else {
            return nil
        }
        return MeetingCaptureTarget(window: window, software: .slackHuddle)
    }

    private static func huddleWindowRank(_ window: MeetingWindowDescriptor) -> (Int, CGFloat) {
        let title = window.title.lowercased()
        let relevance = (title.contains("huddle") ? 4 : 0)
            + (title.isEmpty ? 0 : 2)
            + (window.isOnScreen ? 1 : 0)
        return (relevance, window.frame.width * window.frame.height)
    }
}

enum MeetingAudioActivityReader {
    static func currentProcesses() -> [MeetingAudioProcess] {
        guard #available(macOS 14.2, *) else { return [] }
        return CoreAudioProperty.objectIDs(kAudioHardwarePropertyProcessObjectList).compactMap(self.process)
    }

    @available(macOS 14.2, *)
    private static func process(_ objectID: AudioObjectID) -> MeetingAudioProcess? {
        let isCapturingInput = (CoreAudioProperty.integer(
            UInt32.self,
            kAudioProcessPropertyIsRunningInput,
            of: objectID
        ) ?? 0) != 0
        let isPlayingOutput = (CoreAudioProperty.integer(
            UInt32.self,
            kAudioProcessPropertyIsRunningOutput,
            of: objectID
        ) ?? 0) != 0
        guard isCapturingInput || isPlayingOutput,
              let processID = CoreAudioProperty.integer(pid_t.self, kAudioProcessPropertyPID, of: objectID),
              processID > 0
        else {
            return nil
        }

        let owner = ResponsibleProcess.owner(of: processID)
        let bundleIdentifier = NSRunningApplication(processIdentifier: owner)?.bundleIdentifier
            ?? CoreAudioProperty.string(kAudioProcessPropertyBundleID, of: objectID)
            ?? ""
        return MeetingAudioProcess(
            processID: owner,
            bundleIdentifier: bundleIdentifier,
            isCapturingInput: isCapturingInput,
            isPlayingOutput: isPlayingOutput
        )
    }
}

@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsibility_get_pid_responsible_for_pid(_ processID: pid_t) -> pid_t

enum ResponsibleProcess {
    static func owner(of processID: pid_t) -> pid_t {
        let owner = responsibility_get_pid_responsible_for_pid(processID)
        return owner > 0 ? owner : processID
    }
}

@MainActor
final class MeetingDetector {
    private let browserReports: @MainActor () -> [BrowserMeetReport]

    init(browserReports: @escaping @MainActor () -> [BrowserMeetReport] = { [] }) {
        self.browserReports = browserReports
    }

    func detectMeeting(activeTarget: MeetingCaptureTarget?) async throws -> MeetingCaptureTarget? {
        let content = try await SCShareableContent.excludingDesktopWindows(
            true,
            onScreenWindowsOnly: false
        )
        let audioProcesses = await Task.detached(priority: .utility) {
            MeetingAudioActivityReader.currentProcesses()
        }.value
        return MeetingTargetResolver.resolve(
            windows: content.windows.compactMap(Self.descriptor),
            audioProcesses: audioProcesses,
            activeTarget: activeTarget,
            browserReports: self.browserReports()
        )
    }

    private static func descriptor(for window: SCWindow) -> MeetingWindowDescriptor? {
        guard let application = window.owningApplication else { return nil }
        return MeetingWindowDescriptor(
            windowID: window.windowID,
            processID: application.processID,
            bundleIdentifier: application.bundleIdentifier,
            applicationName: application.applicationName,
            title: window.title ?? "",
            isOnScreen: window.isOnScreen,
            isActive: window.isActive,
            frame: window.frame
        )
    }
}
