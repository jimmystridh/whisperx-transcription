import Foundation

@MainActor
final class HistoryStore: ObservableObject {
    @Published var transcripts: [Transcript] = []
    @Published private(set) var meetingRecords: [MeetingRecord] = []
    @Published var isLoading = false
    @Published var error: String?

    let transcriptsFolder: URL
    let incomingFolder: URL

    private let historyFile: URL
    private let archive: TranscriptArchive?
    private let noteRepository: TranscriptNoteRepository
    private var pollingTask: Task<Void, Never>?

    init(paths: AppPaths = .live, includeArchive: Bool = false) {
        self.archive = includeArchive ? TranscriptArchive(paths: paths) : nil
        self.transcriptsFolder = paths.transcripts
        self.incomingFolder = paths.incoming
        self.historyFile = paths.historyFile
        self.noteRepository = TranscriptNoteRepository(paths: paths)

        Task { await self.loadHistory() }
        self.pollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled else { return }
                await self.loadHistory()
            }
        }
    }

    func loadHistory(force: Bool = false) async {
        var recent: [Transcript] = []
        do {
            if FileManager.default.fileExists(atPath: historyFile.path) {
                let data = try Data(contentsOf: historyFile)
                recent = try JSONDecoder().decode([String: [Transcript]].self, from: data)["transcripts"] ?? []
            }
            self.error = nil
        } catch {
            self.error = "Could not read transcript history: \(error.localizedDescription)"
        }
        if let archive {
            if let entries = await archive.load(recent: recent, force: force) {
                self.transcripts = entries
                self.meetingRecords = await archive.meetingRecords(for: entries)
            }
        } else if self.error == nil {
            self.transcripts = recent.map(self.addingNoteMetadata)
                .sorted { ($0.completedDate ?? .distantPast) > ($1.completedDate ?? .distantPast) }
        }
    }

    func refresh() async {
        self.isLoading = true
        await self.loadHistory(force: true)
        self.isLoading = false
    }

    deinit {
        self.pollingTask?.cancel()
    }

    private func addingNoteMetadata(to transcript: Transcript) -> Transcript {
        let baseName = URL(fileURLWithPath: transcript.transcriptPath)
            .deletingPathExtension()
            .lastPathComponent
        guard !baseName.isEmpty,
              let note = self.noteRepository.loadIfExists(baseName: baseName)
        else {
            return transcript
        }
        return transcript.applying(
            note: note,
            markdownURL: self.noteRepository.markdownURL(baseName: baseName)
        )
    }
}
