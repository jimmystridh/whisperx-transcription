import Foundation

struct AppPaths: Sendable {
    let projectRoot: URL
    let appSupport: URL
    let stateDirectory: URL

    init(
        projectRoot: URL,
        appSupport: URL,
        stateDirectory: URL
    ) {
        self.projectRoot = projectRoot.standardizedFileURL
        self.appSupport = appSupport.standardizedFileURL
        self.stateDirectory = stateDirectory.standardizedFileURL
    }

    static var live: AppPaths {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        let configuredRoot = ProcessInfo.processInfo.environment["WHISPERX_HOME"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let projectRoot = configuredRoot
            ?? home.appendingPathComponent("Documents/whisperx-transcription", isDirectory: true)
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("WhisperBar", isDirectory: true)

        return AppPaths(
            projectRoot: projectRoot,
            appSupport: appSupport,
            stateDirectory: home.appendingPathComponent(".whisperx", isDirectory: true)
        )
    }

    var incoming: URL {
        self.projectRoot.appendingPathComponent("incoming", isDirectory: true)
    }

    var transcripts: URL {
        self.projectRoot.appendingPathComponent("transcripts", isDirectory: true)
    }

    var archive: URL {
        self.projectRoot.appendingPathComponent("recording_archive", isDirectory: true)
    }

    var transcriptNotes: URL {
        self.transcripts.appendingPathComponent("notes", isDirectory: true)
    }

    var whisperModels: URL {
        self.appSupport.appendingPathComponent("Models", isDirectory: true)
    }

    var speakerModels: URL {
        self.appSupport.appendingPathComponent("SpeakerModels", isDirectory: true)
    }

    var meetingCaptureTemp: URL {
        self.appSupport.appendingPathComponent("MeetingCapture", isDirectory: true)
    }

    var historyFile: URL {
        self.stateDirectory.appendingPathComponent("history.json")
    }

    var progressFile: URL {
        self.stateDirectory.appendingPathComponent("progress.json")
    }

    func createRuntimeDirectories(fileManager: FileManager = .default) throws {
        for directory in [
            self.incoming,
            self.transcripts,
            self.archive,
            self.transcriptNotes,
            self.whisperModels,
            self.speakerModels,
            self.meetingCaptureTemp,
            self.stateDirectory,
        ] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    func availableURL(
        in directory: URL,
        preferredName: String,
        fileManager: FileManager = .default
    ) -> URL {
        let preferred = directory.appendingPathComponent(preferredName)
        guard fileManager.fileExists(atPath: preferred.path) else {
            return preferred
        }

        let source = URL(fileURLWithPath: preferredName)
        let stem = source.deletingPathExtension().lastPathComponent
        let pathExtension = source.pathExtension
        var index = 2

        while true {
            let suffix = pathExtension.isEmpty ? "" : ".\(pathExtension)"
            let candidate = directory.appendingPathComponent("\(stem)-\(index)\(suffix)")
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }
}
