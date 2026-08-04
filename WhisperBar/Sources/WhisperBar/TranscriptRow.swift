import AppKit
import SwiftUI

@MainActor
struct TranscriptRow: View {
    let transcript: Transcript
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            if self.transcript.isDraft {
                Image(systemName: "bolt.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
            } else if self.transcript.success {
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

                if self.transcript.customTitle != nil,
                   self.transcript.displayName != self.transcript.sourceDisplayName
                {
                    Text(self.transcript.sourceDisplayName)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack(spacing: 4) {
                    if self.transcript.isDraft {
                        Text("DRAFT")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                    }

                    Text(self.transcript.formattedDuration)

                    if self.transcript.speakerCount > 0 {
                        Text("•")
                        Text("\(self.transcript.speakerCount) speaker\(self.transcript.speakerCount == 1 ? "" : "s")")
                    }

                    if self.transcript.hasManualNotes {
                        Text("•")
                        Label("notes", systemImage: "note.text")
                            .labelStyle(.titleAndIcon)
                    }

                    if let date = self.transcript.completedDate {
                        Text("•")
                        Text(self.relativeTime(from: date))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let error = self.transcript.error {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(self.transcript.success ? .orange : .red)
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
                    self.openMeetingNote()
                } label: {
                    Image(systemName: "note.text")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Open this meeting note in the Transcript Library")

                if self.transcript.speakerCount > 0 {
                    Button {
                        SpeakerReviewWindowManager.shared.open(transcript: self.transcript)
                    } label: {
                        Image(systemName: "person.crop.circle.badge.questionmark")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Review and name speakers")
                }

                Button {
                    self.openInExternalEditor()
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Open transcript in the default app")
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
                self.openMeetingNote()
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
                .appendingPathComponent("\(self.transcript.sourceDisplayName).txt")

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

    private func openMeetingNote() {
        TranscriptLibraryWindowManager.shared.open(selecting: self.transcript)
    }

    private func openInExternalEditor() {
        let path = URL(fileURLWithPath: self.transcript.transcriptPath)
        var targetPath = path

        if !FileManager.default.fileExists(atPath: targetPath.path) {
            let txtPath = AppPaths.live.transcripts
                .appendingPathComponent("\(self.transcript.sourceDisplayName).txt")
            if FileManager.default.fileExists(atPath: txtPath.path) {
                targetPath = txtPath
            } else {
                return
            }
        }

        NSWorkspace.shared.open(targetPath)
    }
}
