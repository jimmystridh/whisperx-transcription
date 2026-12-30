import SwiftUI

struct PersonalizationSettings: View {
    @ObservedObject private var model = Personalization.shared
    @State private var heard = ""
    @State private var replacement = ""

    var body: some View {
        Section("Local voice profiles") {
            Toggle("Suggest speaker names", isOn: Binding(get: { model.enabled }, set: model.setEnabled))
            Text("Enable before transcription or reprocessing, then use Review Speakers to save a profile with permission. Unsaved samples stay in memory until you quit or disable suggestions. Saved profiles stay on this Mac until deleted. Suggestions never rename speakers automatically.").font(.caption)
            ForEach(model.profiles) { profile in
                HStack {
                    Text("\(profile.name) · \(profile.scope.displayName)")
                    Spacer()
                    Button("Delete Profile", role: .destructive) { model.removeProfile(profile.id) }
                }
            }
        }
        Section("Vocabulary") {
            Text("Replace whole words or phrases in future final transcripts, including reprocessing. Applies to all languages and privacy scopes.").font(.caption)
            HStack {
                TextField("Heard", text: $heard)
                TextField("Replace with", text: $replacement)
                Button("Add") {
                    model.add(.init(heard: heard.trimmingCharacters(in: .whitespaces),
                                    replacement: replacement.trimmingCharacters(in: .whitespaces)))
                    heard = ""; replacement = ""
                }.disabled(heard.trimmingCharacters(in: .whitespaces).isEmpty ||
                            replacement.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            ForEach(model.rules) { rule in
                HStack {
                    Text("\(rule.heard) → \(rule.replacement)")
                    Spacer()
                    Button("Remove") { model.removeRule(rule.id) }
                }
            }
            if let failure = model.failure { Text(failure).foregroundStyle(.red) }
        }
    }
}
