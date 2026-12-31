import SwiftUI

struct TranscriptSource: Hashable {
    let transcriptID: String
    let seconds: Double
}

enum WorkspaceSection: String, CaseIterable {
    case inbox, processing, library, meetings, people, actions, diary, ask, settings

    var symbol: String {
        switch self {
        case .inbox: "tray"
        case .processing: "waveform.path"
        case .library: "books.vertical"
        case .meetings: "calendar"
        case .people: "person.2"
        case .actions: "checklist"
        case .diary: "book.closed"
        case .ask: "text.bubble"
        case .settings: "gearshape"
        }
    }
}

struct WorkspaceView: View {
    @ObservedObject var historyStore: HistoryStore
    @ObservedObject var selection: TranscriptLibrarySelection
    let settings: SettingsStore
    @State private var privacy = RecordingPrivacy.work
    @State private var failure: String?
    private let store = NativeTranscriptionStore.shared

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Label("WhisperBar", systemImage: "waveform").font(.headline).padding(.bottom, 14)
                ForEach(WorkspaceSection.allCases, id: \.self) { section in
                    if section == .settings { Spacer() }
                    Button {
                        selection.prep = nil
                        selection.section = section
                    } label: {
                        HStack {
                            Image(systemName: section.symbol).frame(width: 18)
                            Text(section.rawValue.capitalized)
                            Spacer()
                            if section == .inbox {
                                Text("\(historyStore.transcripts.count { $0.reviewReason != nil })").font(.caption)
                            }
                        }
                        .padding(8).contentShape(Rectangle())
                        .background(selection.section == section ? Color.accentColor.opacity(0.18) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain)
                }
            }.padding(14).frame(width: 158).background(.bar)
            Divider()
            VStack(spacing: 0) {
                if let failure { Text(failure).foregroundStyle(.red).padding(8) }
                switch selection.section {
                case .processing:
                    ProcessingDashboard(pipeline: store.pipeline, selection: selection)
                case .library, .inbox, .diary:
                    TranscriptLibraryView(historyStore: historyStore, selection: selection, pipeline: store.pipeline)
                        .id(selection.section)
                case .settings:
                    WorkspaceSettings(settings: settings, historyStore: historyStore, store: store, pipeline: store.pipeline)
                case .ask:
                    AskRecordingsView(transcripts: historyStore.transcripts, selection: selection)
                case .actions, .meetings, .people:
                    MemoryView(records: historyStore.meetingRecords, selection: selection, privacy: $privacy) { action in
                        do {
                            try action.setDone(!action.done)
                            failure = nil
                        } catch { failure = error.localizedDescription }
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onReceive(NotificationCenter.default.publisher(for: .transcriptNoteDidChange)) { _ in
            Task { await historyStore.refresh() }
        }
    }
}

struct CaptureReportBar: View {
    let report: CaptureReport
    let reference: TranscriptNoteReference
    let seek: (Double) -> Void
    @State private var failure: String?

    var body: some View {
        HStack {
            Menu {
                Text(report.retention.rawValue)
                if report.warnings.isEmpty { Text("No capture warnings") }
                ForEach(report.warnings, id: \.self) { Text($0) }
                if !report.warnings.isEmpty {
                    Button("Mark Reviewed") {
                        do { try TranscriptNoteRepository().update(reference) { $0.reviewedCapture = true } }
                        catch { failure = error.localizedDescription }
                    }
                }
                if !report.tracks.isEmpty {
                    Button("Show Separate Tracks in Finder") { NSWorkspace.shared.activateFileViewerSelecting(report.tracks) }
                }
            } label: {
                Label(report.warnings.isEmpty ? "Capture report" : "\(report.warnings.count) capture warnings",
                      systemImage: report.warnings.isEmpty ? "waveform" : "exclamationmark.triangle")
            }.fixedSize()
            if let failure { Text(failure).foregroundStyle(.red) }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(report.bookmarks.indices, id: \.self) { index in
                        let time = report.bookmarks[index]
                        Button { seek(time) } label: {
                            Label(Duration.seconds(time).formatted(.time(pattern: .minuteSecond)), systemImage: "bookmark")
                        }
                    }
                }
            }
        }.controlSize(.small).padding(.horizontal, 18).padding(.bottom, 8)
    }
}
