@preconcurrency import EventKit
import Foundation
import OSLog
import SwiftUI

struct CalendarParticipant: Codable, Equatable, Hashable, Sendable, Identifiable {
    let name: String
    let email: String?
    let status: String
    let role: String
    let isCurrentUser: Bool

    var id: String {
        self.email?.lowercased() ?? self.name.lowercased()
    }

    var displayName: String {
        let trimmedName = self.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { return trimmedName }
        return self.email ?? "Unknown participant"
    }
}

enum CalendarAttendanceStatus: String, Equatable, Hashable, Sendable {
    case unknown
    case pending
    case accepted
    case declined
    case tentative
    case organizer
    case notParticipant

    var shouldNotify: Bool {
        self != .declined && self != .notParticipant
    }
}

enum CalendarAttendanceResolver {
    static func status(
        organizer: CalendarParticipant?,
        participants: [CalendarParticipant],
        accountNames: [String],
        currentUserNames: [String]
    ) -> CalendarAttendanceStatus {
        let accountEmails = self.emailAddresses(in: accountNames)
        let normalizedCurrentUserNames = Set(
            currentUserNames.compactMap(self.normalizedName)
        )

        if let organizer,
           organizer.isCurrentUser
               || self.matches(
                   organizer,
                   accountEmails: accountEmails,
                   currentUserNames: normalizedCurrentUserNames
               )
        {
            return .organizer
        }

        let directMatches = participants.filter(\.isCurrentUser)
        if let status = self.resolvedStatus(from: directMatches) {
            return status
        }

        let inferredMatches = participants.filter {
            self.matches(
                $0,
                accountEmails: accountEmails,
                currentUserNames: normalizedCurrentUserNames
            )
        }
        if let status = self.resolvedStatus(from: inferredMatches) {
            return status
        }
        return participants.isEmpty ? .unknown : .notParticipant
    }

    private static func resolvedStatus(
        from participants: [CalendarParticipant]
    ) -> CalendarAttendanceStatus? {
        let statuses = participants.map(\.attendanceStatus)
        if statuses.contains(.declined) { return .declined }
        if statuses.contains(.accepted) { return .accepted }
        if statuses.contains(.tentative) { return .tentative }
        if statuses.contains(.pending) { return .pending }
        return statuses.first
    }

    private static func matches(
        _ participant: CalendarParticipant,
        accountEmails: Set<String>,
        currentUserNames: Set<String>
    ) -> Bool {
        if let email = participant.email?.lowercased(),
           accountEmails.contains(email)
        {
            return true
        }
        guard let participantName = self.normalizedName(participant.name) else {
            return false
        }
        return currentUserNames.contains(participantName)
    }

    private static func emailAddresses(in values: [String]) -> Set<String> {
        let pattern = #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#
        return Set(values.flatMap { value -> [String] in
            let range = NSRange(value.startIndex ..< value.endIndex, in: value)
            guard let expression = try? NSRegularExpression(
                pattern: pattern,
                options: [.caseInsensitive]
            ) else {
                return []
            }
            return expression.matches(in: value, range: range).compactMap { match in
                Range(match.range, in: value).map {
                    String(value[$0]).lowercased()
                }
            }
        })
    }

    private static func normalizedName(_ value: String) -> String? {
        let normalized = value
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return normalized.count >= 3 ? normalized : nil
    }
}

extension CalendarParticipant {
    var attendanceStatus: CalendarAttendanceStatus {
        switch self.status.lowercased() {
        case "pending": .pending
        case "accepted": .accepted
        case "declined": .declined
        case "tentative": .tentative
        default: .unknown
        }
    }
}

struct CalendarMeetingContext: Codable, Equatable, Sendable {
    let eventIdentifier: String
    let title: String
    let startDate: Date
    let endDate: Date
    let calendarName: String
    let accountName: String
    let providerName: String
    let organizer: CalendarParticipant?
    let participants: [CalendarParticipant]
    let meetingURL: URL?
    let location: String?

    var inviteeCount: Int {
        self.participants.count { !$0.isCurrentUser }
    }
}

enum CalendarConnectionState: Equatable, Sendable {
    case notDetermined
    case requesting
    case connected(accountNames: [String], calendarCount: Int)
    case noGoogleAccount
    case denied
    case restricted
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var displayText: String {
        switch self {
        case .notDetermined: "Google Calendar not connected"
        case .requesting: "Requesting Calendar access…"
        case let .connected(accountNames, calendarCount):
            accountNames.isEmpty
                ? "Calendar connected · \(calendarCount) calendars"
                : "Google Calendar · \(accountNames.joined(separator: ", "))"
        case .noGoogleAccount: "Add Google Calendar in Internet Accounts"
        case .denied: "Calendar access denied"
        case .restricted: "Calendar access restricted"
        case let .failed(message): "Calendar error: \(message)"
        }
    }
}

struct CalendarEventCandidate: Equatable, Sendable {
    let eventIdentifier: String
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let calendarName: String
    let accountName: String
    let isGoogleCalendar: Bool
    let organizer: CalendarParticipant?
    let participants: [CalendarParticipant]
    let meetingURL: URL?
    let location: String?
    let searchableDetails: String

    var context: CalendarMeetingContext {
        CalendarMeetingContext(
            eventIdentifier: self.eventIdentifier,
            title: self.title,
            startDate: self.startDate,
            endDate: self.endDate,
            calendarName: self.calendarName,
            accountName: self.accountName,
            providerName: self.isGoogleCalendar ? "Google Calendar" : "Calendar",
            organizer: self.organizer,
            participants: self.participants,
            meetingURL: self.meetingURL,
            location: self.location
        )
    }
}

enum CalendarMeetingMatcher {
    static func bestMatch(
        candidates: [CalendarEventCandidate],
        target: MeetingCaptureTarget,
        at meetingStart: Date,
        identity: MeetingIdentity? = nil,
        currentUserNames: [String] = [NSFullUserName(), NSUserName()]
    ) -> CalendarEventCandidate? {
        guard !target.isManual else { return nil }
        let identity = identity ?? MeetingIdentity.googleMeet(target: target, report: nil)
        let eligible = candidates.filter {
            !$0.isAllDay
                && $0.endDate >= meetingStart.addingTimeInterval(-15 * 60)
                && $0.startDate <= meetingStart.addingTimeInterval(30 * 60)
                && self.attendanceStatus(
                    for: $0,
                    currentUserNames: currentUserNames
                ).shouldNotify
                && self.looksLikeMeeting($0, identity: identity)
                && !self.pointsToAnotherGoogleMeet($0, identity: identity)
        }
        let scored = eligible.map { candidate in
            (
                candidate,
                self.score(
                    candidate,
                    target: target,
                    identity: identity,
                    at: meetingStart,
                    currentUserNames: currentUserNames
                )
            )
        }
        guard let best = scored.max(by: { lhs, rhs in
            if lhs.1 == rhs.1 {
                let lhsDistance = abs(lhs.0.startDate.timeIntervalSince(meetingStart))
                let rhsDistance = abs(rhs.0.startDate.timeIntervalSince(meetingStart))
                return lhsDistance > rhsDistance
            }
            return lhs.1 < rhs.1
        }), best.1 >= 60
        else {
            return nil
        }
        return best.0
    }

    private static func score(
        _ candidate: CalendarEventCandidate,
        target: MeetingCaptureTarget,
        identity: MeetingIdentity?,
        at meetingStart: Date,
        currentUserNames: [String]
    ) -> Int {
        var score = self.timingScore(candidate, at: meetingStart)

        let details = candidate.searchableDetails.lowercased()
        if self.matchesSoftwareURL(candidate.meetingURL, software: target.software)
            || self.containsSoftwareConference(details, software: target.software)
        {
            score += 120
        }

        if self.containsMeetingCode(candidate, identity: identity) {
            score += 180
        }
        if self.hasMeetingName(candidate, identity: identity) {
            score += 180
        }

        if candidate.isGoogleCalendar { score += 20 }
        if !candidate.participants.isEmpty { score += 10 }
        let attendanceScore: Int = switch self.attendanceStatus(
            for: candidate,
            currentUserNames: currentUserNames
        ) {
        case .organizer: 30
        case .accepted: 25
        case .tentative: 10
        case .pending: 5
        case .unknown, .declined, .notParticipant: 0
        }
        score += attendanceScore
        if candidate.title.localizedCaseInsensitiveContains("busy") { score -= 40 }
        return score
    }

    private static func timingScore(
        _ candidate: CalendarEventCandidate,
        at meetingStart: Date
    ) -> Int {
        let secondsUntilStart = candidate.startDate.timeIntervalSince(meetingStart)
        if secondsUntilStart >= 0 {
            let minutesUntilStart = secondsUntilStart / 60
            if minutesUntilStart <= 10 {
                return 140 - Int(minutesUntilStart * 4)
            }
            return max(0, 100 - Int(minutesUntilStart * 3))
        }

        if candidate.endDate >= meetingStart {
            let minutesSinceStart = abs(secondsUntilStart) / 60
            return max(40, 120 - Int(minutesSinceStart * 2))
        }

        let minutesSinceEnd = meetingStart.timeIntervalSince(candidate.endDate) / 60
        return max(0, 30 - Int(minutesSinceEnd * 2))
    }

    private static func attendanceStatus(
        for candidate: CalendarEventCandidate,
        currentUserNames: [String]
    ) -> CalendarAttendanceStatus {
        CalendarAttendanceResolver.status(
            organizer: candidate.organizer,
            participants: candidate.participants,
            accountNames: [candidate.accountName, candidate.calendarName],
            currentUserNames: currentUserNames
        )
    }

    private static func matchesSoftwareURL(_ url: URL?, software: MeetingSoftware) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return self.hosts(for: software).contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    private static func containsSoftwareConference(_ details: String, software: MeetingSoftware) -> Bool {
        self.hosts(for: software).contains { details.contains($0) }
    }

    private static func hosts(for software: MeetingSoftware) -> [String] {
        switch software {
        case .googleMeet: ["meet.google.com"]
        case .microsoftTeams: ["teams.microsoft.com", "teams.live.com"]
        case .zoom: ["zoom.us"]
        case .webex: ["webex.com"]
        case .slackHuddle: ["app.slack.com", "slack.com"]
        case .manual: []
        }
    }

    private static func looksLikeMeeting(
        _ candidate: CalendarEventCandidate,
        identity: MeetingIdentity?
    ) -> Bool {
        candidate.meetingURL != nil
            || !candidate.participants.isEmpty
            || MeetingSoftware.allCases.contains {
                self.containsSoftwareConference(candidate.searchableDetails.lowercased(), software: $0)
            }
            || self.containsMeetingCode(candidate, identity: identity)
            || self.hasMeetingName(candidate, identity: identity)
    }

    private static func pointsToAnotherGoogleMeet(
        _ candidate: CalendarEventCandidate,
        identity: MeetingIdentity?
    ) -> Bool {
        guard let meetingCode = identity?.meetingCode,
              let candidateCode = [candidate.meetingURL?.absoluteString, candidate.searchableDetails]
                  .compactMap(\.self)
                  .filter({ $0.localizedCaseInsensitiveContains("meet.google.com/") })
                  .lazy
                  .compactMap(GoogleMeetTitle.meetingCode(in:))
                  .first
        else {
            return false
        }
        return candidateCode != meetingCode
    }

    private static func containsMeetingCode(
        _ candidate: CalendarEventCandidate,
        identity: MeetingIdentity?
    ) -> Bool {
        guard let meetingCode = identity?.meetingCode else { return false }
        return candidate.searchableDetails.lowercased().contains(meetingCode)
            || candidate.meetingURL?.absoluteString.lowercased().contains(meetingCode) == true
    }

    private static func hasMeetingName(
        _ candidate: CalendarEventCandidate,
        identity: MeetingIdentity?
    ) -> Bool {
        guard let meetingName = identity?.meetingName else { return false }
        return candidate.title.trimmingCharacters(in: .whitespaces)
            .compare(meetingName, options: .caseInsensitive) == .orderedSame
    }
}

@MainActor
final class MeetingCalendarService: ObservableObject {
    @Published private(set) var connectionState: CalendarConnectionState = .notDetermined

    private let eventStore: EKEventStore
    private let logger = Logger(subsystem: "com.whisperx.whisperbar", category: "calendar")

    init(eventStore: EKEventStore = EKEventStore()) {
        self.eventStore = eventStore
        self.refreshConnectionState()
    }

    func requestAccessIfNeeded() async {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .fullAccess {
            self.refreshConnectionState()
            return
        }

        switch status {
        case .notDetermined:
            self.connectionState = .requesting
            do {
                let granted = try await self.requestFullAccess()
                if granted {
                    self.refreshConnectionState()
                } else {
                    self.connectionState = .denied
                    self.logger.notice("Calendar access was not granted")
                }
            } catch {
                self.connectionState = .failed(error.localizedDescription)
                self.logger.error("Calendar access failed: \(error.localizedDescription, privacy: .public)")
            }
        case .denied, .writeOnly:
            self.connectionState = .denied
        case .restricted:
            self.connectionState = .restricted
        case .fullAccess:
            self.refreshConnectionState()
        @unknown default:
            self.connectionState = .failed("Unknown authorization status")
        }
    }

    func refreshConnectionState() {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            let status = EKEventStore.authorizationStatus(for: .event)
            self.connectionState = switch status {
            case .notDetermined: .notDetermined
            case .restricted: .restricted
            case .denied, .writeOnly: .denied
            case .fullAccess: .connected(accountNames: [], calendarCount: 0)
            @unknown default: .failed("Unknown authorization status")
            }
            return
        }

        let calendars = self.eventStore.calendars(for: .event)
        let googleCalendars = calendars.filter(Self.isLikelyGoogleCalendar)
        guard !googleCalendars.isEmpty else {
            self.connectionState = .noGoogleAccount
            self.logger.notice("Calendar access is available, but no Google-style CalDAV account was found")
            return
        }
        let accountNames = Array(Set(googleCalendars.map { $0.source.title })).sorted()
        self.connectionState = .connected(
            accountNames: accountNames,
            calendarCount: googleCalendars.count
        )
        self.logger.notice("Google Calendar connected with \(googleCalendars.count) calendars")
    }

    func meetingContext(
        for target: MeetingCaptureTarget,
        at meetingStart: Date,
        identity: MeetingIdentity? = nil
    ) -> CalendarMeetingContext? {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        let calendars = self.eventStore.calendars(for: .event)
        let windowStart = meetingStart.addingTimeInterval(-12 * 60 * 60)
        let windowEnd = meetingStart.addingTimeInterval(12 * 60 * 60)
        let predicate = self.eventStore.predicateForEvents(
            withStart: windowStart,
            end: windowEnd,
            calendars: calendars
        )
        let candidates = self.eventStore.events(matching: predicate).map(Self.candidate)
        let match = CalendarMeetingMatcher.bestMatch(
            candidates: candidates,
            target: target,
            at: meetingStart,
            identity: identity
        )?.context
        if let match {
            self.logger.notice("Matched recording to calendar event: \(match.title, privacy: .public)")
        } else {
            self.logger.info("No calendar event matched the active \(target.displayName, privacy: .public) recording")
        }
        return match
    }

    func upcomingEvents(
        from now: Date = Date(),
        lookahead: TimeInterval = 2 * 60 * 60
    ) -> [UpcomingCalendarEvent] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let predicate = self.eventStore.predicateForEvents(
            withStart: now.addingTimeInterval(-6 * 60 * 60),
            end: now.addingTimeInterval(lookahead),
            calendars: self.eventStore.calendars(for: .event)
        )
        return self.eventStore.events(matching: predicate)
            .compactMap { event -> UpcomingCalendarEvent? in
                guard !event.isAllDay, event.status != .canceled, event.endDate > now else {
                    return nil
                }
                let candidate = Self.candidate(event)
                let attendanceStatus = CalendarAttendanceResolver.status(
                    organizer: candidate.organizer,
                    participants: candidate.participants,
                    accountNames: [candidate.accountName, candidate.calendarName],
                    currentUserNames: [NSFullUserName(), NSUserName()]
                )
                guard attendanceStatus.shouldNotify else { return nil }

                return UpcomingCalendarEvent(
                    id: candidate.eventIdentifier,
                    title: candidate.title,
                    startDate: candidate.startDate,
                    endDate: candidate.endDate,
                    meetingURL: candidate.meetingURL,
                    calendarColorHex: Self.hexString(from: event.calendar.cgColor),
                    attendanceStatus: attendanceStatus,
                    accountName: candidate.accountName
                )
            }
            .sorted { $0.startDate < $1.startDate }
    }

    private static func hexString(from cgColor: CGColor?) -> String? {
        guard let cgColor,
              let color = NSColor(cgColor: cgColor)?.usingColorSpace(.sRGB)
        else {
            return nil
        }
        return String(
            format: "#%02X%02X%02X",
            Int(round(color.redComponent * 255)),
            Int(round(color.greenComponent * 255)),
            Int(round(color.blueComponent * 255))
        )
    }

    private func requestFullAccess() async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            self.eventStore.requestFullAccessToEvents { granted, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    private static func candidate(_ event: EKEvent) -> CalendarEventCandidate {
        let calendarTitle = event.title?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = calendarTitle.flatMap { $0.isEmpty ? nil : $0 }
            ?? "Untitled meeting"
        let organizer = event.organizer.map(self.participant)
        let participants = (event.attendees ?? [])
            .map(self.participant)
            .uniqued(by: \.id)
        let details = [
            title,
            event.url?.absoluteString,
            event.location,
            event.notes,
        ].compactMap { $0 }.joined(separator: "\n")
        let meetingURL = self.meetingURL(in: details) ?? event.url
        let googleCalendar = self.isLikelyGoogleCalendar(event.calendar)
            || meetingURL?.host?.localizedCaseInsensitiveContains("meet.google.com") == true

        return CalendarEventCandidate(
            eventIdentifier: event.eventIdentifier ?? event.calendarItemIdentifier,
            title: title,
            startDate: event.startDate,
            endDate: event.endDate,
            isAllDay: event.isAllDay,
            calendarName: event.calendar.title,
            accountName: event.calendar.source?.title ?? event.calendar.title,
            isGoogleCalendar: googleCalendar,
            organizer: organizer,
            participants: participants,
            meetingURL: meetingURL,
            location: event.location,
            searchableDetails: details
        )
    }

    private static func participant(_ participant: EKParticipant) -> CalendarParticipant {
        let absoluteURL = participant.url.absoluteString
        let email = absoluteURL.lowercased().hasPrefix("mailto:")
            ? String(absoluteURL.dropFirst("mailto:".count)).removingPercentEncoding
            : nil
        return CalendarParticipant(
            name: participant.name ?? email ?? "",
            email: email,
            status: self.statusName(participant.participantStatus),
            role: self.roleName(participant.participantRole),
            isCurrentUser: participant.isCurrentUser
        )
    }

    private static func statusName(_ status: EKParticipantStatus) -> String {
        switch status {
        case .unknown: "Unknown"
        case .pending: "Pending"
        case .accepted: "Accepted"
        case .declined: "Declined"
        case .tentative: "Tentative"
        case .delegated: "Delegated"
        case .completed: "Completed"
        case .inProcess: "In process"
        @unknown default: "Unknown"
        }
    }

    private static func roleName(_ role: EKParticipantRole) -> String {
        switch role {
        case .unknown: "Unknown"
        case .required: "Required"
        case .optional: "Optional"
        case .chair: "Chair"
        case .nonParticipant: "Non-participant"
        @unknown default: "Unknown"
        }
    }

    private static func meetingURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        return detector.matches(in: text, options: [], range: range)
            .compactMap(\.url)
            .first { url in
                guard let host = url.host?.lowercased() else { return false }
                return [
                    "meet.google.com",
                    "teams.microsoft.com",
                    "teams.live.com",
                    "zoom.us",
                    "webex.com",
                    "app.slack.com",
                ].contains { host == $0 || host.hasSuffix(".\($0)") }
            }
    }

    private static func isLikelyGoogleCalendar(_ calendar: EKCalendar) -> Bool {
        guard let source = calendar.source else { return false }
        let title = source.title.lowercased()
        guard source.sourceType == .calDAV else { return false }
        return !title.contains("icloud") && !title.contains("yahoo")
    }
}

private extension Array {
    func uniqued<Key: Hashable>(by keyPath: KeyPath<Element, Key>) -> [Element] {
        var seen = Set<Key>()
        return self.filter { seen.insert($0[keyPath: keyPath]).inserted }
    }
}
