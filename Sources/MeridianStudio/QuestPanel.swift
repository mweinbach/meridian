#if os(macOS)
import Meridian
import SwiftUI

extension Mission {
    var displayIndex: Int {
        if let currentIndex { return currentIndex }
        if let last = progress?.history.last, let index = steps.firstIndex(where: { $0.state?.id == last.state }) {
            return index
        }
        return steps.count - 1
    }
}

extension Editor {
    /// Commit an entire graph in one undo record. A rename and all incoming
    /// links can change together without installing a dangling reference.
    func authorQuest(_ definition: QuestDefinition) {
        edit("Edit quest") { game in
            try game.setQuest(definition)
            missionStep = game.mission?.displayIndex ?? 0
            showMission()
        }
    }
}

struct QuestAuthoring: View {
    let editor: Editor
    let mission: Mission
    @State private var editing = false

    var body: some View {
        Button {
            editor.focusViewport()
            editing = true
        } label: {
            Label(mission.quest == nil ? "Branch this mission…" : "Edit quest…", systemImage: "arrow.triangle.branch")
        }.sheet(isPresented: $editing) {
            if let current = editor.game.mission {
                QuestSheet(editor: editor, mission: current)
            }
        }
    }
}

private struct QuestSheet: View {
    let editor: Editor
    let mission: Mission
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var problem: String?

    private func open() {
        var steps = mission.steps
        if mission.quest == nil {
            for i in steps.indices {
                steps[i].state = QuestState("s\(i + 1)", next: i + 1 == steps.count ? "end" : "s\(i + 2)")
            }
        }
        let quest = mission.quest ?? Quest(project: UUID().uuidString.lowercased(), version: 1, entry: "s1")
        let document = QuestDefinition(title: mission.title, quest: quest, steps: steps)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do { draft = String(decoding: try encoder.encode(document), as: UTF8.self) }
        catch { problem = String(describing: error) }
    }

    private func apply() {
        do {
            let definition = try JSONDecoder().decode(QuestDefinition.self, from: Data(draft.utf8))
            // Keep the draft open on invalid references; Studio's live game,
            // undo stack and selection remain untouched until Apply succeeds.
            try editor.game.validateQuest(definition)
            editor.authorQuest(definition)
            dismiss()
        } catch { problem = String(describing: error) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quest states and routes").font(.title2.bold())
            Text("Set the project ID, save version, entry state and item IDs here. Each state needs next or choices. Use end for a terminal route.")
            TextEditor(text: $draft).font(.system(.body, design: .monospaced))
                .autocorrectionDisabled().accessibilityLabel("Quest definition")
            Text(#"A reply replaces next with "choices":[{"id":"yes","text":"All aboard","next":"end","items":{"take":{"ticket":1}}}]"#)
                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            if let problem { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Text("Apply resets this run and creates one undo step.").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply quest", action: apply).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(minWidth: 700, minHeight: 540).onAppear(perform: open)
    }
}

struct QuestStateFields: View {
    let state: QuestState
    let commit: (@escaping (inout QuestState) -> Void) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(state.id).font(.system(.body, design: .monospaced)).foregroundStyle(Ink.mint)
            field("Line", state.line) { text in
                commit { draft in
                    draft.line = text
                    if text == nil { draft.speaker = nil }
                }
            }
            if state.line != nil {
                field("Speaker", state.speaker) { text in commit { $0.speaker = text } }
            }
            if let next = state.next { Text("Next · \(next)").foregroundStyle(Ink.muted) }
            exchange(state.items)
            ForEach(state.choices ?? [], id: \.id) { choice in
                Text("\(choice.id)  →  \(choice.next)").foregroundStyle(Ink.muted)
                exchange(choice.items)
                field("Reply", choice.text) { text in
                    guard let text else { return }
                    commit { draft in
                        if let i = draft.choices?.firstIndex(where: { $0.id == choice.id }) {
                            draft.choices?[i].text = text
                        }
                    }
                }
            }
        }.padding(9).well()
    }

    @ViewBuilder private func exchange(_ items: QuestItems?) -> some View {
        if let items {
            let groups = [("Needs", items.needs), ("Spend", items.take), ("Receive", items.give)]
            let text = groups.compactMap { label, counts -> String? in
                guard let counts, !counts.isEmpty else { return nil }
                let stacks = counts.keys.sorted().map { "\($0) × \(counts[$0, default: 0])" }
                return label + " " + stacks.joined(separator: ", ")
            }
            Text(text.joined(separator: "  ·  ")).font(.caption).foregroundStyle(Ink.gold)
        }
    }

    private func field(_ label: String, _ value: String?, _ change: @escaping (String?) -> Void) -> some View {
        HStack {
            Text(label).foregroundStyle(Ink.muted)
            Entry(value: value ?? "", numeric: false) { change($0.isEmpty ? nil : $0) }.accessibilityLabel(label)
        }.frame(height: 22)
    }
}

struct QuestRun: View {
    let editor: Editor
    @State private var slot = "one"

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            if let status = editor.game.questStatus {
                VStack(alignment: .leading, spacing: 7) {
                    if let speaker = status.speaker { Text(speaker).fontWeight(.semibold).foregroundStyle(Ink.mint) }
                    if let line = status.line { Text(line).fixedSize(horizontal: false, vertical: true) }
                    if let id = status.state {
                        ForEach(status.choices, id: \.id) { answer in
                            Button(answer.text) {
                                editor.game.choose(state: id, choice: answer.id)
                                editor.focusViewport()
                            }.disabled(!answer.enabled)
                        }
                    }
                    let bag = status.inventory.keys.sorted().map { "\($0) × \(status.inventory[$0, default: 0])" }
                    Text(bag.isEmpty ? "Empty inventory" : bag.joined(separator: "  ·  ")).foregroundStyle(Ink.gold)
                }
            }
        }
        HStack {
            Picker("Slot", selection: $slot) {
                ForEach(["one", "two", "three"], id: \.self) { Text($0.capitalized).tag($0) }
            }
            Button("Save") { progress(save: true) }
            Button("Load") { progress(save: false) }
        }.controlSize(.small)
    }

    private func progress(save: Bool) {
        let slots = QuestSlots(root: editor.root)
        do {
            if save { try slots.save(slot, from: editor.game) }
            else {
                try slots.load(slot, into: editor.game)
                editor.mode = editor.game.viewMode
                editor.viewport?.releaseKeys()
            }
            editor.focusViewport()
        } catch { editor.report(error) }
    }
}
#endif
