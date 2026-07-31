import Foundation
import SwiftUI
import Testing

@testable import WhisperBar

@Suite
struct MeetingNagTests {
    private let reference = Date(timeIntervalSince1970: 1_784_000_000)

    @Test
    func showsEventOnlyInsideLeadWindow() {
        let event = Self.makeEvent(startingIn: 45, from: self.reference)

        let shown = MeetingNagPlanner.eventToNag(
            events: [event],
            state: MeetingNagState(),
            leadTime: 60,
            now: self.reference
        )
        #expect(shown == event)

        let tooEarly = MeetingNagPlanner.eventToNag(
            events: [event],
            state: MeetingNagState(),
            leadTime: 30,
            now: self.reference
        )
        #expect(tooEarly == nil)
    }

    @Test
    func respectsConfigurableLeadTime() {
        let event = Self.makeEvent(startingIn: 9 * 60, from: self.reference)

        #expect(MeetingNagPlanner.eventToNag(
            events: [event],
            state: MeetingNagState(),
            leadTime: 10 * 60,
            now: self.reference
        ) == event)
        #expect(MeetingNagPlanner.eventToNag(
            events: [event],
            state: MeetingNagState(),
            leadTime: 60,
            now: self.reference
        ) == nil)
    }

    @Test
    func doesNotNagDeepIntoAnAlreadyRunningMeeting() {
        let event = Self.makeEvent(
            startingIn: -MeetingNagPlanner.initialShowGrace - 60,
            from: self.reference
        )

        #expect(MeetingNagPlanner.eventToNag(
            events: [event],
            state: MeetingNagState(),
            leadTime: 60,
            now: self.reference
        ) == nil)
    }

    @Test
    func dismissedEventNeverReturns() {
        let event = Self.makeEvent(startingIn: 30, from: self.reference)
        var state = MeetingNagState()
        state.dismiss(event)

        for offset in [0.0, 30, 300] {
            #expect(MeetingNagPlanner.eventToNag(
                events: [event],
                state: state,
                leadTime: 60,
                now: self.reference.addingTimeInterval(offset)
            ) == nil)
        }
    }

    @Test
    func snoozeHidesThenReshowsEvenAfterGrace() {
        let event = Self.makeEvent(startingIn: 30, from: self.reference)
        var state = MeetingNagState()
        state.snooze(event, until: self.reference.addingTimeInterval(5 * 60))

        #expect(MeetingNagPlanner.eventToNag(
            events: [event],
            state: state,
            leadTime: 60,
            now: self.reference.addingTimeInterval(60)
        ) == nil)

        let afterSnooze = self.reference.addingTimeInterval(5 * 60)
        #expect(MeetingNagPlanner.eventToNag(
            events: [event],
            state: state,
            leadTime: 60,
            now: afterSnooze
        ) == event)
    }

    @Test
    func untilEventSnoozeReturnsAtStartAndNeverAfterEnd() {
        let event = Self.makeEvent(startingIn: 90, from: self.reference)
        var state = MeetingNagState()
        state.snooze(event, until: event.startDate)

        #expect(MeetingNagPlanner.eventToNag(
            events: [event],
            state: state,
            leadTime: 60,
            now: self.reference
        ) == nil)
        #expect(MeetingNagPlanner.eventToNag(
            events: [event],
            state: state,
            leadTime: 60,
            now: event.startDate
        ) == event)
        #expect(MeetingNagPlanner.eventToNag(
            events: [event],
            state: state,
            leadTime: 60,
            now: event.endDate
        ) == nil)
    }

    @Test
    func picksTheEarliestOfOverlappingCandidates() {
        let sooner = Self.makeEvent(id: "sooner", startingIn: 20, from: self.reference)
        let later = Self.makeEvent(id: "later", startingIn: 50, from: self.reference)

        let shown = MeetingNagPlanner.eventToNag(
            events: [later, sooner],
            state: MeetingNagState(),
            leadTime: 60,
            now: self.reference
        )
        #expect(shown == sooner)
    }

    @Test
    func neverNagsForDeclinedMeetings() {
        let declined = Self.makeEvent(
            startingIn: 30,
            from: self.reference,
            attendanceStatus: .declined
        )

        #expect(MeetingNagPlanner.eventToNag(
            events: [declined],
            state: MeetingNagState(),
            leadTime: 60,
            now: self.reference
        ) == nil)
    }

    @Test
    func resolvesDeclinedStatusWhenEventKitMarksTheCurrentUser() {
        let status = CalendarAttendanceResolver.status(
            organizer: Self.participant(name: "Organizer", status: "Accepted"),
            participants: [
                Self.participant(
                    name: "Jimmy Strid",
                    email: "jimmy@example.com",
                    status: "Declined",
                    isCurrentUser: true
                ),
            ],
            accountNames: ["Work"],
            currentUserNames: ["Jimmy Strid"]
        )

        #expect(status == .declined)
    }

    @Test
    func resolvesDeclinedStatusFromCalendarAccountWhenCurrentUserFlagIsMissing() {
        let status = CalendarAttendanceResolver.status(
            organizer: Self.participant(name: "Organizer", status: "Accepted"),
            participants: [
                Self.participant(
                    name: "Jimmy",
                    email: "jimmy@example.com",
                    status: "Declined"
                ),
            ],
            accountNames: ["Work (jimmy@example.com)"],
            currentUserNames: []
        )

        #expect(status == .declined)
    }

    @Test
    func doesNotTreatAnotherDeclinedAttendeeAsTheCurrentUser() {
        let status = CalendarAttendanceResolver.status(
            organizer: Self.participant(
                name: "Jimmy Strid",
                status: "Accepted",
                isCurrentUser: true
            ),
            participants: [
                Self.participant(
                    name: "Taylor",
                    email: "taylor@example.com",
                    status: "Declined"
                ),
            ],
            accountNames: ["Work (jimmy@example.com)"],
            currentUserNames: ["Jimmy Strid"]
        )

        #expect(status == .organizer)
    }

    @Test
    func treatsSharedCalendarEventWithoutCurrentAttendeeAsNotParticipating() {
        let status = CalendarAttendanceResolver.status(
            organizer: Self.participant(
                name: "Team facilitator",
                email: "facilitator@example.com",
                status: "Accepted"
            ),
            participants: [
                Self.participant(
                    name: "Taylor",
                    email: "taylor@example.com",
                    status: "Accepted"
                ),
                Self.participant(
                    name: "Morgan",
                    email: "morgan@example.com",
                    status: "Accepted"
                ),
            ],
            accountNames: ["Work (jimmy@example.com)"],
            currentUserNames: ["Jimmy Strid"]
        )

        #expect(status == .notParticipant)
        let event = Self.makeEvent(
            startingIn: 30,
            from: self.reference,
            attendanceStatus: status
        )
        #expect(MeetingNagPlanner.eventToNag(
            events: [event],
            state: MeetingNagState(),
            leadTime: 60,
            now: self.reference
        ) == nil)
    }

    @Test
    func keepsPersonalEventsWithoutAttendeesEligible() {
        let status = CalendarAttendanceResolver.status(
            organizer: nil,
            participants: [],
            accountNames: ["jimmy@example.com"],
            currentUserNames: ["Jimmy Strid"]
        )

        #expect(status == .unknown)
        let event = Self.makeEvent(
            startingIn: 30,
            from: self.reference,
            attendanceStatus: status
        )
        #expect(MeetingNagPlanner.eventToNag(
            events: [event],
            state: MeetingNagState(),
            leadTime: 60,
            now: self.reference
        ) == event)
    }

    @Test
    func recurringOccurrencesTrackStateIndependently() {
        let today = Self.makeEvent(id: "daily", startingIn: 30, from: self.reference)
        let tomorrow = Self.makeEvent(
            id: "daily",
            startingIn: 30 + 24 * 60 * 60,
            from: self.reference
        )
        #expect(today.occurrenceKey != tomorrow.occurrenceKey)

        var state = MeetingNagState()
        state.dismiss(today)
        #expect(MeetingNagPlanner.eventToNag(
            events: [today, tomorrow],
            state: state,
            leadTime: 60,
            now: tomorrow.startDate.addingTimeInterval(-30)
        ) == tomorrow)
    }

    @Test
    func pruneDropsStateForVanishedEvents() {
        let kept = Self.makeEvent(id: "kept", startingIn: 60, from: self.reference)
        let gone = Self.makeEvent(id: "gone", startingIn: 60, from: self.reference)

        var state = MeetingNagState()
        state.dismiss(gone)
        state.snooze(kept, until: self.reference.addingTimeInterval(60))
        state.prune(keeping: [kept])

        #expect(state.dismissedKeys.isEmpty)
        #expect(state.snoozedUntil.keys.contains(kept.occurrenceKey))
    }

    @Test
    func recognizesGoogleMeetLinks() throws {
        #expect(MeetingLinkOpener.isGoogleMeetLink(
            try #require(URL(string: "https://meet.google.com/abc-defg-hij"))
        ))
        #expect(!MeetingLinkOpener.isGoogleMeetLink(
            try #require(URL(string: "https://zoom.us/j/123456"))
        ))
        #expect(!MeetingLinkOpener.isGoogleMeetLink(
            try #require(URL(string: "https://evil.example/meet.google.com"))
        ))
    }

    @Test
    func findsGoogleMeetPWAIncludingSuffixedInstalls() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(MeetingLinkOpener.googleMeetApp(searchingIn: [root]) == nil)

        let resolvedMatch = { (expected: URL) in
            MeetingLinkOpener.googleMeetApp(searchingIn: [root])?
                .resolvingSymlinksInPath().path == expected.resolvingSymlinksInPath().path
        }

        let suffixed = root.appendingPathComponent("Google Meet 1.app", isDirectory: true)
        try FileManager.default.createDirectory(at: suffixed, withIntermediateDirectories: true)
        #expect(resolvedMatch(suffixed))

        let exact = root.appendingPathComponent("Google Meet.app", isDirectory: true)
        try FileManager.default.createDirectory(at: exact, withIntermediateDirectories: true)
        #expect(resolvedMatch(exact))
    }

    @Test
    func parsesCalendarColorHex() {
        #expect(Color(hex: "#FF8000") != nil)
        #expect(Color(hex: "4A90D9") != nil)
        #expect(Color(hex: "notacolor") == nil)
        #expect(Color(hex: "#FFF") == nil)
    }

    private static func makeEvent(
        id: String = "event-1",
        startingIn offset: TimeInterval,
        from reference: Date,
        duration: TimeInterval = 30 * 60,
        meetingURL: URL? = URL(string: "https://meet.google.com/abc-defg-hij"),
        attendanceStatus: CalendarAttendanceStatus = .unknown
    ) -> UpcomingCalendarEvent {
        let start = reference.addingTimeInterval(offset)
        return UpcomingCalendarEvent(
            id: id,
            title: "Design Review",
            startDate: start,
            endDate: start.addingTimeInterval(duration),
            meetingURL: meetingURL,
            calendarColorHex: "#4A90D9",
            attendanceStatus: attendanceStatus
        )
    }

    private static func participant(
        name: String,
        email: String? = nil,
        status: String,
        isCurrentUser: Bool = false
    ) -> CalendarParticipant {
        CalendarParticipant(
            name: name,
            email: email,
            status: status,
            role: "Required",
            isCurrentUser: isCurrentUser
        )
    }
}
