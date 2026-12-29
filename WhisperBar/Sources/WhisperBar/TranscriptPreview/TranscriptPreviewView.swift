import AppKit
import SwiftUI

@MainActor
struct TranscriptPreviewView: View {
    @ObservedObject var store: TranscriptPreviewStore
    @State private var searchQuery = ""
    @State private var isGoogleDocsExportPresented = false
    @AppStorage(TranscriptMarkdownOptions.includeTimestampsKey)
    private var markdownIncludesTimestamps = false
    @AppStorage(TranscriptMarkdownOptions.includeSpeakersKey)
    private var markdownIncludesSpeakers = true

    private var excerpts: [TranscriptPreviewExcerpt] {
        self.store.excerpts(matching: self.searchQuery)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            self.header
            Divider()
            HSplitView {
                self.notesPane
                    .frame(minWidth: 300, idealWidth: 360, maxWidth: 480)
                self.transcriptPane
                    .frame(minWidth: 520, maxWidth: .infinity)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .background(Color(nsColor: .windowBackgroundColor))
        .onDisappear {
            self.store.saveNoteNow()
        }
        .sheet(isPresented: self.$isGoogleDocsExportPresented) {
            GoogleDocsExportView(source: self.store.googleDocsExportSource)
        }
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    ForEach(MeetingNotesLanguage.allCases) { language in
                        Button("Generate in \(language.displayName)") {
                            self.store.generateMeetingNotes(language: language)
                        }
                    }
                } label: {
                    if self.store.isGeneratingMeetingNotes {
                        Label("Generating Notes…", systemImage: "sparkles")
                    } else {
                        Label(
                            self.store.generatedMeetingNotes.isEmpty
                                ? "Generate Notes"
                                : "Regenerate Notes",
                            systemImage: "sparkles"
                        )
                    }
                } primaryAction: {
                    self.store.generateMeetingNotes(
                        language: self.store.defaultMeetingNotesLanguage
                    )
                }
                .disabled(
                    !self.store.canGenerateMeetingNotes
                        || self.store.isGeneratingMeetingNotes
                )

                Button {
                    self.store.saveNoteNow()
                    self.isGoogleDocsExportPresented = true
                } label: {
                    Label("Google Docs…", systemImage: "doc.badge.plus")
                }
                .disabled(self.store.localOnly || self.store.generatedMeetingNotes.isEmpty)
                .help("Create and optionally share a Google Docs version of the generated notes")

                Menu {
                    Toggle("Include Timestamps", isOn: self.$markdownIncludesTimestamps)
                    Toggle("Include Speaker Names", isOn: self.$markdownIncludesSpeakers)
                } label: {
                    Label("Copy Meeting Note", systemImage: "doc.on.doc")
                } primaryAction: {
                    self.copyMeetingNote()
                }

                Button {
                    self.store.saveNoteNow()
                } label: {
                    Label("Save", systemImage: "square.and.arrow.down")
                }
                .keyboardShortcut("s", modifiers: [.command])

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([self.store.noteMarkdownURL])
                } label: {
                    Label("Show Note in Finder", systemImage: "folder")
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    TextField(
                        "Meeting title",
                        text: Binding(
                            get: { self.store.title },
                            set: { self.store.setTitle($0) }
                        )
                    )
                        .textFieldStyle(.plain)
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                    Text(self.headerSummary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(self.phaseLabel)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(self.phaseColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(self.phaseColor.opacity(0.12))
                    )
            }

            if !self.store.hasTranscript {
                Label(
                    "Take notes now. The live transcript will appear here as the meeting continues.",
                    systemImage: "note.text"
                )
                .font(.callout)
                .foregroundStyle(.blue)
            } else if self.store.isDraft {
                Label(
                    "This transcript is updating during the meeting. Your title and notes are stored separately and will not be overwritten.",
                    systemImage: "bolt.fill"
                )
                .font(.callout)
                .foregroundStyle(.orange)
            } else {
                Label("The fast draft has been replaced by the final transcript.", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
            }

            if let context = self.store.calendarContext {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 12) {
                        Label(
                            context.startDate.formatted(date: .abbreviated, time: .shortened),
                            systemImage: "calendar"
                        )
                        Label(context.calendarName, systemImage: "calendar.badge.checkmark")
                        if let meetingURL = context.meetingURL {
                            Link(destination: meetingURL) {
                                Label("Join link", systemImage: "video")
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    let invitees = context.participants.filter { !$0.isCurrentUser }
                    if context.organizer != nil || !invitees.isEmpty {
                        Text(self.participantSummary(context: context, invitees: invitees))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.blue.opacity(0.08))
                )
            }

            if let error = self.store.meetingNotesGenerationError
                ?? self.store.refreshError
                ?? self.store.noteSaveError
            {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(22)
    }

    private var notesPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Generated Meeting Notes", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                if let language = self.store.generatedMeetingNotesLanguage {
                    Text(language.localizedDisplayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if store.localOnly {
                Label("Local only · write your own notes below", systemImage: "lock")
                    .foregroundStyle(.secondary)
            } else if self.store.isGeneratingMeetingNotes {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Codex is turning the transcript into structured notes…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 150)
            } else if self.store.generatedMeetingNotes.isEmpty {
                ContentUnavailableView {
                    Label("No Generated Notes", systemImage: "sparkles")
                } description: {
                    Text(
                        self.store.isDraft
                            ? "Notes can be generated after the final transcript is ready."
                            : "Generate notes in the transcript language, or choose Swedish or English."
                    )
                }
                .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                ScrollView {
                    MeetingNotesMarkdownView(markdown: self.store.generatedMeetingNotes)
                        .padding(.vertical, 4)
                }
                .frame(minHeight: 150)
            }

            if let export = self.store.latestGoogleDocsExport {
                Link(destination: export.documentURL) {
                    Label("Open Google Docs version", systemImage: "arrow.up.right.square")
                }
                .font(.caption)
            }

            Divider()

            HStack {
                Label("My Notes", systemImage: "square.and.pencil")
                    .font(.headline)
                Spacer()
                Text(self.noteSaveStatus)
                    .font(.caption)
                    .foregroundStyle(self.store.noteSaveError == nil ? Color.secondary : Color.orange)
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: Binding(
                    get: { self.store.notes },
                    set: { self.store.setNotes($0) }
                ))
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(7)

                if self.store.notes.isEmpty {
                    Text("Decisions, questions, action items, links…")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 15)
                        .allowsHitTesting(false)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.primary.opacity(0.1))
            )
            .frame(minHeight: 130)

            Text("Saved as Markdown beside your transcripts")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(18)
    }

    private var transcriptPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            self.searchBar

            if !self.store.hasTranscript {
                ContentUnavailableView(
                    "Listening for speech",
                    systemImage: "waveform",
                    description: Text("Keep writing notes. The first live transcript excerpts will appear automatically.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if self.excerpts.isEmpty {
                ContentUnavailableView.search(text: self.searchQuery)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(self.excerpts) { excerpt in
                            TranscriptPreviewExcerptRow(excerpt: excerpt)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 22)
                }
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search this transcript…", text: self.$searchQuery)
                .textFieldStyle(.plain)
            if !self.searchQuery.isEmpty {
                Button {
                    self.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            Text("\(self.excerpts.count) shown")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.1))
        )
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private var headerSummary: String {
        guard self.store.hasTranscript else { return "Meeting note · waiting for live transcript" }
        var summary = "\(self.store.snapshot.excerpts.count) excerpts · \(self.store.modelDisplayName)"
        if let count = self.store.calendarContext?.inviteeCount, count > 0 {
            summary += " · \(count) invitee\(count == 1 ? "" : "s")"
        }
        return summary
    }

    private var phaseLabel: String {
        guard self.store.hasTranscript else { return "LIVE NOTE" }
        return self.store.isDraft ? "LIVE DRAFT" : "FINAL"
    }

    private var phaseColor: Color {
        guard self.store.hasTranscript else { return .blue }
        return self.store.isDraft ? .orange : .green
    }

    private var noteSaveStatus: String {
        if self.store.noteSaveError != nil { return "Not saved" }
        if self.store.isSavingNote { return "Saving…" }
        if self.store.lastSavedAt != nil { return "Saved" }
        return "Ready"
    }

    private func copyMeetingNote() {
        let options = TranscriptMarkdownOptions(
            includeTimestamps: self.markdownIncludesTimestamps,
            includeSpeakers: self.markdownIncludesSpeakers
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            self.store.combinedMarkdown(options: options),
            forType: .string
        )
    }

    private func participantSummary(
        context: CalendarMeetingContext,
        invitees: [CalendarParticipant]
    ) -> String {
        var parts: [String] = []
        if let organizer = context.organizer {
            parts.append("Organizer: \(organizer.displayName)")
        }
        if !invitees.isEmpty {
            parts.append("Invitees: \(invitees.map(\.displayName).joined(separator: ", "))")
        }
        return parts.joined(separator: " · ")
    }
}

@MainActor
private struct TranscriptPreviewExcerptRow: View {
    let excerpt: TranscriptPreviewExcerpt

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(self.excerpt.timestamp)
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 52, alignment: .trailing)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                if let speaker = self.excerpt.speaker {
                    Text(speaker)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(self.excerpt.text)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.08))
        )
    }
}
