import Foundation

enum TranscriptHistoryIndex {
    static func transcript(
        matchingBaseName baseName: String,
        paths: AppPaths = .live
    ) -> Transcript? {
        guard !baseName.isEmpty else { return nil }
        return self.transcripts(paths: paths).first { transcript in
            self.baseName(ofTranscriptAt: transcript.transcriptPath) == baseName
        }
    }

    static func transcript(matching fileURL: URL, paths: AppPaths = .live) -> Transcript? {
        self.transcript(
            matchingBaseName: fileURL.deletingPathExtension().lastPathComponent,
            paths: paths
        )
    }

    static func baseName(ofTranscriptAt path: String) -> String {
        URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    private static func transcripts(paths: AppPaths) -> [Transcript] {
        guard let data = try? Data(contentsOf: paths.historyFile),
              let history = try? JSONDecoder().decode([String: [Transcript]].self, from: data)
        else {
            return []
        }
        return history["transcripts"] ?? []
    }
}
