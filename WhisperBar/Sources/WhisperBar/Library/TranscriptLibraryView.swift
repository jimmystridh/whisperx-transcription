import AppKit
import SwiftUI

@MainActor
final class TranscriptLibrarySelection: ObservableObject {
    @Published var selectedID: String?
    @Published var section = WorkspaceSection.inbox
    @Published var prep: UpcomingCalendarEvent?
    @Published var source: TranscriptSource?
    @Published private(set) var focusRequests = 0

    func focus(transcriptID: String, at time: Double? = nil) {
        section = .library
        source = time.map { TranscriptSource(transcriptID: transcriptID, seconds: $0) }
        self.selectedID = transcriptID
        self.focusRequests += 1
    }
}

@MainActor
struct TranscriptLibraryView: View {
    @ObservedObject var historyStore: HistoryStore
    @ObservedObject var selection: TranscriptLibrarySelection
    @ObservedObject var pipeline: TranscriptionPipeline

    @State private var searchQuery = ""
    @State private var filter: TranscriptLibraryFilter = .all
    @State private var privacy: RecordingPrivacy?
    @State private var kind: RecordingKind?
    @State private var language: String?
    @State private var days = 0
    @State private var transcriptToReprocess: Transcript?
    @FocusState private var isSearchFocused: Bool

    private var filteredTranscripts: [Transcript] {
        TranscriptLibraryOrganizer.apply(
            self.scopedTranscripts,
            query: self.searchQuery,
            filter: self.filter, privacy: privacy, kind: kind, language: language,
            since: days == 0 ? nil : Calendar.current.date(byAdding: .day, value: -days, to: .now)
        )
    }

    private var selectedTranscript: Transcript? {
        guard let selectedID = self.selection.selectedID else { return nil }
        return scopedTranscripts.first { $0.id == selectedID }
    }

    private var scopedTranscripts: [Transcript] {
        switch selection.section {
        case .diary: historyStore.transcripts.filter { $0.recordingClassification?.kind == .diary }
        case .inbox: historyStore.transcripts.filter { $0.reviewReason != nil }
        default: historyStore.transcripts
        }
    }

    var body: some View {
        NavigationSplitView {
            self.sidebar
                .navigationSplitViewColumnWidth(min: 270, ideal: 310, max: 400)
        } detail: {
            if let transcript = self.selectedTranscript {
                TranscriptDetailView(
                    transcript: transcript,
                    source: selection.source?.transcriptID == transcript.id ? selection.source : nil,
                    onReprocess: { self.transcriptToReprocess = $0 }
                )
                .id(self.detailIdentity(for: transcript))
            } else {
                ContentUnavailableView(
                    "Select a Transcript",
                    systemImage: "text.quote",
                    description: Text("Choose a transcript to read it, edit the text, and keep notes.")
                )
            }
        }
        .frame(minWidth: 920, minHeight: 620)
        .background(
            Button("") { self.isSearchFocused = true }
                .keyboardShortcut("f", modifiers: [.command])
                .hidden()
        )
        .onChange(of: selection.section, initial: true) {
            if selectedTranscript == nil, !scopedTranscripts.isEmpty,
               selection.section != .library || selection.selectedID == nil {
                self.selection.selectedID = self.filteredTranscripts.first?.id
            }
        }
        .onChange(of: selection.selectedID) {
            if selection.source?.transcriptID != selection.selectedID { selection.source = nil }
        }
        .onChange(of: self.selection.focusRequests) {
            self.searchQuery = ""
            resetFilters()
        }
        .onChange(of: scopedTranscripts.map(\.id)) {
            if selectedTranscript == nil, selection.section != .library || selection.selectedID == nil {
                selection.selectedID = filteredTranscripts.first?.id
            }
        }
        .sheet(item: self.$transcriptToReprocess) { transcript in
            TranscriptReprocessingView(
                transcript: transcript,
                defaultModel: self.defaultModel(for: transcript),
                defaultLanguage: self.defaultLanguage(for: transcript)
            ) { model, language in
                try self.pipeline.reprocess(
                    transcript,
                    model: model,
                    language: language
                )
            }
        }
    }

    private var sidebar: some View {
        let filtered = filteredTranscripts
        return VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack {
                    self.searchField
                    Menu {
                        Picker("Privacy", selection: $privacy) {
                            Text("All labels").tag(nil as RecordingPrivacy?)
                            ForEach(RecordingPrivacy.allCases) { Text($0.displayName).tag(Optional($0)) }
                        }
                        Picker("Type", selection: $kind) {
                            Text("All types").tag(nil as RecordingKind?)
                            ForEach(RecordingKind.allCases) { Text($0.displayName).tag(Optional($0)) }
                        }
                        Picker("Language", selection: $language) {
                            Text("All languages").tag(nil as String?)
                            ForEach(Set(historyStore.transcripts.map(\.language)).sorted(), id: \.self) {
                                Text($0.isEmpty ? "Unknown" : $0.uppercased()).tag(Optional($0))
                            }
                        }
                        Picker("Recorded", selection: $days) {
                            Text("Any time").tag(0)
                            ForEach([7, 30, 90, 365], id: \.self) { Text("Last \($0) days").tag($0) }
                        }
                        Divider()
                        Button("Clear Filters", action: resetFilters)
                    } label: { Label("Filters", systemImage: "line.3.horizontal.decrease.circle") }
                    .labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
                }
                if !filterSummary.isEmpty {
                    HStack {
                        Text(filterSummary).font(.caption).lineLimit(2)
                        Spacer()
                        Button("Clear", action: resetFilters).controlSize(.small)
                    }
                }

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

            if scopedTranscripts.isEmpty && selection.section == .inbox {
                ContentUnavailableView("Inbox Clear", systemImage: "checkmark.circle",
                                       description: Text("No recordings need attention."))
                    .frame(maxHeight: .infinity)
            } else if scopedTranscripts.isEmpty {
                ContentUnavailableView(
                    "No Transcripts Yet",
                    systemImage: "waveform",
                    description: Text("Record a meeting or drop audio files into the incoming folder.")
                )
                .frame(maxHeight: .infinity)
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: self.searchQuery)
                    .frame(maxHeight: .infinity)
            } else {
                List(selection: self.$selection.selectedID) {
                    ForEach(TranscriptLibraryOrganizer.sections(from: filtered)) { section in
                        Section(section.title) {
                            ForEach(section.transcripts) { transcript in
                                VStack(alignment: .leading, spacing: 4) {
                                    TranscriptLibraryRow(transcript: transcript)
                                    if selection.section == .inbox, let reason = transcript.reviewReason {
                                        Text(reason).foregroundStyle(.orange).font(.caption).lineLimit(2)
                                    }
                                }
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
                Text(TranscriptLibraryOrganizer.summary(of: filtered))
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

    private var filterSummary: String {
        [privacy?.displayName, kind?.displayName, language?.uppercased(), days > 0 ? "\(days) days" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func resetFilters() {
        filter = .all
        privacy = nil
        kind = nil
        language = nil
        days = 0
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search transcripts and notes", text: self.$searchQuery)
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
            self.selection.selectedID = transcript.id
        }
        Button("Reprocess…") {
            self.transcriptToReprocess = transcript
        }
        if transcript.speakerCount > 0 {
            Button("Review Speakers") {
                SpeakerReviewWindowManager.shared.open(transcript: transcript)
            }
        }
        Divider()
        Button("Show Transcript in Finder") {
            let url = URL(fileURLWithPath: transcript.transcriptPath)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        if let notesPath = transcript.notesMarkdownPath {
            Button("Show Meeting Note in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: notesPath)])
            }
        }
    }

    private func defaultModel(for transcript: Transcript) -> WhisperModel {
        let previousModel = transcript.modelName.flatMap(WhisperModel.init(rawValue:))
        if let previousModel, previousModel.isKBWhisper {
            return previousModel
        }

        if self.pipeline.settings.automaticModelSelection,
           transcript.language.lowercased() == TranscriptionLanguage.swedish.rawValue
        {
            return TranscriptionModelSelection.defaultSwedishModel
        }

        return previousModel
            ?? WhisperModel(rawValue: self.pipeline.settings.modelName)
            ?? .largeV3Turbo
    }

    private func defaultLanguage(for transcript: Transcript) -> TranscriptionLanguage {
        TranscriptionLanguage(rawValue: transcript.language)
            ?? self.pipeline.settings.language
    }

    private func detailIdentity(for transcript: Transcript) -> String {
        [
            transcript.id,
            transcript.completedAt,
            transcript.language,
            transcript.modelName ?? "",
        ].joined(separator: "|")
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
                if transcript.localOnly { Image(systemName: "lock.fill").help("Local only") }
                if let label = transcript.recordingClassification {
                    Text("\(label.privacy.displayName) · \(label.kind.displayName)").lineLimit(1)
                }

                if self.transcript.speakerCount > 0 {
                    Text("·")
                    Label("\(self.transcript.speakerCount)", systemImage: "person.2")
                        .labelStyle(.titleAndIcon)
                }

                if self.transcript.hasMeetingNotes {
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
