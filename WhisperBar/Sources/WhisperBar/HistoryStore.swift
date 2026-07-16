import Foundation

@MainActor
final class HistoryStore: ObservableObject {
    @Published var transcripts: [Transcript] = []
    @Published var isLoading = false
    @Published var error: String?

    let transcriptsFolder: URL
    let incomingFolder: URL

    private let historyFile: URL
    private var pollingTask: Task<Void, Never>?

    init(paths: AppPaths = .live) {
        self.transcriptsFolder = paths.transcripts
        self.incomingFolder = paths.incoming
        self.historyFile = paths.historyFile

        Task { await self.loadHistory() }
        self.pollingTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                await self.loadHistory()
            }
        }
    }

    func loadHistory() async {
        guard FileManager.default.fileExists(atPath: self.historyFile.path) else {
            self.transcripts = []
            self.error = nil
            return
        }

        do {
            let data = try Data(contentsOf: self.historyFile)
            let decoded = try JSONDecoder().decode([String: [Transcript]].self, from: data)
            self.transcripts = (decoded["transcripts"] ?? [])
                .sorted { ($0.completedDate ?? .distantPast) > ($1.completedDate ?? .distantPast) }
            self.error = nil
        } catch {
            self.error = "Could not read transcript history: \(error.localizedDescription)"
        }
    }

    func refresh() async {
        self.isLoading = true
        await self.loadHistory()
        self.isLoading = false
    }

    deinit {
        self.pollingTask?.cancel()
    }
}
