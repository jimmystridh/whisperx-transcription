import SwiftUI

struct RecordingRulesEditor: View {
    let paths: AppPaths
    let onClose: () -> Void
    @State private var rules: [RecordingRule] = []
    @State private var original: [RecordingRule]?
    @State private var selected: String?
    @State private var error: String?

    private var index: Int? { rules.firstIndex { $0.id == selected } }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                VStack {
                    List(rules, selection: $selected) { rule in
                        VStack(alignment: .leading) {
                            Text(rule.name).fontWeight(.medium)
                            Text(rule.enabled == false ? "Disabled" : "\(rule.privacy.displayName) · \(rule.kind?.displayName ?? "Any type")")
                                .font(.caption).foregroundStyle(.secondary)
                        }.tag(rule.id)
                    }
                    HStack {
                        Button {
                            let rule = RecordingRule(id: UUID().uuidString, name: "New Rule", privacy: .private,
                                                     kind: .diary, action: .copyTranscript(directory: ""))
                            rules.append(rule)
                            selected = rule.id
                        } label: { Image(systemName: "plus") }
                        Button {
                            rules.removeAll { $0.id == selected }
                            selected = rules.first?.id
                        } label: { Image(systemName: "minus") }.disabled(index == nil)
                        Spacer()
                        Button { if let index { rules.swapAt(index, index - 1) } } label: {
                            Image(systemName: "chevron.up")
                        }.disabled((index ?? 0) == 0)
                        Button { if let index { rules.swapAt(index, index + 1) } } label: {
                            Image(systemName: "chevron.down")
                        }.disabled((index ?? rules.count) >= rules.count - 1)
                    }.padding(10)
                }.frame(minWidth: 180, idealWidth: 210, maxWidth: 260)
                if let index {
                    RuleForm(rule: $rules[index]).id(rules[index].id)
                } else {
                    ContentUnavailableView("No rule selected", systemImage: "arrow.triangle.branch",
                        description: Text("Use + to add a rule. Actions run in list order."))
                }
            }
            Divider()
            HStack {
                if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                else { Text("Preview actions on a recording in the Library.").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                Button("Save Rules", action: save).keyboardShortcut(.defaultAction).disabled(original == nil)
            }.padding()
        }
        .frame(minWidth: 650, minHeight: 450)
        .onAppear {
            do {
                rules = try RecordingRuleSet.load(paths: paths)
                original = rules
                selected = rules.first?.id
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        do {
            guard try RecordingRuleSet.load(paths: paths) == original else {
                error = "Rules changed on disk. Reopen this editor to load them."
                return
            }
            try RecordingRuleSet.save(rules, paths: paths)
            onClose()
        } catch { self.error = error.localizedDescription }
    }
}

private struct RuleForm: View {
    enum Action: String, CaseIterable {
        case audio = "Copy audio", transcript = "Copy transcript", notes = "Export notes", script = "Run script"
    }
    @Binding var rule: RecordingRule

    private var action: Action {
        switch rule.action {
        case .copyAudio: .audio
        case .copyTranscript: .transcript
        case .exportNotes: .notes
        case .runScript: .script
        }
    }

    private var path: String {
        switch rule.action {
        case .copyAudio(let path), .copyTranscript(let path), .exportNotes(let path), .runScript(let path, _, _): path
        }
    }

    private func update(_ type: Action, path: String, arguments: [String]? = nil, notes: Bool? = nil) {
        var args: [String] = []
        var requires = false
        if case let .runScript(_, previous, required) = rule.action { args = previous; requires = required }
        rule.action = switch type {
        case .audio: .copyAudio(directory: path)
        case .transcript: .copyTranscript(directory: path)
        case .notes: .exportNotes(directory: path)
        case .script: .runScript(executable: path, arguments: arguments ?? args, requiresGeneratedNotes: notes ?? requires)
        }
    }

    var body: some View {
        Form {
            TextField("Name", text: $rule.name)
            Toggle("Enabled", isOn: Binding(get: { rule.enabled != false }, set: { rule.enabled = $0 }))
            Picker("Privacy", selection: $rule.privacy) {
                Text("Private").tag(RecordingPrivacy.private)
                Text("Work").tag(RecordingPrivacy.work)
            }
            Picker("Type", selection: $rule.kind) {
                Text("Any type").tag(nil as RecordingKind?)
                ForEach(RecordingKind.allCases) { Text($0.displayName).tag(Optional($0)) }
            }
            Picker("Action", selection: Binding(get: { action }, set: { update($0, path: "") })) {
                ForEach(Action.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            HStack {
                TextField(action == .script ? "Executable" : "Folder",
                          text: Binding(get: { path }, set: { update(action, path: $0) }))
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = action != .script
                    panel.canChooseFiles = action == .script
                    panel.canCreateDirectories = action != .script
                    if panel.runModal() == .OK, let url = panel.url { update(action, path: url.path) }
                }
            }
            if case let .runScript(_, arguments, requires) = rule.action {
                Toggle("Include generated notes", isOn: Binding(get: { requires }, set: { update(.script, path: path, notes: $0) }))
                Text("Only choose trusted executables. The first argument is a JSON manifest. Additional arguments are passed literally.")
                    .font(.caption)
                ForEach(arguments.indices, id: \.self) { index in
                    HStack {
                        TextField("Argument \(index + 2)", text: Binding(get: { arguments[index] }, set: { value in
                            var copy = arguments
                            copy[index] = value
                            update(.script, path: path, arguments: copy)
                        }))
                        Button {
                            var copy = arguments
                            copy.remove(at: index)
                            update(.script, path: path, arguments: copy)
                        } label: { Image(systemName: "minus.circle") }
                    }
                }
                Button("Add Argument") { update(.script, path: path, arguments: arguments + [""]) }
            }
            if rule.requiresGeneratedNotes {
                Text("If notes are missing or outdated, this sends the transcript to your Codex provider.").foregroundStyle(.orange)
            }
            Text("Local-only recordings never run rules. Completed actions are skipped even if you edit this rule.")
                .font(.caption).foregroundStyle(.secondary)
        }.formStyle(.grouped)
    }
}
