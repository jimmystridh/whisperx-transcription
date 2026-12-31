import SwiftUI

struct MemoryView: View {
    @ObservedObject private var briefings = MeetingBriefings.shared
    @AppStorage("briefings.enabled") private var briefingsEnabled = true
    let records: [MeetingRecord]
    @ObservedObject var selection: TranscriptLibrarySelection
    @Binding var privacy: RecordingPrivacy
    let toggle: (Commitment) -> Void
    @State private var query = ""
    @State private var showDone = false
    @State private var person: String?
    @State private var series: String?

    private var scoped: [MeetingRecord] {
        records.filter { $0.transcript.privacy == privacy }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(selection.section.rawValue.capitalized).font(.title2.bold())
                Spacer()
                if selection.prep == nil {
                    Picker("Scope", selection: $privacy) {
                        ForEach(RecordingPrivacy.allCases) { Text($0.displayName).tag($0) }
                    }.pickerStyle(.segmented).fixedSize().labelsHidden()
                    TextField("Search", text: $query).textFieldStyle(.roundedBorder).frame(width: 210)
                }
            }.padding()
            Divider()
            switch selection.section {
            case .people: people
            case .meetings: meetings
            default: actions
            }
        }
        .onChange(of: selection.section) { query = "" }
        .onChange(of: privacy) { query = ""; person = nil; series = nil }
    }

    private func matches(_ text: String) -> Bool { query.isEmpty || text.localizedCaseInsensitiveContains(query) }

    private var actions: some View {
        let filtered = scoped.flatMap(\.actions).filter { action in
            (showDone || !action.done) && matches([action.item.action, action.item.owner,
                action.item.deadline, action.transcript.displayName].joined(separator: " "))
        }
        return VStack(alignment: .leading) {
            Toggle("Include completed", isOn: $showDone).padding(.horizontal).padding(.top)
            if filtered.isEmpty { ContentUnavailableView("No matching actions", systemImage: "checklist") }
            else { List(filtered) { action in actionRow(action) } }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func actionRow(_ action: Commitment) -> some View {
        HStack(alignment: .top) {
            Button { toggle(action) } label: {
                Image(systemName: action.done ? "checkmark.circle.fill" : "circle").font(.title3)
            }.buttonStyle(.plain).help(action.done ? "Reopen" : "Complete")
            VStack(alignment: .leading, spacing: 5) {
                Text(action.item.action).strikethrough(action.done)
                Text([action.item.owner, action.item.deadline].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary)
                source(action.transcript, at: action.time)
            }
        }.padding(.vertical, 5)
    }

    private func source(_ transcript: Transcript, at time: Double? = nil) -> some View {
        Button {
            selection.focus(transcriptID: transcript.id, at: time)
        } label: {
            let date = transcript.recordedAt?.formatted(date: .abbreviated, time: .omitted) ?? ""
            let stamp = time.map { Duration.seconds($0).formatted(.time(pattern: .minuteSecond)) } ?? ""
            Label([transcript.displayName, date, stamp].filter { !$0.isEmpty }.joined(separator: " · "),
                  systemImage: "arrow.up.right.square")
        }.buttonStyle(.link)
    }

    @ViewBuilder private var meetings: some View {
        if let event = selection.prep {
            let prior = MeetingRecord.prep(for: event, in: records)
            let briefing = MeetingBriefing(event: event, records: prior)
            HStack {
                Button("All series") { selection.prep = nil }
                Text("Prepare for \(event.title)").font(.headline)
                Spacer()
            }.padding()
            if prior.isEmpty {
                ContentUnavailableView("No earlier recording matched", systemImage: "calendar",
                    description: Text("Look in All series for meetings with a different invitation or link."))
            } else { history(prior, briefing: briefing) }
        } else {
            if briefingsEnabled {
                ForEach(briefings.upcoming.filter { $0.scope == privacy }) { briefing in
                    HStack {
                        Image(systemName: "calendar.badge.clock").foregroundStyle(Color.accentColor)
                        Text(briefing.event.startDate, style: .time).monospacedDigit()
                        Text(briefing.event.title).font(.headline)
                        Spacer()
                        Text("\(briefing.openCount) open").foregroundStyle(.secondary)
                        Button("Read briefing") { selection.prep = briefing.event }
                    }.padding(.horizontal).padding(.vertical, 8)
                }
            }
            let groups = Dictionary(grouping: scoped.filter {
                $0.transcript.note?.calendarContext != nil || $0.transcript.recordingClassification?.kind == .meeting ||
                $0.transcript.hasGeneratedMeetingNotes
            }, by: { $0.transcript.seriesKey })
            let keys = groups.keys.filter { key in
                groups[key]?.contains { matches($0.transcript.displayName + " " + ($0.transcript.note?.calendarContext?.title ?? "")) } == true
            }.sorted { (groups[$0]?.first?.date ?? .distantPast) > (groups[$1]?.first?.date ?? .distantPast) }
            HSplitView {
                List(keys, id: \.self, selection: $series) { key in
                    if let items = groups[key], let first = items.first {
                        VStack(alignment: .leading) {
                            Text(first.transcript.note?.calendarContext?.title ?? first.transcript.displayName).lineLimit(2)
                            Text("\(items.count) recording(s) · \(items.flatMap(\.actions).count { !$0.done }) open")
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }
                }.frame(minWidth: 240, idealWidth: 290, maxWidth: 370)
                if let series, let items = groups[series], keys.contains(series) { history(items) }
                else { ContentUnavailableView("Select a meeting series", systemImage: "calendar") }
            }
        }
    }

    private var people: some View {
        let names = Set(scoped.flatMap(\.names)).filter(matches).sorted()
        return HSplitView {
            List(names, id: \.self, selection: $person) { name in Label(name, systemImage: "person") }
                .frame(minWidth: 220, idealWidth: 260, maxWidth: 340)
            if let person, names.contains(person) {
                history(scoped.filter { $0.names.contains(person) }, person: person)
            } else {
                ContentUnavailableView("Select a person", systemImage: "person.2",
                    description: Text("Calendar invitees and confirmed speaker names appear here. An invitation doesn’t confirm attendance."))
            }
        }
    }

    private func history(_ items: [MeetingRecord], person: String? = nil, briefing: MeetingBriefing? = nil) -> some View {
        let open = items.flatMap(\.actions).filter { !$0.done }
        let topics = Dictionary(grouping: items.flatMap(\.memory.topics), by: { $0 })
            .sorted { $0.value.count > $1.value.count }.prefix(5).map(\.key)
        return List {
            if let briefing {
                Section("Suggested talking points · \(briefing.scope.displayName)") {
                    ForEach(briefing.questions.indices, id: \.self) { i in
                        Label(briefing.questions[i], systemImage: "bubble.left")
                    }
                    if briefing.questions.isEmpty { Text("No unresolved items found.").foregroundStyle(.secondary) }
                }
            }
            if let person {
                Section(person) {
                    Text("Invitations and named speakers · \(items.count) recordings").foregroundStyle(.secondary)
                    if !topics.isEmpty { Text("Topics: " + topics.joined(separator: " · ")) }
                    if let one = items.first(where: { $0.names.count == 1 && $0.transcript.speakerCount <= 2 && !$0.memory.summary.isEmpty }) {
                        Text("Last possible 1:1").font(.headline)
                        Text(one.memory.summary)
                        source(one.transcript)
                    }
                }
            }
            if let last = items.first {
                Section("Last meeting") {
                    source(last.transcript)
                    if !last.memory.summary.isEmpty { Text(last.memory.summary) }
                    ForEach(last.memory.questions.indices, id: \.self) { i in
                        if briefing?.questions.contains(last.memory.questions[i]) != true {
                            Label(last.memory.questions[i], systemImage: "questionmark.bubble")
                        }
                    }
                }
            }
            if let person {
                let assigned = open.filter { $0.item.owner.caseInsensitiveCompare(person) == .orderedSame }
                Section("Assigned to \(person) (\(assigned.count))") {
                    ForEach(assigned) { action in actionRow(action) }
                }
            }
            Section(person == nil ? "Open follow-ups (\(open.count))" : "Other follow-ups from these conversations") {
                ForEach(open) { action in
                    if person == nil || action.item.owner.caseInsensitiveCompare(person ?? "") != .orderedSame { actionRow(action) }
                }
            }
            Section("Decision history") {
                ForEach(items) { record in
                    ForEach(record.memory.decisions.indices, id: \.self) { i in
                        let decision = record.memory.decisions[i]
                        VStack(alignment: .leading, spacing: 4) {
                            Text(decision.decision)
                            if !decision.rationale.isEmpty { Text(decision.rationale).foregroundStyle(.secondary) }
                            source(record.transcript, at: record.transcript.sourceTime(decision.timestamp))
                        }
                    }
                }
            }
            Section("Recordings") {
                ForEach(items) { record in source(record.transcript) }
            }
        }.textSelection(.enabled)
    }
}
