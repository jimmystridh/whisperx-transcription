import AppKit
import SwiftUI

@MainActor
final class MeetingNagScheduler: ObservableObject {
    @Published private(set) var visibleEventKey: String?

    private let calendarService: MeetingCalendarService
    private let settings: SettingsStore
    private var state = MeetingNagState()
    private var cachedEvents: [UpcomingCalendarEvent] = []
    private var lastCalendarRefresh: Date = .distantPast
    private var pollingTask: Task<Void, Never>?
    private var window: NSWindow?

    private static let planningInterval: TimeInterval = 2
    private static let calendarRefreshInterval: TimeInterval = 30

    init(calendarService: MeetingCalendarService, settings: SettingsStore) {
        self.calendarService = calendarService
        self.settings = settings

        self.pollingTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                self.tick()
                do {
                    try await Task.sleep(for: .seconds(Self.planningInterval))
                } catch {
                    return
                }
            }
        }
    }

    func tick(now: Date = Date()) {
        if now.timeIntervalSince(self.lastCalendarRefresh) >= Self.calendarRefreshInterval {
            self.cachedEvents = settings.meetingNagEnabled || settings.briefingsEnabled
                ? self.calendarService.upcomingEvents(from: now) : []
            MeetingBriefings.shared.refresh(events: settings.briefingsEnabled ? cachedEvents : [],
                                            now: now, leadMinutes: settings.briefingMinutes)
            self.lastCalendarRefresh = now
            self.state.prune(keeping: self.cachedEvents)
        }

        guard self.settings.meetingNagEnabled else {
            self.closeWindow()
            return
        }

        if let visibleEventKey = self.visibleEventKey {
            let stillRelevant = self.cachedEvents.contains {
                $0.occurrenceKey == visibleEventKey && now < $0.endDate
            }
            if stillRelevant { return }
            self.closeWindow()
        }

        let leadTime = TimeInterval(max(0, self.settings.meetingNagLeadMinutes)) * 60
        guard let event = MeetingNagPlanner.eventToNag(
            events: self.cachedEvents,
            state: self.state,
            leadTime: leadTime,
            now: now
        ) else {
            return
        }
        self.show(event)
    }

    private func show(_ event: UpcomingCalendarEvent) {
        let view = MeetingNagView(
            event: event,
            onJoin: { [weak self] url in
                MeetingLinkOpener.open(url)
                self?.dismiss(event)
            },
            onDismiss: { [weak self] in
                self?.dismiss(event)
            },
            onSnooze: { [weak self] interval in
                self?.snooze(event, until: Date().addingTimeInterval(interval))
            },
            onSnoozeUntilEvent: { [weak self] in
                self?.snooze(event, until: event.startDate)
            }
        )

        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let window = self.window ?? Self.makeWindow()
        self.window = window
        let hostingController = NSHostingController(rootView: view)
        hostingController.sizingOptions = []
        window.contentViewController = hostingController
        window.setFrame(screen.frame, display: true)
        self.visibleEventKey = event.occurrenceKey
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func dismiss(_ event: UpcomingCalendarEvent) {
        self.state.dismiss(event)
        self.closeWindow()
    }

    private func snooze(_ event: UpcomingCalendarEvent, until date: Date) {
        self.state.snooze(event, until: date)
        self.closeWindow()
    }

    private func closeWindow() {
        self.window?.orderOut(nil)
        self.window?.contentViewController = nil
        self.visibleEventKey = nil
    }

    private static func makeWindow() -> NSWindow {
        let window = MeetingNagWindow(
            contentRect: NSScreen.main?.frame ?? .zero,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.animationBehavior = .alertPanel
        window.appearance = NSAppearance(named: .darkAqua)
        return window
    }

    deinit {
        self.pollingTask?.cancel()
    }
}

private final class MeetingNagWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}
