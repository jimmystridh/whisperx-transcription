import Foundation

@MainActor
final class NativeFileWatcher: ObservableObject {
    @Published var isWatching: Bool = false
    @Published var lastError: String?

    private var source: DispatchSourceFileSystemObject?
    private var directoryFileDescriptor: Int32 = -1
    private var pendingFiles: Set<String> = []
    private var debounceTask: Task<Void, Never>?

    private let watchDirectory: URL
    private let debounceInterval: TimeInterval
    private let onNewFile: (URL) -> Void

    private static let supportedExtensions = Set(["m4a", "mp4", "mov", "wav", "mp3", "flac", "ogg", "webm", "aac"])

    init(
        directory: URL,
        debounceInterval: TimeInterval = 1.0,
        onNewFile: @escaping (URL) -> Void
    ) {
        self.watchDirectory = directory
        self.debounceInterval = debounceInterval
        self.onNewFile = onNewFile
    }

    func startWatching() throws {
        guard !self.isWatching else { return }

        print("[FileWatcher] Starting to watch: \(self.watchDirectory.path)")
        try FileManager.default.createDirectory(at: self.watchDirectory, withIntermediateDirectories: true)

        self.directoryFileDescriptor = open(self.watchDirectory.path, O_EVTONLY)
        guard self.directoryFileDescriptor >= 0 else {
            throw FileWatcherError.cannotOpenDirectory
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: self.directoryFileDescriptor,
            eventMask: [.write, .rename],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleDirectoryChange()
            }
        }

        source.setCancelHandler { [weak self] in
            if let fd = self?.directoryFileDescriptor, fd >= 0 {
                close(fd)
            }
        }

        source.resume()
        self.source = source
        self.isWatching = true

        self.scanExistingFiles()
    }

    func stopWatching() {
        self.source?.cancel()
        self.source = nil
        self.isWatching = false
        self.debounceTask?.cancel()
        self.debounceTask = nil
    }

    private func handleDirectoryChange() {
        self.debounceTask?.cancel()
        self.debounceTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(self.debounceInterval))
            guard !Task.isCancelled else { return }
            self.scanForNewFiles()
        }
    }

    private func scanExistingFiles() {
        do {
            let contents = try FileManager.default.contentsOfDirectory(
                at: self.watchDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .creationDateKey],
                options: [.skipsHiddenFiles]
            )

            let audioFiles = contents.filter { Self.isAudioFile($0) }

            print("[FileWatcher] Found \(audioFiles.count) audio files on startup")
            for file in audioFiles {
                if !self.pendingFiles.contains(file.lastPathComponent) {
                    print("[FileWatcher] Enqueuing: \(file.lastPathComponent)")
                    self.pendingFiles.insert(file.lastPathComponent)
                    self.onNewFile(file)
                }
            }
        } catch {
            self.lastError = "Failed to scan directory: \(error.localizedDescription)"
            print("[FileWatcher] Error: \(error.localizedDescription)")
        }
    }

    private func scanForNewFiles() {
        do {
            let contents = try FileManager.default.contentsOfDirectory(
                at: self.watchDirectory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )

            let audioFiles = contents.filter { Self.isAudioFile($0) }

            for file in audioFiles {
                let filename = file.lastPathComponent
                if !self.pendingFiles.contains(filename) {
                    if self.isFileComplete(file) {
                        self.pendingFiles.insert(filename)
                        self.onNewFile(file)
                    }
                }
            }
        } catch {
            self.lastError = "Failed to scan for new files: \(error.localizedDescription)"
        }
    }

    private func isFileComplete(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? Int64
        else {
            return false
        }

        if size == 0 {
            return false
        }

        if let modDate = attributes[.modificationDate] as? Date {
            let elapsed = Date().timeIntervalSince(modDate)
            if elapsed < 1.0 {
                return false
            }
        }

        return true
    }

    func markAsProcessed(_ url: URL) {
        self.pendingFiles.remove(url.lastPathComponent)
    }

    func fileCount() -> Int {
        do {
            let contents = try FileManager.default.contentsOfDirectory(
                at: self.watchDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            return contents.filter { Self.isAudioFile($0) }.count
        } catch {
            return 0
        }
    }

    private static func isAudioFile(_ url: URL) -> Bool {
        self.supportedExtensions.contains(url.pathExtension.lowercased())
    }

    deinit {
        self.source?.cancel()
        if self.directoryFileDescriptor >= 0 {
            close(self.directoryFileDescriptor)
        }
    }
}

enum FileWatcherError: LocalizedError {
    case cannotOpenDirectory
    case watchFailed(String)

    var errorDescription: String? {
        switch self {
        case .cannotOpenDirectory:
            "Cannot open directory for watching."
        case let .watchFailed(reason):
            "File watching failed: \(reason)"
        }
    }
}
