import AppKit
import SwiftUI

@MainActor
final class GoogleDocsExportStore: ObservableObject {
    @Published private(set) var accounts: [GoogleDocsAccount] = []
    @Published var selectedAccountEmail = ""
    @Published var connectEmail = ""
    @Published private(set) var isLoadingAccounts = false
    @Published private(set) var isConnecting = false
    @Published private(set) var isExporting = false
    @Published private(set) var result: GoogleDocsExportResult?
    @Published private(set) var errorMessage: String?

    let source: GoogleDocsExportSource

    private let service: any GoogleDocsExporting
    private let repository: TranscriptNoteRepository
    private let defaults: UserDefaults
    private static let preferredAccountKey = "googleDocsPreferredAccount"

    init(
        source: GoogleDocsExportSource,
        paths: AppPaths = .live,
        service: any GoogleDocsExporting = GogGoogleDocsService.live(),
        defaults: UserDefaults = .standard
    ) {
        self.source = source
        self.service = service
        self.repository = TranscriptNoteRepository(paths: paths)
        self.defaults = defaults
    }

    var recipients: [GoogleDocsRecipient] { self.source.recipients }

    var shareableRecipients: [GoogleDocsRecipient] {
        self.recipients.filter(\.canShare)
    }

    var selectedAccount: GoogleDocsAccount? {
        self.accounts.first { $0.email.caseInsensitiveCompare(self.selectedAccountEmail) == .orderedSame }
    }

    func selectedRecipientEmails(
        sharingMode: GoogleDocsSharingMode,
        selectedRecipientIDs: Set<String>
    ) -> [String] {
        switch sharingMode {
        case .none:
            []
        case .everyone:
            self.shareableRecipients.map(\.email)
        case .selected:
            self.shareableRecipients
                .filter { selectedRecipientIDs.contains($0.id) }
                .map(\.email)
        }
    }

    var canExport: Bool {
        self.selectedAccount != nil
            && !self.isLoadingAccounts
            && !self.isConnecting
            && !self.isExporting
            && !self.source.generatedNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isWorking: Bool {
        self.isLoadingAccounts || self.isConnecting || self.isExporting
    }

    func loadAccounts() async {
        self.isLoadingAccounts = true
        self.errorMessage = nil
        do {
            self.accounts = try await self.service.availableAccounts()
            self.selectPreferredAccount()
            if self.accounts.isEmpty {
                self.errorMessage = GoogleDocsExportError.noGoogleAccounts.localizedDescription
            }
        } catch {
            self.accounts = []
            self.errorMessage = error.localizedDescription
        }
        self.isLoadingAccounts = false
    }

    func connect() async {
        self.isConnecting = true
        self.errorMessage = nil
        do {
            let email = self.connectEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !self.accounts.contains(where: { $0.email.lowercased() == email }) {
                try await self.service.connect(email: email)
                self.accounts = try await self.service.availableAccounts()
            }
            self.selectedAccountEmail = email
            self.defaults.set(email, forKey: Self.preferredAccountKey)
            self.connectEmail = ""
        } catch {
            self.errorMessage = error.localizedDescription
        }
        self.isConnecting = false
    }

    func export(
        sharingMode: GoogleDocsSharingMode,
        selectedRecipientIDs: Set<String>
    ) async {
        guard let account = self.selectedAccount else {
            self.errorMessage = GoogleDocsExportError.noGoogleAccounts.localizedDescription
            return
        }
        self.isExporting = true
        self.result = nil
        self.errorMessage = nil
        self.defaults.set(account.email, forKey: Self.preferredAccountKey)
        do {
            try repository.load(reference: source.reference).requireExternalProcessing()
            let result = try await self.service.export(GoogleDocsExportRequest(
                source: self.source,
                account: account,
                recipientEmails: self.selectedRecipientEmails(
                    sharingMode: sharingMode,
                    selectedRecipientIDs: selectedRecipientIDs
                )
            ))
            self.result = result
            do {
                _ = try self.repository.saveGoogleDocsExport(
                    reference: self.source.reference,
                    record: GoogleDocsExportRecord(result: result)
                )
                NotificationCenter.default.post(
                    name: .transcriptNoteDidChange,
                    object: self.source.reference.baseName
                )
            } catch {
                self.errorMessage = "The Google Doc was created, but its link could not be saved locally: \(error.localizedDescription)"
            }
            if !result.shareFailures.isEmpty, self.errorMessage == nil {
                self.errorMessage = "The document was created, but some people could not be added."
            }
        } catch {
            self.errorMessage = error.localizedDescription
        }
        self.isExporting = false
    }

    private func selectPreferredAccount() {
        guard !self.accounts.isEmpty else {
            self.selectedAccountEmail = ""
            return
        }
        let calendarAccount = self.source.calendarContext?.accountName.lowercased()
        let currentUserEmails = Set(
            ([self.source.calendarContext?.organizer]
                + (self.source.calendarContext?.participants.map(Optional.some) ?? []))
                .compactMap { $0 }
                .filter(\.isCurrentUser)
                .compactMap { $0.email?.lowercased() }
        )
        let savedAccount = self.defaults.string(forKey: Self.preferredAccountKey)?.lowercased()
        let preferred = self.accounts.first { currentUserEmails.contains($0.email.lowercased()) }
            ?? self.accounts.first { account in
            calendarAccount == account.email.lowercased()
                || calendarAccount?.contains(account.email.lowercased()) == true
        } ?? self.accounts.first { $0.email.lowercased() == savedAccount }
            ?? self.accounts.first
        self.selectedAccountEmail = preferred?.email ?? ""
    }
}

@MainActor
struct GoogleDocsExportView: View {
    @StateObject private var store: GoogleDocsExportStore
    @Environment(\.dismiss) private var dismiss
    @State private var isConnectFormVisible = false
    @State private var sharingMode: GoogleDocsSharingMode = .none
    @State private var selectedRecipientIDs = Set<String>()

    init(source: GoogleDocsExportSource) {
        _store = StateObject(wrappedValue: GoogleDocsExportStore(source: source))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            self.header
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let previous = self.store.source.previousExport {
                        self.previousExport(previous)
                    }
                    self.accountSection
                    self.sharingSection
                    self.statusSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()
            self.footer
        }
        .padding(22)
        .frame(minWidth: 560, minHeight: 620)
        .interactiveDismissDisabled(self.store.isWorking)
        .task {
            await self.store.loadAccounts()
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "doc.badge.plus")
                .font(.system(size: 30))
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 4) {
                Text("Create Google Doc")
                    .font(.title2.weight(.semibold))
                Text("Export the generated meeting notes as a formatted, pageless document.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func previousExport(_ export: GoogleDocsExportRecord) -> some View {
        GroupBox("Previous export") {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(export.accountEmail)
                        .font(.callout.weight(.medium))
                    Text(export.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Link(destination: export.documentURL) {
                    Label("Open Google Doc", systemImage: "arrow.up.right.square")
                }
            }
            .padding(4)
        }
    }

    private var accountSection: some View {
        GroupBox("Google account") {
            VStack(alignment: .leading, spacing: 12) {
                if self.store.isLoadingAccounts {
                    HStack {
                        ProgressView()
                            .controlSize(.small)
                        Text("Checking connected accounts…")
                            .foregroundStyle(.secondary)
                    }
                } else if self.store.accounts.isEmpty {
                    Text("Connect an account with Google Docs and Drive access.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Create in", selection: self.$store.selectedAccountEmail) {
                        ForEach(self.store.accounts) { account in
                            Text(account.email).tag(account.email)
                        }
                    }
                    .pickerStyle(.menu)
                }

                DisclosureGroup("Connect another Google account", isExpanded: self.$isConnectFormVisible) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("name@example.com", text: self.$store.connectEmail)
                            .textFieldStyle(.roundedBorder)
                        HStack {
                            Text("A browser window will open for Google consent.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Connect") {
                                Task { await self.store.connect() }
                            }
                            .disabled(self.store.connectEmail.isEmpty || self.store.isConnecting)
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .padding(4)
        }
    }

    private var sharingSection: some View {
        GroupBox("Share with meeting participants") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Who can edit", selection: self.$sharingMode) {
                    ForEach(GoogleDocsSharingMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                switch self.sharingMode {
                case .none:
                    Label("The document will remain private to the selected Google account.", systemImage: "lock")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                case .everyone:
                    if self.store.shareableRecipients.isEmpty {
                        self.noRecipients
                    } else {
                        Text(
                            "All \(self.store.shareableRecipients.count) eligible meeting participants will be added as editors and receive a Google Drive notification."
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        self.recipientRows(interactive: false)
                    }
                case .selected:
                    if self.store.recipients.isEmpty {
                        self.noRecipients
                    } else {
                        Text("Choose the people who should be added as editors.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        self.recipientRows(interactive: true)
                    }
                }
            }
            .padding(4)
        }
    }

    private var noRecipients: some View {
        Label(
            "This meeting has no eligible calendar participants with email addresses. You can still create a private document.",
            systemImage: "person.crop.circle.badge.questionmark"
        )
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func recipientRows(interactive: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(self.store.recipients) { recipient in
                HStack(spacing: 10) {
                    if interactive {
                        Toggle(isOn: Binding(
                            get: { self.selectedRecipientIDs.contains(recipient.id) },
                            set: { selected in
                                if selected {
                                    self.selectedRecipientIDs.insert(recipient.id)
                                } else {
                                    self.selectedRecipientIDs.remove(recipient.id)
                                }
                            }
                        )) {
                            EmptyView()
                        }
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .disabled(!recipient.canShare)
                    } else {
                        Image(systemName: recipient.canShare ? "checkmark.circle.fill" : "minus.circle")
                            .foregroundStyle(recipient.canShare ? .green : .secondary)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(recipient.displayName)
                        Text(recipient.email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !recipient.canShare {
                        Text(recipient.status.caseInsensitiveCompare("Declined") == .orderedSame
                            ? "Declined"
                            : recipient.role)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 8)
                if recipient.id != self.store.recipients.last?.id {
                    Divider()
                }
            }
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        if self.store.isConnecting {
            Label("Waiting for Google authorization in your browser…", systemImage: "person.badge.key")
                .foregroundStyle(.blue)
        }
        if self.store.isExporting {
            HStack(spacing: 10) {
                ProgressView()
                Text("Creating and sharing the Google Doc…")
            }
        }
        if let result = self.store.result {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Google Doc created", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.green)
                    Text("Created in \(result.accountEmail)")
                        .font(.callout)
                    if !result.sharedWith.isEmpty {
                        Text("Shared with \(result.sharedWith.joined(separator: ", "))")
                            .font(.callout)
                    }
                    ForEach(result.shareFailures, id: \.email) { failure in
                        Label("Could not add \(failure.email): \(failure.message)", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Link(destination: result.documentURL) {
                        Label("Open Google Doc", systemImage: "arrow.up.right.square")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
        }
        if let error = self.store.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }
    }

    private var footer: some View {
        HStack {
            Text("Only the generated meeting notes and basic meeting details are exported.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(self.store.result == nil ? "Cancel" : "Done") {
                self.dismiss()
            }
            .disabled(self.store.isWorking)
            if self.store.result == nil {
                Button("Create Google Doc") {
                    Task {
                        await self.store.export(
                            sharingMode: self.sharingMode,
                            selectedRecipientIDs: self.selectedRecipientIDs
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!self.store.canExport)
            }
        }
    }
}
