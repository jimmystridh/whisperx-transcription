import Carbon.HIToolbox
import SwiftUI

@MainActor
final class RecordingShortcut {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func setEnabled(_ enabled: Bool) -> Bool {
        if !enabled {
            if let hotKey { UnregisterEventHotKey(hotKey) }
            hotKey = nil
            return true
        }
        if hotKey != nil { return true }
        if handler == nil {
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var key = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                      key.signature == 0x57425231, key.id == 1 else { return OSStatus(eventNotHandledErr) }
                Task { @MainActor in NativeTranscriptionStore.shared.togglePresetRecording() }
                return noErr
            }, 1, &eventType, nil, &handler)
            guard status == noErr else { return false }
        }
        return RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(cmdKey | optionKey | controlKey),
                                   EventHotKeyID(signature: 0x57425231, id: 1),
                                   GetApplicationEventTarget(), 0, &hotKey) == noErr
    }
}

struct RecordingPreferences: Equatable, Codable {
    var presets: [RecordingPreset] = [.diary, .meeting]
    var shortcutID: UUID?

    static var saved: Self {
        guard let data = UserDefaults.standard.data(forKey: "recordingPreferences"),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    var shortcutPreset: RecordingPreset? { presets.first { $0.id == shortcutID } }
}

@MainActor
final class WorkflowWindow {
    private var controller: PersistentAppWindowController?

    func close() { controller?.close() }

    func show(_ title: String, @ViewBuilder content: () -> some View) {
        if controller?.window?.isVisible != true {
            let window = NSWindow(contentViewController: NSHostingController(rootView: content()))
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.title = title
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 720, height: 490))
            window.center()
            controller = PersistentAppWindowController(window: window)
        }
        controller?.showWindow(nil)
    }
}

struct RecordingPresetsView: View {
    @ObservedObject var store: NativeTranscriptionStore
    @State var preferences: RecordingPreferences
    @State private var selected: UUID?
    @State private var devices: [MicrophoneDevice] = []
    @State private var error: String?
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack {
                    List(preferences.presets, selection: $selected) { preset in
                        Label(preset.name, systemImage: preset.localOnly ? "lock" : "mic").tag(preset.id)
                    }
                    HStack {
                        Button {
                            let new = RecordingPreset(name: "New Recording")
                            preferences.presets.append(new)
                            selected = new.id
                        } label: { Image(systemName: "plus") }
                        Button {
                            if selected == preferences.shortcutID { preferences.shortcutID = nil }
                            preferences.presets.removeAll { $0.id == selected }
                            selected = preferences.presets.first?.id
                        } label: { Image(systemName: "minus") }.disabled(selected == nil)
                        Spacer()
                    }.padding([.horizontal, .bottom], 10)
                }.frame(width: 200)
                Divider()
                if let index = preferences.presets.firstIndex(where: { $0.id == selected }) {
                    editor($preferences.presets[index])
                } else {
                    ContentUnavailableView("Add a preset", systemImage: "mic.badge.plus")
                }
            }
            Divider()
            HStack {
                Picker("⌃⌥⌘R starts/stops", selection: $preferences.shortcutID) {
                    Text("Off").tag(nil as UUID?)
                    ForEach(preferences.presets) { Text($0.name).tag(Optional($0.id)) }
                }.fixedSize()
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try store.savePresets(preferences)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }.padding()
            if let error { Text(error).foregroundStyle(.red).padding(.bottom) }
        }
        .frame(minWidth: 650, minHeight: 450)
        .onAppear {
            selected = preferences.presets.first?.id
            devices = MicrophoneDevices.inputDevices()
        }
    }

    private func editor(_ preset: Binding<RecordingPreset>) -> some View {
        Form {
            TextField("Name", text: preset.name)
            Picker("Microphone", selection: preset.microphoneUID) {
                Text("System Default").tag(nil as String?)
                if let uid = preset.wrappedValue.microphoneUID, !devices.contains(where: { $0.uid == uid }) {
                    Text("Unavailable input").tag(Optional(uid))
                }
                ForEach(devices, id: \.uid) { Text($0.name).tag(Optional($0.uid)) }
            }
            Toggle("Include system audio from other apps", isOn: preset.includeSystemAudio)
            Picker("Language", selection: preset.language) {
                ForEach(TranscriptionLanguage.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            Picker("Privacy label", selection: preset.privacy) {
                ForEach(RecordingPrivacy.allCases) { Text($0.displayName).tag($0) }
            }
            Picker("Type", selection: preset.kind) {
                ForEach(RecordingKind.allCases) { Text($0.displayName).tag($0) }
            }
            Toggle("Local only", isOn: preset.localOnly)
            Picker("Notes workflow", selection: preset.workflowID) {
                Text("Type default").tag(nil as String?)
                ForEach((try? NoteWorkflows.load().workflows) ?? []) { Text($0.name).tag(Optional($0.id)) }
            }.disabled(preset.wrappedValue.localOnly)
            if !preset.wrappedValue.localOnly && preset.wrappedValue.workflowID != nil {
                Text("With Automatic Meeting Notes on, this preset sends the transcript to Codex for notes.").font(.caption)
            }
            Toggle("Apply matching rules automatically", isOn: preset.applyRules)
                .disabled(preset.wrappedValue.localOnly || preset.wrappedValue.privacy == .uncertain)
            Text(preset.wrappedValue.localOnly
                 ? "Transcribe on this Mac. No Luna, hosted notes, Google Docs or rule actions. Files remain in your usual folders."
                 : "The preset sets the labels. Automatic Luna titles and meeting notes follow your settings. Rules may run scripts, copy files or generate notes with Codex.")
                .font(.caption).foregroundStyle(.secondary)
        }.formStyle(.grouped)
    }
}
