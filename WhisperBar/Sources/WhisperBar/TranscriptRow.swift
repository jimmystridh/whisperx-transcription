import AppKit
import SwiftUI

@MainActor
struct TranscriptRow: View {
    let transcript: Transcript
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            if self.transcript.success {
                Text(self.transcript.languageFlag)
                    .font(.caption)
            } else {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(self.transcript.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .fontWeight(self.isHovered ? .medium : .regular)

                HStack(spacing: 4) {
                    Text(self.transcript.formattedDuration)

                    if self.transcript.speakerCount > 0 {
                        Text("•")
                        Text("\(self.transcript.speakerCount) speaker\(self.transcript.speakerCount == 1 ? "" : "s")")
                    }

                    if let date = self.transcript.completedDate {
                        Text("•")
                        Text(self.relativeTime(from: date))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if !self.transcript.success, let error = self.transcript.error {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }

            Spacer()

            if self.isHovered, self.transcript.success {
                Button {
                    self.copyTranscript()
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Copy transcript to clipboard")

                Button {
                    self.openInEditor()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Open in editor")
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background(self.isHovered ? Color.primary.opacity(0.05) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onHover { self.isHovered = $0 }
        .onTapGesture {
            if self.transcript.success {
                self.openInEditor()
            }
        }
    }

    private func relativeTime(from date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private func copyTranscript() {
        let path = URL(fileURLWithPath: self.transcript.transcriptPath)

        guard FileManager.default.fileExists(atPath: path.path) else {
            let txtPath = AppPaths.live.transcripts
                .appendingPathComponent("\(self.transcript.displayName).txt")

            if FileManager.default.fileExists(atPath: txtPath.path),
               let content = try? String(contentsOf: txtPath, encoding: .utf8)
            {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(content, forType: .string)
            }
            return
        }

        if let content = try? String(contentsOf: path, encoding: .utf8) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(content, forType: .string)
        }
    }

    private func openInEditor() {
        let path = URL(fileURLWithPath: self.transcript.transcriptPath)
        var targetPath = path

        if !FileManager.default.fileExists(atPath: targetPath.path) {
            let txtPath = AppPaths.live.transcripts
                .appendingPathComponent("\(self.transcript.displayName).txt")
            if FileManager.default.fileExists(atPath: txtPath.path) {
                targetPath = txtPath
            } else {
                return
            }
        }

        NSWorkspace.shared.open(targetPath)
    }
}
