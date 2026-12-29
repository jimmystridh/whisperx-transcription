import Combine
import Foundation
import OSLog

@MainActor
final class BrowserMeetingBridge: ObservableObject {
    static let reportLifetime: TimeInterval = 75

    @Published private(set) var reports: [BrowserMeetReport] = []
    @Published private(set) var lastContactAt: Date?

    private var receivedReports: [Int: (report: BrowserMeetReport, receivedAt: Date)] = [:]
    private var server: BrowserExtensionServer?
    private var expiryTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.whisperx.whisperbar", category: "browser-extension")

    func isExtensionConnected(at now: Date = Date()) -> Bool {
        self.lastContactAt.map { now.timeIntervalSince($0) < Self.reportLifetime } ?? false
    }

    func start() {
        guard self.server == nil else { return }
        let server = BrowserExtensionServer { [weak self] report in
            Task { @MainActor in
                self?.receive(report)
            }
        }
        do {
            try server.start()
            self.server = server
        } catch {
            self.logger.error("Could not listen for the Google Meet extension: \(error.localizedDescription, privacy: .public)")
        }

        self.expiryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                self?.removeExpiredReports()
            }
        }
    }

    func stop() {
        self.server?.stop()
        self.server = nil
        self.expiryTask?.cancel()
        self.expiryTask = nil
    }

    func receive(_ report: BrowserMeetReport, at receivedAt: Date = Date()) {
        if !self.isExtensionConnected(at: receivedAt) {
            self.logger.notice("Google Meet extension connected")
        }
        self.lastContactAt = receivedAt

        let previous = self.receivedReports[report.tabID]?.report
        if report.closed == true {
            self.receivedReports[report.tabID] = nil
        } else {
            self.receivedReports[report.tabID] = (report, receivedAt)
        }
        if previous?.inCall != report.inCall || previous?.meetingCode != report.meetingCode, report.closed != true {
            self.logger.notice(
                "Google Meet tab \(report.tabID, privacy: .public) \(report.meetingCode ?? "-", privacy: .public): \(report.inCall ? "in call" : "not in call", privacy: .public), mute button \(report.microphoneMuted == nil ? "not found" : "found", privacy: .public), title \(report.title, privacy: .public)"
            )
        }
        if previous?.microphoneMuted != report.microphoneMuted, report.inCall {
            self.logger.notice("Google Meet microphone \(report.microphoneMuted == true ? "muted" : "unmuted", privacy: .public)")
        }
        if previous?.inCall == true, report.hasLeftCall {
            self.logger.notice("Left Google Meet call \(report.meetingCode ?? "", privacy: .public)")
        }
        self.publishReports()
    }

    func removeExpiredReports(now: Date = Date()) {
        let before = self.receivedReports.count
        self.receivedReports = self.receivedReports.filter {
            now.timeIntervalSince($0.value.receivedAt) < Self.reportLifetime
        }
        if self.receivedReports.count != before {
            self.publishReports()
        }
    }

    private func publishReports() {
        let reports = self.receivedReports.values
            .sorted { $0.receivedAt > $1.receivedAt }
            .map(\.report)
        if reports != self.reports {
            self.reports = reports
        }
    }
}
