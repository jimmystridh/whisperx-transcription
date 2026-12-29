import AppKit
import Foundation
import OSLog
import UserNotifications

final class NotificationManager: NSObject, @unchecked Sendable {
    static let shared = NotificationManager()

    private var center: UNUserNotificationCenter?
    private let logger = Logger(subsystem: "com.whisperx.whisperbar", category: "notifications")

    // Action identifiers
    static let openAction = "OPEN_TRANSCRIPT"
    static let copyAction = "COPY_TRANSCRIPT"
    static let showInFinderAction = "SHOW_IN_FINDER"
    static let transcriptCategory = "TRANSCRIPT_COMPLETE"
    static let recordingCategory = "MEETING_RECORDING"
    static let takeNotesAction = "TAKE_MEETING_NOTES"
    static let stopRecordingAction = "STOP_MEETING_RECORDING"
    static let abortRecordingAction = "ABORT_MEETING_RECORDING"

    override private init() {
        super.init()
        if Bundle.main.bundleURL.pathExtension == "app",
           Bundle.main.bundleIdentifier != nil
        {
            self.center = UNUserNotificationCenter.current()
            self.center?.delegate = self
            self.setupCategories()
        }
    }

    private func setupCategories() {
        let openAction = UNNotificationAction(
            identifier: Self.openAction,
            title: "Open",
            options: [.foreground]
        )

        let copyAction = UNNotificationAction(
            identifier: Self.copyAction,
            title: "Copy Text",
            options: []
        )

        let showInFinderAction = UNNotificationAction(
            identifier: Self.showInFinderAction,
            title: "Show in Finder",
            options: [.foreground]
        )

        let transcriptCategory = UNNotificationCategory(
            identifier: Self.transcriptCategory,
            actions: [openAction, copyAction, showInFinderAction],
            intentIdentifiers: [],
            options: []
        )

        let takeNotesAction = UNNotificationAction(
            identifier: Self.takeNotesAction,
            title: "Take Notes",
            options: [.foreground]
        )
        let stopRecordingAction = UNNotificationAction(
            identifier: Self.stopRecordingAction,
            title: "Stop & Transcribe",
            options: [.destructive]
        )
        let abortRecordingAction = UNNotificationAction(
            identifier: Self.abortRecordingAction,
            title: "Abort Recording",
            options: [.destructive]
        )
        let recordingCategory = UNNotificationCategory(
            identifier: Self.recordingCategory,
            actions: [takeNotesAction, stopRecordingAction, abortRecordingAction],
            intentIdentifiers: [],
            options: []
        )

        self.center?.setNotificationCategories([transcriptCategory, recordingCategory])
    }

    func requestAuthorization() {
        self.center?.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                print("Notification authorization error: \(error)")
            }
        }
    }

    func notifyStarted(filename: String, duration: TimeInterval) {
        guard self.notificationsEnabled else { return }

        let content = UNMutableNotificationContent()
        content.title = "Transcription Started"
        content.body = "\(filename) (\(self.formatDuration(duration)))"
        content.sound = nil // Silent for start

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil)

        self.center?.add(request)
    }

    func notifyRecordingStarted(
        reference: TranscriptNoteReference,
        meetingName: String,
        participantNames: [String]
    ) {
        guard self.notificationsEnabled else { return }

        let content = UNMutableNotificationContent()
        content.title = "Meeting Recording Started"
        if participantNames.isEmpty {
            content.body = "\(meetingName) is being recorded. Open the meeting note or stop the recording at any time."
        } else {
            let shownNames = participantNames.prefix(3).joined(separator: ", ")
            let remaining = max(0, participantNames.count - 3)
            let suffix = remaining > 0 ? " +\(remaining) more" : ""
            content.body = "\(meetingName) · \(shownNames)\(suffix)"
        }
        content.sound = .default
        content.categoryIdentifier = Self.recordingCategory
        content.userInfo = RecordingNotificationPayload(reference: reference).userInfo

        self.center?.add(UNNotificationRequest(
            identifier: Self.recordingNotificationIdentifier(reference: reference),
            content: content,
            trigger: nil
        )) { [logger = self.logger] error in
            if let error {
                logger.error("Could not deliver recording notification: \(error.localizedDescription, privacy: .public)")
            } else {
                logger.notice("Delivered recording-start notification for \(meetingName, privacy: .public)")
            }
        }
    }

    func dismissRecordingNotification(reference: TranscriptNoteReference) {
        let identifier = Self.recordingNotificationIdentifier(reference: reference)
        self.center?.removeDeliveredNotifications(withIdentifiers: [identifier])
        self.center?.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    func notifyCompleted(
        filename: String,
        transcriptPath: String?,
        language: String,
        speakerCount: Int
    ) {
        guard self.notificationsEnabled else { return }

        let content = UNMutableNotificationContent()
        content.title = "Transcription Complete"

        var bodyParts = [filename]
        bodyParts.append(self.languageFlag(language))
        if speakerCount > 0 {
            bodyParts.append("\(speakerCount) speaker\(speakerCount == 1 ? "" : "s")")
        }
        content.body = bodyParts.joined(separator: " • ")

        content.sound = UNNotificationSound(named: UNNotificationSoundName("Glass"))
        content.categoryIdentifier = "TRANSCRIPT_COMPLETE"

        if let path = transcriptPath {
            content.userInfo = ["transcriptPath": path]
        }

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil)

        self.center?.add(request)
    }

    func notifyDraftReady(filename: String, transcriptPath: String) {
        guard self.notificationsEnabled else { return }

        let content = UNMutableNotificationContent()
        content.title = "Fast Draft Ready"
        content.body = "\(filename) is ready to review while the final transcript is being prepared."
        content.sound = nil
        content.categoryIdentifier = Self.transcriptCategory
        content.userInfo = ["transcriptPath": transcriptPath]

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        self.center?.add(request)
    }

    func notifyFailed(filename: String, error: String) {
        guard self.notificationsEnabled else { return }

        let content = UNMutableNotificationContent()
        content.title = "Transcription Failed"
        content.body = "\(filename): \(error)"
        content.sound = UNNotificationSound.default

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil)

        self.center?.add(request)
    }

    func notifyFilesAdded(count: Int) {
        guard self.notificationsEnabled else { return }

        let content = UNMutableNotificationContent()
        content.title = "Files Added for Transcription"
        content.body = count == 1 ? "1 file added to queue" : "\(count) files added to queue"
        content.sound = nil

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil)

        self.center?.add(request)
    }

    func notifyCaptureWarning(_ message: String) {
        guard notificationsEnabled else { return }
        notifyError(title: "Check recording audio", message: message)
    }

    func notifyError(title: String, message: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = message
        content.sound = UNNotificationSound.default

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil)

        self.center?.add(request)
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        let secs = Int(seconds.truncatingRemainder(dividingBy: 60))
        if minutes > 0 {
            return "\(minutes)m \(secs)s"
        }
        return "\(secs)s"
    }

    private var notificationsEnabled: Bool {
        UserDefaults.standard.object(forKey: "notificationsEnabled") as? Bool ?? true
    }

    private func languageFlag(_ language: String) -> String {
        switch language.lowercased() {
        case "sv": "🇸🇪 Swedish"
        case "en": "🇺🇸 English"
        default: "🌐 \(language.uppercased())"
        }
    }

    private static func recordingNotificationIdentifier(
        reference: TranscriptNoteReference
    ) -> String {
        "meeting-recording-\(reference.documentID)"
    }

    static func recordingAction(for identifier: String) -> RecordingNotificationAction? {
        switch identifier {
        case UNNotificationDefaultActionIdentifier, Self.takeNotesAction:
            .takeNotes
        case Self.stopRecordingAction:
            .stopAndTranscribe
        case Self.abortRecordingAction:
            .abort
        default:
            nil
        }
    }
}

enum RecordingNotificationAction: Equatable, Sendable {
    case takeNotes
    case stopAndTranscribe
    case abort
}

struct RecordingNotificationPayload: Equatable, Sendable {
    let reference: TranscriptNoteReference

    init(reference: TranscriptNoteReference) {
        self.reference = reference
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let documentID = userInfo["noteDocumentID"] as? String,
              let baseName = userInfo["noteBaseName"] as? String,
              let originalFilename = userInfo["noteOriginalFilename"] as? String,
              let textPath = userInfo["noteTextPath"] as? String,
              let jsonPath = userInfo["noteJSONPath"] as? String
        else {
            return nil
        }
        self.reference = TranscriptNoteReference(
            documentID: documentID,
            baseName: baseName,
            originalFilename: originalFilename,
            textURL: URL(fileURLWithPath: textPath),
            jsonURL: URL(fileURLWithPath: jsonPath)
        )
    }

    var userInfo: [AnyHashable: Any] {
        [
            "noteDocumentID": self.reference.documentID,
            "noteBaseName": self.reference.baseName,
            "noteOriginalFilename": self.reference.originalFilename,
            "noteTextPath": self.reference.textURL.path,
            "noteJSONPath": self.reference.jsonURL.path,
        ]
    }
}

extension NotificationManager: UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionIdentifier = response.actionIdentifier
        if let recordingAction = Self.recordingAction(for: actionIdentifier) {
            switch recordingAction {
            case .takeNotes:
                if let payload = RecordingNotificationPayload(
                    userInfo: response.notification.request.content.userInfo
                ) {
                    self.logger.notice("Opening meeting note from recording notification")
                    Task { @MainActor in
                        TranscriptPreviewWindowManager.shared.open(liveReference: payload.reference)
                    }
                    completionHandler()
                    return
                }

            case .stopAndTranscribe:
                self.logger.notice("Stopping meeting recording from notification")
                Task { @MainActor in
                    await NativeTranscriptionStore.shared.stopMeetingRecording()
                }
                completionHandler()
                return

            case .abort:
                self.logger.notice("Aborting meeting recording from notification")
                Task { @MainActor in
                    await NativeTranscriptionStore.shared.abortMeetingRecording()
                }
                completionHandler()
                return
            }
        }

        guard let path = response.notification.request.content.userInfo["transcriptPath"] as? String else {
            completionHandler()
            return
        }

        let url = URL(fileURLWithPath: path)

        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier, Self.openAction:
            // Open the transcript with default app
            NSWorkspace.shared.open(url)

        case Self.copyAction:
            // Copy transcript contents to clipboard
            if let content = try? String(contentsOf: url, encoding: .utf8) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(content, forType: .string)
            }

        case Self.showInFinderAction:
            // Reveal in Finder
            NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)

        default:
            break
        }

        completionHandler()
    }

    func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Show notifications even when app is in foreground
        completionHandler([.banner, .sound])
    }
}
