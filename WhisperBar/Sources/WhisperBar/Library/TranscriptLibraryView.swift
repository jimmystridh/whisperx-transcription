import AppKit
import SwiftUI

@MainActor
final class TranscriptLibrarySelection: ObservableObject {
    @Published var selectedID: String?
}

@MainActor
struct TranscriptLibraryView: View {
    @ObservedObject var historyStore: HistoryStore
    @ObservedObject var selection: TranscriptLibrarySelection

    @State private var searchQuery = ""
    @State private var filter: TranscriptLibraryFilter = .all
    @FocusState private var isSearchFocused: Bool

    private var filteredTranscripts: [Transcript] {
        TranscriptLibraryOrganizer.apply(
            self.historyStore.transcripts,
            query: self.searchQuery,
            filter: self.filter
        )
    }

    private var sections: [TranscriptLibrarySection] {
        TranscriptLibraryOrganizer.sections(from: self.filteredTranscripts)
    }

    private var selectedTranscript: Transcript? {
        guard let selectedID = self.selection.selectedID else { return nil }
        return self.historyStore.transcripts.first { $0.id == selectedID }
    }

    var body: some View {
        NavigationSplitView {
            self.sidebar
                .navigationSplitViewColumnWidth(min: 270, ideal: 310, max: 400)
        } detail: {
            if let transcript = self.selectedTranscript {
                TranscriptDetailView(transcript: transcript)
                    .id(transcript.id)
            } else {
                ContentUnavailableView(
                    "Select a Transcript",
                    systemImage: "text.quote",
                    description: Text("Choose a transcript to read it, edit the text, and keep notes.")
                )
            }
        }
        .frame(minWidth: 980, minHeight: 620)
        .background(
            Button("") { self.isSearchFocused = true }
                .keyboardShortcut("f", modifiers: [.command])
                .hidden()
        )
        .onAppear {
            if self.selection.selectedID == nil {
                self.selection.selectedID = self.filteredTranscripts.first?.id
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                self.searchField

                Picker("Filter", selection: self.$filter) {
                    ForEach(TranscriptLibraryFilter.allCases) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            if self.historyStore.transcripts.isEmpty {
                ContentUnavailableView(
                    "No Transcripts Yet",
                    systemImage: "waveform",
                    description: Text("Record a meeting or drop audio files into the incoming folder.")
                )
                .frame(maxHeight: .infinity)
            } else if self.filteredTranscripts.isEmpty {
                ContentUnavailableView.search(text: self.searchQuery)
                    .frame(maxHeight: .infinity)
            } else {
                List(selection: self.$selection.selectedID) {
                    ForEach(self.sections) { section in
                        Section(section.title) {
                            ForEach(section.transcripts) { transcript in
                                TranscriptLibraryRow(transcript: transcript)
                                    .tag(transcript.id)
                                    .contextMenu {
                                        self.contextMenu(for: transcript)
                                    }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }

            Divider()

            HStack {
                Text(TranscriptLibraryOrganizer.summary(of: self.filteredTranscripts))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSWorkspace.shared.open(self.historyStore.transcriptsFolder)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("Open the transcripts folder in Finder")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search titles, files, and notes", text: self.$searchQuery)
                .textFieldStyle(.plain)
                .focused(self.$isSearchFocused)
            if !self.searchQuery.isEmpty {
                Button {
                    self.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.1))
        )
    }

    @ViewBuilder
    private func contextMenu(for transcript: Transcript) -> some View {
        Button("Open Meeting Note") {
            TranscriptPreviewWindowManager.shared.open(transcript: transcript)
        }
        if transcript.speakerCount > 0 {
            Button("Review Speakers") {
                SpeakerReviewWindowManager.shared.open(transcript: transcript)
            }
        }
        Button("Show in Finder") {
            let url = URL(fileURLWithPath: transcript.transcriptPath)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}

@MainActor
private struct TranscriptLibraryRow: View {
    let transcript: Transcript

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(self.transcript.displayName)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if let date = self.transcript.completedDate {
                    Text(Self.relativeTime(from: date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                }
            }

            HStack(spacing: 5) {
                if !self.transcript.success {
                    Label("Failed", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .labelStyle(.titleAndIcon)
                } else if self.transcript.isDraft {
                    Label("Draft", systemImage: "bolt.fill")
                        .foregroundStyle(.orange)
                        .labelStyle(.titleAndIcon)
                } else {
                    Text(self.transcript.languageFlag)
                }

                Text(self.transcript.formattedDuration)

                if self.transcript.speakerCount > 0 {
                    Text("·")
                    Label("\(self.transcript.speakerCount)", systemImage: "person.2")
                        .labelStyle(.titleAndIcon)
                }

                if self.transcript.hasManualNotes {
                    Text("·")
                    Image(systemName: "note.text")
                        .help("Has meeting notes")
                }

                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private static func relativeTime(from date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
