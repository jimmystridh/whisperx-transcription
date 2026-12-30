import AppKit
import SwiftUI

@MainActor
struct SpeakerReviewView: View {
    @ObservedObject var store: SpeakerReviewStore

    @State private var selectedSpeaker: String?
    @State private var proposedName = ""
    @State private var searchQuery = ""
    @State private var errorMessage: String?
    @ObservedObject private var personalization = Personalization.shared
    @State private var saveVoice = false

    private var selectedSummary: ManuscriptSpeaker? {
        self.store.speakers.first { $0.label == self.selectedSpeaker }
    }

    private var filteredUtterances: [ManuscriptUtterance] {
        guard let selectedSpeaker else { return [] }
        return self.store.utterances(for: selectedSpeaker, matching: self.searchQuery)
    }

    var body: some View {
        HSplitView {
            self.sidebar
                .frame(minWidth: 230, idealWidth: 260, maxWidth: 320)

            self.detail
                .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 850, minHeight: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            self.selectInitialSpeaker()
        }
        .onChange(of: self.selectedSpeaker) {
            self.prepareRenameField()
            saveVoice = false
            self.searchQuery = ""
        }
        .onChange(of: self.store.revision) {
            self.ensureValidSelection()
        }
        .toolbar {
            ToolbarItemGroup {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([self.store.jsonURL])
                } label: {
                    Label("Show Transcript in Finder", systemImage: "folder")
                }

                Button {
                    self.undoRename()
                } label: {
                    Label("Undo Speaker Rename", systemImage: "arrow.uturn.backward")
                }
                .disabled(!self.store.canUndo)
                .help(self.store.undoDescription ?? "No speaker rename to undo")
                .keyboardShortcut("z", modifiers: [.command])
            }
        }
        .alert("Couldn’t update the transcript", isPresented: Binding(
            get: { self.errorMessage != nil },
            set: { if !$0 { self.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(self.errorMessage ?? "Unknown error")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Identify Speakers")
                    .font(.title2.weight(.semibold))
                Text("\(self.store.identifiedSpeakerCount) of \(self.store.speakers.count) named")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ProgressView(
                    value: Double(self.store.identifiedSpeakerCount),
                    total: Double(max(1, self.store.speakers.count))
                )
            }
            .padding(16)

            Divider()

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(self.store.speakers) { speaker in
                        Button {
                            self.selectedSpeaker = speaker.label
                        } label: {
                            SpeakerReviewSidebarRow(
                                speaker: speaker,
                                isSelected: self.selectedSpeaker == speaker.label
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private var detail: some View {
        if let speaker = self.selectedSummary {
            VStack(alignment: .leading, spacing: 0) {
                self.renameHeader(for: speaker)

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField(
                            "Search what \(speaker.displayLabel) said…",
                            text: self.$searchQuery
                        )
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
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.primary.opacity(0.12))
                    )

                    HStack {
                        Text(self.resultDescription(for: speaker))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("Select text to copy it")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)

                if self.filteredUtterances.isEmpty {
                    ContentUnavailableView.search(text: self.searchQuery)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(self.filteredUtterances) { utterance in
                                SpeakerUtteranceCard(utterance: utterance)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 20)
                    }
                }
            }
        } else {
            ContentUnavailableView(
                "Choose a Speaker",
                systemImage: "person.wave.2",
                description: Text("Select a speaker to review everything they said and give them a name.")
            )
        }
    }

    private func renameHeader(for speaker: ManuscriptSpeaker) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(speaker.displayLabel)
                        .font(.title.weight(.semibold))
                    if speaker.displayLabel != speaker.label {
                        Text(speaker.label)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Text("\(speaker.utteranceCount) excerpt\(speaker.utteranceCount == 1 ? "" : "s") · \(speaker.formattedDuration)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack {
                if speaker.isGeneric, let name = store.suggestion(for: speaker.label) {
                    Button("Possible match: \(name) · Use name") { proposedName = name }
                        .help(store.microphoneLabel == speaker.label ? "Based on microphone-only speech" : "Based on local voice similarity")
                }
                if !store.invitees.isEmpty {
                    Menu("Calendar invitees") {
                        ForEach(store.invitees.sorted(), id: \.self) { name in Button(name) { proposedName = name } }
                    }.fixedSize()
                }
            }
            if personalization.enabled, store.privacy != .uncertain, store.embedding(for: speaker.label) != nil {
                Toggle("Save or replace this person’s local \(store.privacy.displayName) voice profile when naming (with permission)",
                       isOn: $saveVoice).font(.caption)
            }
            HStack(spacing: 10) {
                TextField("Enter this person’s name", text: self.$proposedName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { self.renameSelectedSpeaker() }

                Button(self.mergeTarget(for: speaker) == nil ? "Name Speaker" : "Merge Speakers") {
                    self.renameSelectedSpeaker()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!self.canRename(speaker))
            }

            HStack(spacing: 5) {
                if let mergeTarget = self.mergeTarget(for: speaker) {
                    Image(systemName: "person.2.fill")
                        .foregroundStyle(.orange)
                    Text("“\(mergeTarget.label)” already exists. This will combine both speakers.")
                } else if let statusMessage = self.store.statusMessage {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(statusMessage)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.secondary)
                    Text("The name will replace this label in JSON, TXT, SRT, VTT, and TSV files.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
        .padding(20)
    }

    private func resultDescription(for speaker: ManuscriptSpeaker) -> String {
        if self.searchQuery.isEmpty {
            return "Everything \(speaker.displayLabel) said, in chronological order"
        }
        return "\(self.filteredUtterances.count) of \(speaker.utteranceCount) excerpts match “\(self.searchQuery)”"
    }

    private func canRename(_ speaker: ManuscriptSpeaker) -> Bool {
        let name = self.proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name != speaker.label
    }

    private func mergeTarget(for speaker: ManuscriptSpeaker) -> ManuscriptSpeaker? {
        let name = self.proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return self.store.speakers.first {
            $0.label != speaker.label && $0.label.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    private func selectInitialSpeaker() {
        guard self.selectedSpeaker == nil else { return }
        self.selectedSpeaker = self.store.speakers.first(where: \.isGeneric)?.label
            ?? self.store.speakers.first?.label
    }

    private func ensureValidSelection() {
        if let selectedSpeaker,
           self.store.speakers.contains(where: { $0.label == selectedSpeaker })
        {
            return
        }
        self.selectInitialSpeaker()
    }

    private func prepareRenameField() {
        guard let selectedSummary else {
            self.proposedName = ""
            return
        }
        self.proposedName = selectedSummary.isGeneric ? "" : selectedSummary.label
    }

    private func renameSelectedSpeaker() {
        guard let selectedSpeaker else { return }
        do {
            let embedding = saveVoice ? store.embedding(for: selectedSpeaker) : nil
            let newName = try self.store.renameSpeaker(selectedSpeaker, to: self.proposedName)
            if let embedding {
                personalization.enroll(.init(name: newName, scope: store.privacy, embedding: embedding))
                errorMessage = personalization.failure
            }
            saveVoice = false
            self.selectedSpeaker = newName
            self.proposedName = newName
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    private func undoRename() {
        do {
            try self.store.undoLastRename()
            self.selectedSpeaker = nil
            self.selectInitialSpeaker()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }
}

@MainActor
private struct SpeakerReviewSidebarRow: View {
    let speaker: ManuscriptSpeaker
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(self.isSelected ? Color.white.opacity(0.2) : Color.accentColor.opacity(0.14))
                Image(systemName: self.speaker.isGeneric ? "person.fill.questionmark" : "person.fill.checkmark")
                    .foregroundStyle(self.isSelected ? .white : Color.accentColor)
                    .font(.caption)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(self.speaker.displayLabel)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Text("\(self.speaker.utteranceCount) excerpts · \(self.speaker.formattedDuration)")
                    .font(.caption)
                    .foregroundStyle(self.isSelected ? Color.white.opacity(0.75) : .secondary)
            }

            Spacer(minLength: 0)

            if !self.speaker.isGeneric {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(self.isSelected ? .white : .green)
            }
        }
        .foregroundStyle(self.isSelected ? .white : .primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(self.isSelected ? Color.accentColor : Color.clear)
        )
        .contentShape(Rectangle())
    }
}

@MainActor
private struct SpeakerUtteranceCard: View {
    let utterance: ManuscriptUtterance

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(self.utterance.timestamp)
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 48, alignment: .trailing)
                .padding(.top, 2)

            Text(self.utterance.text)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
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
