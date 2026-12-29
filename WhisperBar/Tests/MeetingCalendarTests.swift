import Foundation
import Testing
import UserNotifications

@testable import WhisperBar

@Suite(.serialized)
struct MeetingCalendarTests {
    @Test
    func exactGoogleMeetCodeWinsOverConcurrentCalendarEvents() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let target = Self.target(windowTitle: "abc-defg-hij - Google Meet")
        let generic = Self.candidate(
            id: "generic",
            title: "Focus time",
            start: now.addingTimeInterval(-600),
            end: now.addingTimeInterval(2_400),
            details: "No conference"
        )
        let meeting = Self.candidate(
            id: "meet",
            title: "Architecture review",
            start: now.addingTimeInterval(-300),
            end: now.addingTimeInterval(3_300),
            details: "Join https://meet.google.com/abc-defg-hij",
            meetingURL: URL(string: "https://meet.google.com/abc-defg-hij")
        )

        let matched = CalendarMeetingMatcher.bestMatch(
            candidates: [generic, meeting],
            target: target,
            at: now
        )

        #expect(matched?.eventIdentifier == "meet")
        #expect(matched?.context.title == "Architecture review")
    }

    @Test
    func ignoresPersonalEventsWithoutMeetingDetails() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let familyBlock = Self.candidate(
            id: "family",
            title: "Lovisa",
            start: now.addingTimeInterval(-300),
            end: now.addingTimeInterval(14_100),
            details: "Lovisa"
        )

        #expect(CalendarMeetingMatcher.bestMatch(
            candidates: [familyBlock],
            target: Self.target(windowTitle: "Meet – oqu-rmnf-dea"),
            at: now
        ) == nil)
    }

    @Test
    func ignoresEventsForADifferentGoogleMeet() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let otherMeeting = Self.candidate(
            id: "other",
            title: "Sprint review",
            start: now.addingTimeInterval(-120),
            end: now.addingTimeInterval(3_000),
            details: "Join https://meet.google.com/xyz-wxyz-xyz",
            meetingURL: URL(string: "https://meet.google.com/xyz-wxyz-xyz")
        )

        #expect(CalendarMeetingMatcher.bestMatch(
            candidates: [otherMeeting],
            target: Self.target(windowTitle: "Meet – oqu-rmnf-dea"),
            at: now,
            identity: MeetingIdentity(meetingCode: "oqu-rmnf-dea", meetingName: nil)
        ) == nil)
    }

    @Test
    func meetingNameFromGoogleMeetPicksTheMatchingEvent() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let overlapping = Self.candidate(
            id: "overlapping",
            title: "Customer planning",
            start: now.addingTimeInterval(-60),
            end: now.addingTimeInterval(3_000),
            details: "Customer planning",
            participants: [Self.participant("Taylor")]
        )
        let named = Self.candidate(
            id: "named",
            title: "Architecture review",
            start: now.addingTimeInterval(-900),
            end: now.addingTimeInterval(2_700),
            details: "Architecture review"
        )

        let matched = CalendarMeetingMatcher.bestMatch(
            candidates: [overlapping, named],
            target: Self.target(windowTitle: "Meet – Architecture review 🔊"),
            at: now
        )

        #expect(matched?.eventIdentifier == "named")
    }

    @Test
    func timingInfersMeetingWhenCalendarEventHasNoJoinURL() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let active = Self.candidate(
            id: "active",
            title: "Customer planning",
            start: now.addingTimeInterval(-120),
            end: now.addingTimeInterval(3_000),
            details: "Customer planning",
            participants: [Self.participant("Taylor", isCurrentUser: true)]
        )
        let later = Self.candidate(
            id: "later",
            title: "Later meeting",
            start: now.addingTimeInterval(1_500),
            end: now.addingTimeInterval(3_600),
            details: "Later meeting"
        )

        let matched = CalendarMeetingMatcher.bestMatch(
            candidates: [later, active],
            target: Self.target(),
            at: now
        )

        #expect(matched?.eventIdentifier == "active")
    }

    @Test
    func nonParticipantEventCannotNameARecordingEvenWithAnExactMeetingCode() {
        let joinedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let unrelated = Self.candidate(
            id: "unrelated",
            title: "Backlog refinement",
            start: joinedAt.addingTimeInterval(-27 * 60),
            end: joinedAt.addingTimeInterval(33 * 60),
            details: "Join https://meet.google.com/abc-defg-hij",
            participants: [Self.participant("Someone Else")],
            meetingURL: URL(string: "https://meet.google.com/abc-defg-hij")
        )

        let matched = CalendarMeetingMatcher.bestMatch(
            candidates: [unrelated],
            target: Self.target(),
            at: joinedAt,
            currentUserNames: ["Jimmy Strid"]
        )

        #expect(matched == nil)
    }

    @Test
    func joiningThreeMinutesEarlyPrefersTheImminentMeeting() {
        let joinedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let currentUser = Self.participant("Jimmy Strid", isCurrentUser: true)
        let longRunning = Self.candidate(
            id: "long-running",
            title: "Earlier meeting",
            start: joinedAt.addingTimeInterval(-27 * 60),
            end: joinedAt.addingTimeInterval(33 * 60),
            details: "https://meet.google.com/old-meeting",
            participants: [currentUser],
            meetingURL: URL(string: "https://meet.google.com/old-meeting")
        )
        let imminent = Self.candidate(
            id: "imminent",
            title: "14:30 meeting",
            start: joinedAt.addingTimeInterval(3 * 60),
            end: joinedAt.addingTimeInterval(63 * 60),
            details: "https://meet.google.com/new-meeting",
            participants: [currentUser],
            meetingURL: URL(string: "https://meet.google.com/new-meeting")
        )

        let matched = CalendarMeetingMatcher.bestMatch(
            candidates: [longRunning, imminent],
            target: Self.target(windowTitle: "Afternoon meeting - Google Meet"),
            at: joinedAt,
            currentUserNames: ["Jimmy Strid"]
        )

        #expect(matched?.eventIdentifier == "imminent")
    }

    @Test
    func ignoresAllDayAndStaleEvents() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let allDay = CalendarEventCandidate(
            eventIdentifier: "all-day",
            title: "Holiday",
            startDate: now.addingTimeInterval(-3_600),
            endDate: now.addingTimeInterval(3_600),
            isAllDay: true,
            calendarName: "Work",
            accountName: "work@example.com",
            isGoogleCalendar: true,
            organizer: nil,
            participants: [],
            meetingURL: nil,
            location: nil,
            searchableDetails: "https://meet.google.com/abc-defg-hij"
        )
        let stale = Self.candidate(
            id: "stale",
            title: "Old meeting",
            start: now.addingTimeInterval(-7_200),
            end: now.addingTimeInterval(-3_600),
            details: "https://meet.google.com/abc-defg-hij"
        )

        #expect(CalendarMeetingMatcher.bestMatch(
            candidates: [allDay, stale],
            target: Self.target(),
            at: now
        ) == nil)
    }

    @MainActor
    @Test
    func calendarEnrichmentPreservesManualNotesAndAddsParticipantsToMarkdown() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(
            projectRoot: root,
            appSupport: root.appendingPathComponent("support", isDirectory: true),
            stateDirectory: root.appendingPathComponent("state", isDirectory: true)
        )
        try paths.createRuntimeDirectories()
        let reference = TranscriptNoteReference(
            documentID: "calendar-note",
            baseName: "Google Meet recording",
            originalFilename: "Google Meet recording.m4a",
            paths: paths
        )
        let repository = TranscriptNoteRepository(paths: paths)
        try repository.save(
            reference: reference,
            title: "My deliberately chosen title",
            notes: "Do not overwrite this decision."
        )
        let context = Self.candidate(
            id: "calendar-event",
            title: "Calendar event title",
            start: Date(),
            end: Date().addingTimeInterval(3_600),
            details: "https://meet.google.com/abc-defg-hij",
            participants: [Self.participant("Taylor")],
            meetingURL: URL(string: "https://meet.google.com/abc-defg-hij")
        ).context

        let enriched = try repository.enrich(
            reference: reference,
            calendarContext: context
        )

        #expect(enriched.title == "My deliberately chosen title")
        #expect(enriched.notes == "Do not overwrite this decision.")
        #expect(enriched.calendarContext?.participants.first?.displayName == "Taylor")
        let markdown = try String(
            contentsOf: repository.markdownURL(baseName: reference.baseName),
            encoding: .utf8
        )
        #expect(markdown.contains("## Meeting"))
        #expect(markdown.contains("**Invitees:** Taylor"))
        #expect(markdown.contains("Do not overwrite this decision."))
    }

    @Test
    func recordingNotificationPayloadRoundTripsNoteReference() throws {
        let reference = TranscriptNoteReference(
            documentID: "notification-note",
            baseName: "Planning",
            originalFilename: "Planning.m4a",
            textURL: URL(fileURLWithPath: "/tmp/Planning.txt"),
            jsonURL: URL(fileURLWithPath: "/tmp/formats/Planning.json")
        )

        let decoded = try #require(RecordingNotificationPayload(
            userInfo: RecordingNotificationPayload(reference: reference).userInfo
        ))

        #expect(decoded.reference == reference)
    }

    @Test
    func recordingNotificationActionsRouteToTheRequestedOperation() {
        #expect(NotificationManager.recordingAction(
            for: UNNotificationDefaultActionIdentifier
        ) == .takeNotes)
        #expect(NotificationManager.recordingAction(
            for: NotificationManager.takeNotesAction
        ) == .takeNotes)
        #expect(NotificationManager.recordingAction(
            for: NotificationManager.stopRecordingAction
        ) == .stopAndTranscribe)
        #expect(NotificationManager.recordingAction(
            for: NotificationManager.abortRecordingAction
        ) == .abort)
        #expect(NotificationManager.recordingAction(for: "UNKNOWN") == nil)
    }

    private static func target(
        windowTitle: String = "abc-defg-hij - Google Meet"
    ) -> MeetingCaptureTarget {
        MeetingCaptureTarget(
            software: .googleMeet,
            windowID: 1,
            processID: 2,
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            windowTitle: windowTitle
        )
    }

    private static func participant(
        _ name: String,
        isCurrentUser: Bool = false
    ) -> CalendarParticipant {
        CalendarParticipant(
            name: name,
            email: "\(name.lowercased())@example.com",
            status: "Accepted",
            role: "Required",
            isCurrentUser: isCurrentUser
        )
    }

    private static func candidate(
        id: String,
        title: String,
        start: Date,
        end: Date,
        details: String,
        participants: [CalendarParticipant] = [],
        meetingURL: URL? = nil
    ) -> CalendarEventCandidate {
        CalendarEventCandidate(
            eventIdentifier: id,
            title: title,
            startDate: start,
            endDate: end,
            isAllDay: false,
            calendarName: "Work",
            accountName: "work@example.com",
            isGoogleCalendar: true,
            organizer: CalendarParticipant(
                name: "Morgan",
                email: "morgan@example.com",
                status: "Accepted",
                role: "Chair",
                isCurrentUser: false
            ),
            participants: participants,
            meetingURL: meetingURL,
            location: nil,
            searchableDetails: details
        )
    }
}
