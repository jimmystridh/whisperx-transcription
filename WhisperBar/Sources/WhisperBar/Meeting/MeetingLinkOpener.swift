import AppKit
import Foundation

enum MeetingLinkOpener {
    @MainActor
    static func open(_ url: URL) {
        if self.isGoogleMeetLink(url),
           let appURL = self.googleMeetApp()
        {
            NSWorkspace.shared.open(
                [url],
                withApplicationAt: appURL,
                configuration: NSWorkspace.OpenConfiguration()
            ) { _, error in
                guard error != nil else { return }
                DispatchQueue.main.async {
                    NSWorkspace.shared.open(url)
                }
            }
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    static func isGoogleMeetLink(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "meet.google.com" || host.hasSuffix(".meet.google.com")
    }

    static func googleMeetApp(
        searchingIn directories: [URL]? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        let directories = directories ?? Self.defaultSearchDirectories(fileManager: fileManager)
        for directory in directories {
            let exact = directory.appendingPathComponent("Google Meet.app", isDirectory: true)
            if fileManager.fileExists(atPath: exact.path) {
                return exact
            }

            let contents = (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            )) ?? []
            if let fallback = contents.first(where: { candidate in
                candidate.pathExtension == "app"
                    && candidate.lastPathComponent.hasPrefix("Google Meet")
            }) {
                return fallback
            }
        }
        return nil
    }

    private static func defaultSearchDirectories(fileManager: FileManager) -> [URL] {
        let home = fileManager.homeDirectoryForCurrentUser
        let browserAppFolders = [
            "Chrome Apps.localized",
            "Chrome Apps",
            "Edge Apps.localized",
            "Brave Browser Apps.localized",
            "Comet Apps.localized",
        ]
        return browserAppFolders.map {
            home.appendingPathComponent("Applications/\($0)", isDirectory: true)
        } + [
            home.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications", isDirectory: true),
        ]
    }
}
