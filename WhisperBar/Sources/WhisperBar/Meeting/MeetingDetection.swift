@preconcurrency import ScreenCaptureKit
import Foundation

enum MeetingSoftware: String, CaseIterable, Codable, Sendable {
    case googleMeet
    case microsoftTeams
    case zoom
    case webex
    case slackHuddle

    var displayName: String {
        switch self {
        case .googleMeet: "Google Meet"
        case .microsoftTeams: "Microsoft Teams"
        case .zoom: "Zoom"
        case .webex: "Webex"
        case .slackHuddle: "Slack Huddle"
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

struct MeetingCaptureTarget: Equatable, Sendable, Identifiable {
    let software: MeetingSoftware
    let windowID: UInt32
    let processID: Int32
    let bundleIdentifier: String
    let applicationName: String
    let windowTitle: String

    var id: String {
        "\(self.bundleIdentifier):\(self.processID):\(self.windowID)"
    }

    var meetingIdentity: String {
        "\(self.software.rawValue):\(self.processID)"
    }

    var displayName: String {
        self.software.displayName
    }
}

enum MeetingWindowMatcher {
    private static let browserBundleIdentifiers = Set([
        "com.apple.Safari",
        "com.brave.Browser",
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.canary",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",
        "org.chromium.Chromium",
        "org.mozilla.firefox",
    ])

    static func meetingSoftware(for window: MeetingWindowDescriptor) -> MeetingSoftware? {
        let bundleIdentifier = window.bundleIdentifier.lowercased()
        let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTitle = title.lowercased()
        let isBrowser = self.browserBundleIdentifiers.contains(window.bundleIdentifier)
        let isGoogleMeetPWA = bundleIdentifier.hasPrefix("com.google.chrome.app.")
            && window.applicationName.localizedCaseInsensitiveCompare("Google Meet") == .orderedSame

        guard !title.isEmpty else { return nil }

        if (isBrowser || isGoogleMeetPWA),
           self.isGoogleMeetCallTitle(normalizedTitle)
        {
            return .googleMeet
        }

        if bundleIdentifier.contains("teams"),
           self.containsCallIndicator(normalizedTitle, productName: "teams")
        {
            return .microsoftTeams
        }

        if bundleIdentifier.contains("zoom"),
           self.containsAny(normalizedTitle, ["zoom meeting", "zoom webinar", "meeting - zoom"])
        {
            return .zoom
        }

        if bundleIdentifier.contains("webex"),
           self.containsAny(normalizedTitle, ["meeting", "webinar", "event"])
        {
            return .webex
        }

        if bundleIdentifier.contains("slack"),
           self.containsAny(normalizedTitle, ["huddle", "call"])
        {
            return .slackHuddle
        }

        if isBrowser,
           normalizedTitle.contains("microsoft teams"),
           self.containsAny(normalizedTitle, ["meeting", "call"])
        {
            return .microsoftTeams
        }

        return nil
    }

    static func bestMatch(in windows: [MeetingWindowDescriptor]) -> (MeetingWindowDescriptor, MeetingSoftware)? {
        windows
            .compactMap { window -> (MeetingWindowDescriptor, MeetingSoftware)? in
                guard window.frame.width >= 240,
                      window.frame.height >= 160,
                      let software = self.meetingSoftware(for: window)
                else {
                    return nil
                }
                return (window, software)
            }
            .sorted { lhs, rhs in
                let lhsVisibility = (lhs.0.isActive ? 2 : 0) + (lhs.0.isOnScreen ? 1 : 0)
                let rhsVisibility = (rhs.0.isActive ? 2 : 0) + (rhs.0.isOnScreen ? 1 : 0)
                if lhsVisibility != rhsVisibility {
                    return lhsVisibility > rhsVisibility
                }
                return lhs.0.frame.width * lhs.0.frame.height > rhs.0.frame.width * rhs.0.frame.height
            }
            .first
    }

    private static func isGoogleMeetCallTitle(_ title: String) -> Bool {
        guard title != "google meet", title != "meet" else { return false }
        return title.contains("meet.google.com/")
            || title.hasSuffix(" - google meet")
            || title.hasPrefix("google meet - ")
            || title.hasPrefix("meet - ")
            || title.hasPrefix("meet – ")
            || title.hasPrefix("meet — ")
    }

    private static func containsCallIndicator(_ title: String, productName: String) -> Bool {
        title.contains(productName)
            && self.containsAny(title, ["meeting", "call", "webinar"])
    }

    private static func containsAny(_ value: String, _ candidates: [String]) -> Bool {
        candidates.contains { value.contains($0) }
    }
}

@MainActor
final class MeetingDetector {
    func detectMeeting() async throws -> MeetingCaptureTarget? {
        let content = try await SCShareableContent.excludingDesktopWindows(
            true,
            onScreenWindowsOnly: false
        )
        let windows = content.windows.compactMap(Self.descriptor)
        guard let (window, software) = MeetingWindowMatcher.bestMatch(in: windows) else {
            return nil
        }

        return MeetingCaptureTarget(
            software: software,
            windowID: window.windowID,
            processID: window.processID,
            bundleIdentifier: window.bundleIdentifier,
            applicationName: window.applicationName,
            windowTitle: window.title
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
