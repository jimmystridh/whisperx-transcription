import Darwin
import Foundation

@MainActor
final class NativeFileWatcher: ObservableObject {
    @Published var isWatching = false
    @Published var lastError: String?

    private struct FileSnapshot {
        let size: Int64
        let modificationDate: Date
        let unchangedSince: Date
    }

    private var source: DispatchSourceFileSystemObject?
    private var directoryFileDescriptor: Int32 = -1
    private var pendingPaths = Set<String>()
    private var snapshots: [String: FileSnapshot] = [:]
    private var failedSnapshots: [String: FileSnapshot] = [:]
    private var debounceTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?

    private let watchDirectory: URL
    private let debounceInterval: TimeInterval
    private let stableInterval: TimeInterval
    private let onNewFile: (URL) -> Void

    private static let supportedExtensions = Set([
        "aac", "flac", "m4a", "mov", "mp3", "mp4", "ogg", "wav", "webm",
    ])

    init(
        directory: URL,
        debounceInterval: TimeInterval = 0.5,
        stableInterval: TimeInterval = 2,
        onNewFile: @escaping (URL) -> Void
    ) {
        self.watchDirectory = directory
        self.debounceInterval = debounceInterval
        self.stableInterval = stableInterval
        self.onNewFile = onNewFile
    }

    func startWatching() throws {
        guard !self.isWatching else { return }

        try FileManager.default.createDirectory(at: self.watchDirectory, withIntermediateDirectories: true)
        let fileDescriptor = open(self.watchDirectory.path, O_EVTONLY)
        guard fileDescriptor >= 0 else {
            throw FileWatcherError.cannotOpenDirectory
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileDescriptor,
            eventMask: [.write, .rename, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.scheduleScan()
        }
        source.setCancelHandler {
            close(fileDescriptor)
        }
        source.resume()

        self.directoryFileDescriptor = fileDescriptor
        self.source = source
        self.isWatching = true
        self.lastError = nil
        self.scanDirectory()
        self.startPeriodicScan()
    }

    func stopWatching() {
        self.debounceTask?.cancel()
        self.scanTask?.cancel()
        self.debounceTask = nil
        self.scanTask = nil
        self.source?.cancel()
        self.source = nil
        self.directoryFileDescriptor = -1
        self.isWatching = false
    }

    func markAsProcessed(_ url: URL) {
        let path = url.standardizedFileURL.path
        self.pendingPaths.remove(path)
        self.snapshots.removeValue(forKey: path)
        self.failedSnapshots.removeValue(forKey: path)
    }

    func markAsFailed(_ url: URL) {
        let path = url.standardizedFileURL.path
        self.pendingPaths.remove(path)
        self.snapshots.removeValue(forKey: path)

        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize,
              let modificationDate = values.contentModificationDate
        else {
            return
        }
        self.failedSnapshots[path] = FileSnapshot(
            size: Int64(size),
            modificationDate: modificationDate,
            unchangedSince: Date()
        )
    }

    func fileCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(
            at: self.watchDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).filter(Self.isAudioFile).count) ?? 0
    }

    private func scheduleScan() {
        self.debounceTask?.cancel()
        self.debounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(self.debounceInterval))
            guard !Task.isCancelled else { return }
            self.scanDirectory()
        }
    }

    private func startPeriodicScan() {
        self.scanTask?.cancel()
        self.scanTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self.scanDirectory()
            }
        }
    }

    private func scanDirectory() {
        do {
            let contents = try FileManager.default.contentsOfDirectory(
                at: self.watchDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
            let audioFiles = contents.filter(Self.isAudioFile)
            let existingPaths = Set(audioFiles.map { $0.standardizedFileURL.path })
            self.snapshots = self.snapshots.filter { existingPaths.contains($0.key) }
            self.failedSnapshots = self.failedSnapshots.filter { existingPaths.contains($0.key) }

            for file in audioFiles {
                self.evaluate(file)
            }
            self.lastError = nil
        } catch {
            self.lastError = "Failed to scan incoming folder: \(error.localizedDescription)"
        }
    }

    private func evaluate(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !self.pendingPaths.contains(path),
              let values = try? url.resourceValues(forKeys: [
                  .isRegularFileKey,
                  .fileSizeKey,
                  .contentModificationDateKey,
              ]),
              values.isRegularFile == true,
              let size = values.fileSize,
              size > 0,
              let modificationDate = values.contentModificationDate
        else {
            return
        }

        if let failed = self.failedSnapshots[path] {
            if failed.size == Int64(size), failed.modificationDate == modificationDate {
                return
            }
            self.failedSnapshots.removeValue(forKey: path)
        }

        let now = Date()
        if let previous = self.snapshots[path],
           previous.size == Int64(size),
           previous.modificationDate == modificationDate
        {
            if now.timeIntervalSince(previous.unchangedSince) >= self.stableInterval {
                self.pendingPaths.insert(path)
                self.snapshots.removeValue(forKey: path)
                self.onNewFile(url)
            }
            return
        }

        self.snapshots[path] = FileSnapshot(
            size: Int64(size),
            modificationDate: modificationDate,
            unchangedSince: now
        )
    }

    private static func isAudioFile(_ url: URL) -> Bool {
        self.supportedExtensions.contains(url.pathExtension.lowercased())
    }

    deinit {
        self.source?.cancel()
        self.debounceTask?.cancel()
        self.scanTask?.cancel()
    }
}

enum FileWatcherError: LocalizedError {
    case cannotOpenDirectory

    var errorDescription: String? {
        switch self {
        case .cannotOpenDirectory:
            "Cannot open the incoming directory for watching."
        }
    }
}
