import Foundation

enum TranscriptHistoryIndex {
    static func transcript(
        matchingBaseName baseName: String,
        paths: AppPaths = .live
    ) -> Transcript? {
        guard !baseName.isEmpty else { return nil }
        if let recent = self.transcripts(paths: paths).first(where: { transcript in
            self.baseName(ofTranscriptAt: transcript.transcriptPath) == baseName
        }) { return recent }
        guard baseName == (baseName as NSString).lastPathComponent else { return nil }
        let txt = paths.transcripts.appendingPathComponent("\(baseName).txt")
        let source = (try? TranscriptArtifacts.resolve(startingAt: txt))?.jsonURL ?? txt
        return TranscriptArchive.read(source, paths: paths)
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
