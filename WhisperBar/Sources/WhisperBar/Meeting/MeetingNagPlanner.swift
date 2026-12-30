import Foundation

struct UpcomingCalendarEvent: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let title: String
    let startDate: Date
    let endDate: Date
    let meetingURL: URL?
    let calendarColorHex: String?
    let attendanceStatus: CalendarAttendanceStatus
    var accountName: String?

    init(
        id: String,
        title: String,
        startDate: Date,
        endDate: Date,
        meetingURL: URL?,
        calendarColorHex: String?,
        attendanceStatus: CalendarAttendanceStatus = .unknown,
        accountName: String? = nil
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.meetingURL = meetingURL
        self.calendarColorHex = calendarColorHex
        self.attendanceStatus = attendanceStatus
        self.accountName = accountName
    }

    var occurrenceKey: String {
        "\(self.id)@\(Int(self.startDate.timeIntervalSince1970))"
    }

    func hasStarted(at now: Date) -> Bool {
        now >= self.startDate
    }
}

struct MeetingNagState: Equatable, Sendable {
    var dismissedKeys: Set<String> = []
    var snoozedUntil: [String: Date] = [:]

    mutating func dismiss(_ event: UpcomingCalendarEvent) {
        self.dismissedKeys.insert(event.occurrenceKey)
        self.snoozedUntil[event.occurrenceKey] = nil
    }

    mutating func snooze(_ event: UpcomingCalendarEvent, until date: Date) {
        self.snoozedUntil[event.occurrenceKey] = date
    }

    mutating func prune(keeping events: [UpcomingCalendarEvent]) {
        let liveKeys = Set(events.map(\.occurrenceKey))
        self.dismissedKeys.formIntersection(liveKeys)
        self.snoozedUntil = self.snoozedUntil.filter { liveKeys.contains($0.key) }
    }
}

enum MeetingNagPlanner {
    /// A never-snoozed event stops nagging this long after its start, so an
    /// already-running meeting does not trigger a surprise alert.
    static let initialShowGrace: TimeInterval = 120

    static func eventToNag(
        events: [UpcomingCalendarEvent],
        state: MeetingNagState,
        leadTime: TimeInterval,
        now: Date
    ) -> UpcomingCalendarEvent? {
        events
            .filter { event in
                guard now < event.endDate,
                      event.attendanceStatus.shouldNotify,
                      !state.dismissedKeys.contains(event.occurrenceKey)
                else {
                    return false
                }

                if let snoozedUntil = state.snoozedUntil[event.occurrenceKey] {
                    return now >= snoozedUntil
                }

                let windowStart = event.startDate.addingTimeInterval(-leadTime)
                let windowEnd = event.startDate.addingTimeInterval(self.initialShowGrace)
                return now >= windowStart && now <= windowEnd
            }
            .min { $0.startDate < $1.startDate }
    }
}
