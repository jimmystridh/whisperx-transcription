import Foundation

struct MeetingIdentity: Equatable, Sendable {
    let meetingCode: String?
    let meetingName: String?

    static func googleMeet(
        target: MeetingCaptureTarget,
        report: BrowserMeetReport?
    ) -> MeetingIdentity? {
        guard target.software == .googleMeet else { return nil }
        let titles = [report?.title, target.windowTitle].compactMap(\.self)
        let identity = MeetingIdentity(
            meetingCode: report?.meetingCode ?? titles.lazy.compactMap(GoogleMeetTitle.meetingCode(in:)).first,
            meetingName: titles.lazy.compactMap(GoogleMeetTitle.meetingName(from:)).first
        )
        return identity.meetingCode == nil && identity.meetingName == nil ? nil : identity
    }
}

enum GoogleMeetTitle {
    private static let dashes = ["-", "–", "—"]

    static func meetingCode(in text: String) -> String? {
        text.firstMatch(of: /[a-zA-Z]{3}-[a-zA-Z]{4}-[a-zA-Z]{3}/).map { String($0.output).lowercased() }
    }

    static func meetingName(from title: String) -> String? {
        var name = MeetingWindowMatcher.cleanedTitle(title)
        var removedMeetLabel = false
        while let shorter = self.removingMeetLabel(from: name) {
            name = shorter
            removedMeetLabel = true
        }

        guard removedMeetLabel,
              !name.isEmpty,
              name.compare("Google Meet", options: .caseInsensitive) != .orderedSame,
              name.compare("Meet", options: .caseInsensitive) != .orderedSame,
              name.lowercased().wholeMatch(of: /[a-z]{3}-[a-z]{4}-[a-z]{3}/) == nil
        else {
            return nil
        }
        return name
    }

    static func meetingKey(from title: String) -> String? {
        self.meetingName(from: title)?.lowercased() ?? self.meetingCode(in: title)
    }

    private static func removingMeetLabel(from title: String) -> String? {
        for label in ["Google Meet", "Meet"] {
            for dash in self.dashes {
                let prefix = "\(label) \(dash) "
                if title.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil {
                    return title.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        for dash in self.dashes {
            let suffix = " \(dash) Google Meet"
            if title.range(of: suffix, options: [.anchored, .backwards, .caseInsensitive]) != nil {
                return title.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}
