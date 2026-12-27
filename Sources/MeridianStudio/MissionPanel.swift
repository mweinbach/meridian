#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    func showMission() {
        focusViewport()
        showingDirector = false
        showingMission = true
        if let mission = game.mission { choose(.entity(mission.steps[missionStep].target)) }
    }

    func addObjective(_ target: String) {
        focusViewport()
        guard game.mission?.quest == nil else {
            message = "Use Edit quest to add a named state and link it to an existing state."
            return
        }
        let count = game.mission?.steps.count ?? 0
        guard count < Mission.maximumSteps else {
            message = "A mission can have up to \(Mission.maximumSteps) steps."
            return
        }
        let title = String("Inspect \(target)".prefix(Mission.maximumTitleLength))
        changeMission(select: count) { $0.append(MissionStep(target: target, title: title)) }
    }

    /// Read the live definition at commit time: the field losing focus may have just
    /// committed a different change to this same step. Store no parallel draft mission.
    fileprivate func changeMission(title: String? = nil, select index: Int? = nil,
                                   _ change: (inout [MissionStep]) -> Void) {
        let current = game.mission
        let title = title ?? current?.title ?? "New Mission"
        var steps = current?.steps ?? []
        change(&steps)
        guard title != current?.title || steps != current?.steps else { return }
        guard !steps.contains(where: { $0.hide && $0.reveal == $0.target }) else {
            message = "A step can’t hide and reveal the same object. Choose a different reveal object."
            return
        }
        edit { game in
            try game.setMission(title: title, steps: steps, quest: steps.isEmpty ? nil : current?.quest)
            if let index {
                missionStep = index
                showMission()
            }
        }
    }

    func testMission() {
        if mode == .fly { mode = .thirdPerson }
        togglePlay()
        if playing {
            game.stopCutscene()
            restartMission()
        }
    }

    func restartMission() {
        if game.restartMission() { mode = game.viewMode }
    }

    func respawn() {
        if game.respawn() { mode = game.viewMode }
    }
}

struct MissionPanel: View {
    @ObservedObject var editor: Editor
    @State private var editingHUD = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    editor.focusViewport()
                    editingHUD = true
                } label: {
                    Label("Edit game HUD…", systemImage: "rectangle.inset.filled.and.person.filled")
                        .frame(maxWidth: .infinity)
                }
                .disabled(editor.playing)
                .sheet(isPresented: $editingHUD) { HUDPanel(editor: editor) }
                if let mission = editor.game.mission {
                    let index = editor.missionStep
                    titleField("Mission title", mission.title, symbol: "flag.fill") { title in
                        editor.changeMission(title: title) { _ in }
                    }
                    QuestAuthoring(editor: editor, mission: mission)
                    Text(mission.quest == nil ? "Sequence" : "States").panelHeading()
                    MissionList(editor: editor, mission: mission, index: index)
                        .frame(height: CGFloat(min(mission.steps.count, 4)) * 46)
                    if mission.quest == nil { addStep }
                    details(mission.steps[index], index: index, count: mission.steps.count)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "flag.2.crossed").font(.system(size: 26)).foregroundStyle(Ink.mint)
                        Text("Create a mission").font(.system(size: 16, weight: .semibold))
                        Text("Select an object in the scene or hierarchy, then add it as the first objective.")
                            .foregroundStyle(Ink.muted).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }.padding(16).frame(maxWidth: .infinity).well()
                    addStep
                }
            }.padding(.horizontal, 14).padding(.bottom, 16)
        }
    }

    private func titleField(_ label: String, _ value: String, symbol: String,
                            submit: @escaping (String) -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Ink.mint)
            Entry(value: value, numeric: false) { draft in
                let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, title.count <= Mission.maximumTitleLength else {
                    editor.message = "\(label) must be 1–\(Mission.maximumTitleLength) characters long."
                    return
                }
                submit(title)
            }.accessibilityLabel(label)
        }.padding(.horizontal, 10).frame(height: 30).well().help("\(label) · \(value)")
    }

    private var addStep: some View {
        Button {
            editor.focusViewport()
            if let id = editor.entity?.id { editor.addObjective(id) }
        } label: {
            Label(editor.entity.map { "Add step · \($0.id)" } ?? "Select an object to add", systemImage: "plus.circle")
                .font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity).frame(height: 29).foregroundStyle(Ink.mint)
                .background(Ink.mint.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
        }.buttonStyle(.plain).disabled(editor.entity == nil).help("Add the selected object to the mission  ⇧⌘M")
    }

    private func details(_ step: MissionStep, index: Int, count: Int) -> some View {
        let entities = editor.game.entities.keys.sorted()
        return VStack(alignment: .leading, spacing: 9) {
            Divider()
            HStack(spacing: 1) {
                Text("Objective \(index + 1)").panelHeading()
                Spacer()
                GlyphButton("arrow.up", "Move earlier") { move(index, to: index - 1) }.disabled(index == 0)
                GlyphButton("arrow.down", "Move later") { move(index, to: index + 1) }.disabled(index + 1 == count)
                GlyphButton("trash", count == 1 ? "Remove mission" : "Remove step") {
                    editor.focusViewport()
                    editor.changeMission(select: max(0, min(index, count - 2))) { $0.remove(at: index) }
                }
            }
            titleField("Objective", step.title, symbol: "text.alignleft") { text in
                editor.changeMission { $0[index].title = text }
            }
            if let state = step.state {
                QuestStateFields(state: state) { change in
                    editor.changeMission { steps in
                        guard var current = steps[index].state else { return }
                        change(&current)
                        steps[index].state = current
                    }
                }
            }
            HStack(spacing: 4) {
                choice("Target", value: step.target, options: entities, optional: false) { target in
                    guard let target else { return }
                    editor.focusViewport()
                    editor.changeMission(select: index) { $0[index].target = target }
                }
                GlyphButton("scope", "Frame the target") { editor.showMission(); editor.focus() }
            }
            Picker("Trigger", selection: binding(\.automatic, step, index)) {
                Text("F · Interact").tag(false)
                Text("Proximity").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            Toggle("Require line of sight", isOn: Binding(get: { step.requiresSight == true }, set: { enabled in
                editor.changeMission { $0[index].requiresSight = enabled ? true : nil }
            })).controlSize(.small)
            number("Radius · m", step.radius) { radius in
                guard Mission.radii.contains(radius) else {
                    editor.message = "Radius must be between \(Mission.radii.lowerBound) and \(Mission.radii.upperBound) metres."
                    return
                }
                editor.changeMission { $0[index].radius = radius }
            }
            Text("On completion").panelHeading().padding(.top, 5)
            HStack {
                Toggle("Hide target", isOn: binding(\.hide, step, index))
                Spacer()
                Toggle("Checkpoint", isOn: binding(\.checkpoint, step, index))
                    .help("Set the player’s respawn point here")
            }.toggleStyle(.checkbox).controlSize(.small)
            choice("Reveal", value: step.reveal, options: entities) { target in
                editor.focusViewport()
                editor.changeMission { $0[index].reveal = target }
            }.help("Show a hidden object when this objective is completed")
            if !editor.game.cutscenes.isEmpty {
                choice("Sequence", value: step.cutscene, options: editor.game.cutscenes.keys.sorted()) { name in
                    editor.focusViewport()
                    editor.changeMission { $0[index].cutscene = name }
                }
            }
        }.id(index)
    }

    private func move(_ index: Int, to destination: Int) {
        editor.focusViewport()
        editor.changeMission(select: destination) { $0.swapAt(index, destination) }
    }

    private func binding(_ key: WritableKeyPath<MissionStep, Bool>, _ step: MissionStep, _ index: Int) -> Binding<Bool> {
        Binding(get: { step[keyPath: key] }, set: { value in
            editor.focusViewport()
            editor.changeMission { $0[index][keyPath: key] = value }
        })
    }
}

private struct MissionList: View {
    let editor: Editor
    let mission: Mission
    let index: Int

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(mission.steps.indices, id: \.self) { i in
                        let step = mission.steps[i]
                        let selected = i == index
                        let done = editor.playing && mission.completed(i)
                        Button {
                            editor.focusViewport()
                            editor.missionStep = i
                            editor.choose(.entity(step.target))
                        } label: {
                            HStack(spacing: 9) {
                                Group {
                                    if done { Image(systemName: "checkmark") }
                                    else { Text("\(i + 1)") }
                                }.font(.system(size: 11, weight: .bold, design: .rounded))
                                    .frame(width: 24, height: 24).foregroundStyle(selected ? Ink.inset : Ink.mint)
                                    .background(selected ? Ink.mint : Ink.mint.opacity(0.1), in: Circle())
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(step.title).fontWeight(.medium).foregroundStyle(selected ? Ink.mint : Ink.text)
                                    Text(step.state.map { "\($0.id) · \(step.target)" } ?? step.target)
                                        .font(.system(size: 10)).foregroundStyle(Ink.muted)
                                }.lineLimit(1)
                                Spacer(minLength: 0)
                                if step.checkpoint { Image(systemName: "flag.fill").foregroundStyle(Ink.gold) }
                                Image(systemName: step.automatic ? "dot.radiowaves.left.and.right" : "hand.tap")
                                    .foregroundStyle(Ink.muted).frame(width: 15)
                            }.padding(.horizontal, 10).frame(height: 46).contentShape(Rectangle())
                                .background(selected ? Ink.mint.opacity(0.12) : .clear)
                        }.buttonStyle(.plain).allowsHitTesting(!editor.playing).help(step.title).id(i)
                    }
                }
            }.well().clipShape(RoundedRectangle(cornerRadius: 5))
                .onChange(of: index, initial: true) { _, next in proxy.scrollTo(next) }
        }
    }
}

struct MissionRun: View {
    let editor: Editor
    let mission: Mission

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(mission.finished ? "Complete" : "In play", systemImage: "flag.fill").panelHeading()
                Spacer()
                Text(mission.quest == nil ? "\(mission.completedCount) / \(mission.steps.count)" : "\(mission.completedCount) done")
                    .monospacedDigit().foregroundStyle(Ink.gold)
            }
            Text(mission.title).font(.system(size: 17, weight: .semibold, design: .rounded))
            if mission.quest != nil {
                QuestRun(editor: editor)
            } else {
                ProgressView(value: Double(mission.completedCount), total: Double(mission.steps.count)).controlSize(.small)
            }
            MissionList(editor: editor, mission: mission, index: mission.displayIndex)
            Text("1 Fly   ·   2 First person   ·   3 Third person").font(.system(size: 11)).foregroundStyle(Ink.muted)
            HStack {
                Button("Respawn", action: editor.respawn)
                Spacer()
                Button("Restart mission", action: editor.restartMission)
            }
        }.padding(15)
    }
}
#endif
