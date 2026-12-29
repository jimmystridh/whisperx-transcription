import Foundation

struct BrowserMeetReport: Codable, Equatable, Sendable {
    struct Microphone: Codable, Equatable, Sendable {
        let label: String
        let deviceID: String

        var isSystemDefault: Bool {
            self.deviceID.isEmpty || self.deviceID == "default"
        }

        enum CodingKeys: String, CodingKey {
            case label
            case deviceID = "deviceId"
        }
    }

    let tabID: Int
    let meetingCode: String?
    let title: String
    let inCall: Bool
    let hasJoined: Bool
    let microphoneMuted: Bool?
    let microphone: Microphone?
    let closed: Bool?

    var hasLeftCall: Bool {
        self.hasJoined && !self.inCall
    }

    var normalizedTitle: String {
        MeetingWindowMatcher.normalizedTitle(self.title)
    }

    var meetingKeys: [String] {
        [GoogleMeetTitle.meetingKey(from: self.title), self.meetingCode?.lowercased()].compactMap(\.self)
    }

    enum CodingKeys: String, CodingKey {
        case tabID = "tabId"
        case meetingCode
        case title
        case inCall
        case hasJoined
        case microphoneMuted
        case microphone
        case closed
    }
}

struct MeetingMicrophoneState: Equatable, Sendable {
    static let systemDefault = MeetingMicrophoneState(deviceName: nil, isMuted: false)

    let deviceName: String?
    let isMuted: Bool

    init(deviceName: String?, isMuted: Bool) {
        self.deviceName = deviceName
        self.isMuted = isMuted
    }

    init(report: BrowserMeetReport) {
        self.deviceName = report.microphone.flatMap { microphone in
            microphone.isSystemDefault ? nil : ChromeMicrophoneLabel.deviceName(from: microphone.label)
        }
        self.isMuted = report.inCall && report.microphoneMuted == true
    }

    static func forTarget(
        _ target: MeetingCaptureTarget,
        reports: [BrowserMeetReport]
    ) -> MeetingMicrophoneState {
        guard target.software == .googleMeet,
              let report = BrowserMeetMatcher.callReport(for: target, in: reports)
        else {
            return .systemDefault
        }
        return MeetingMicrophoneState(report: report)
    }
}

enum BrowserMeetMatcher {
    static func callReport(
        for target: MeetingCaptureTarget,
        in reports: [BrowserMeetReport]
    ) -> BrowserMeetReport? {
        let calls = reports.filter(\.inCall)
        let targetTitle = MeetingWindowMatcher.normalizedTitle(target.windowTitle)
        let targetKey = GoogleMeetTitle.meetingKey(from: target.windowTitle)

        return calls.first { $0.normalizedTitle == targetTitle }
            ?? calls.first { targetKey != nil && GoogleMeetTitle.meetingKey(from: $0.title) == targetKey }
            ?? calls.first { report in
                report.meetingCode.map { targetTitle.contains($0.lowercased()) } ?? false
            }
            ?? (calls.count == 1 ? calls.first : nil)
    }

    static func leftMeetingKeys(in reports: [BrowserMeetReport]) -> Set<String> {
        let activeKeys = Set(reports.filter(\.inCall).flatMap(\.meetingKeys))
        return Set(reports.filter(\.hasLeftCall).flatMap(\.meetingKeys)).subtracting(activeKeys)
    }
}
