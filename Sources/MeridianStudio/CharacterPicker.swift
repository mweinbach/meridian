#if os(macOS)
import Meridian
import SwiftUI

struct CharacterHandle {
    let part: CharacterPart
    let joint: String
    let pole, selectable: Bool
    let model: V3
    let world: D3
}

extension Editor {
    var activeControls: CharacterRig? {
        guard let mode = poseMode else { return nil }
        return poseStack(mode.target, of: mode.entity)?.controlRig
    }

    var controlSequence: String? { poseStackTarget == .sequence ? sequenceName : nil }

    var characterModelPose: Pose? {
        guard let mode = posed, let actor = presented.game.worldEntity(mode.entity) else { return nil }
        return Pose(actor)
    }

    var characterHandles: [CharacterHandle] {
        guard let controls = activeControls, let pose = characterModelPose, (0..<3).allSatisfy({ abs(pose.scale[$0]) > 1e-9 }) else { return [] }
        var handles: [CharacterHandle] = []
        for group in controls.groups where group.visible {
            guard let goal = group.sample(at: stackTick)?.goal else { continue }
            for pole in [false, true] {
                let point = pole ? goal.pole : goal.target
                handles.append(CharacterHandle(part: group.part, joint: group.joints[pole ? 1 : 2], pole: pole,
                                                selectable: group.selectable, model: point,
                                                world: pose.position + pose.rotation(D3(point) * pose.scale)))
            }
        }
        return handles
    }

    func editCharacterControl(_ part: CharacterPart, mode: CharacterMode, target: V3? = nil, pole: V3? = nil,
                              rotation: D3? = nil) {
        guard let actor = posed?.entity else { return }
        let tick = Int(stackTick), shot = controlSequence
        edit("Key \(part.label) \(mode.rawValue.uppercased())") { game in
            try game.keyCharacterControl(on: actor, sequence: shot, part: part, at: tick, mode: mode,
                                         target: target, pole: pole, rotation: rotation)
        }
    }

    func changeControlGroup(_ part: CharacterPart, _ property: WritableKeyPath<CharacterGroup, Bool>) {
        editPoseStack("Change \(part.label) picking") { stack in
            guard var rig = stack.controlRig, let i = rig.groups.firstIndex(where: { $0.part == part }) else { return }
            rig.groups[i][keyPath: property].toggle()
            stack.controlRig = rig
        }
        if let selection = posed { poseMode = selection }
    }
}

/// Select one named control or its entire group. Visibility and picking are
/// independent of solver activity. A locked foot stays planted.
struct CharacterPicker: View {
    @ObservedObject var editor: Editor
    let actor: String
    @State private var mapping = false
    @State private var removing = false

    var body: some View {
        let controls = editor.activeControls
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Button(controls == nil ? "Map character…" : "Edit mapping…") { mapping = true }
                Spacer()
                Text("Tick \(Int(editor.stackTick))").monospacedDigit().foregroundStyle(Ink.muted)
                if controls != nil {
                    Button(role: .destructive) { removing = true } label: {
                        Label("Remove controls", systemImage: "trash").labelStyle(.iconOnly)
                    }
                }
            }
            if let controls {
                ForEach(controls.groups, id: \.part) { group in
                    HStack(spacing: 5) {
                        Button(group.part.label) {
                            editor.selectBones(group.joints, mode: .replace, active: group.joints.last)
                        }.disabled(!group.canPick).help("Select \(group.controller)")
                        Spacer()
                        if let key = group.sample(at: editor.stackTick) {
                            Text(key.mode.rawValue.uppercased()).font(.caption.monospaced())
                            if Double(key.tick) == editor.stackTick { Image(systemName: "diamond.fill").accessibilityLabel("Key here") }
                        }
                        GlyphButton(group.visible ? "eye" : "eye.slash", "Show or hide \(group.part.label)") {
                            editor.changeControlGroup(group.part, \.visible)
                        }
                        GlyphButton(group.selectable ? "lock.open" : "lock", "Lock or unlock selection of \(group.part.label)") {
                            editor.changeControlGroup(group.part, \.selectable)
                        }
                    }
                }
                if let name = editor.posed?.active, let group = controls.group(containing: name), group.canPick {
                    Divider()
                    controlsFor(group)
                } else {
                    Text("Pick a group to pose its bones.").foregroundStyle(Ink.muted)
                }
            }
        }
        .controlSize(.small)
        .font(.callout)
        .sheet(isPresented: $mapping) { CharacterMapping(editor: editor, actor: actor) }
        .confirmationDialog("Remove the mapping and all control keys for \(actor)?", isPresented: $removing) {
            Button("Remove controls", role: .destructive) { editor.editPoseStack("Remove character controls") { $0.controlRig = nil } }
        }
    }

    @ViewBuilder private func controlsFor(_ group: CharacterGroup) -> some View {
        let part = group.part, tick = Int(editor.stackTick)
        let key = group.sample(at: Double(tick))
        Text(group.controller).fontWeight(.semibold)
        if part.isLimb {
            HStack {
                ForEach(group.joints.indices, id: \.self) { i in
                    Button(part.roles[i]) { editor.clickBone(group.joints[i], mode: .replace) }
                        .help(group.joints[i])
                }
            }
        }
        HStack {
            Button(key?.mode == .fk ? "Key FK" : "Match FK") { editor.editCharacterControl(part, mode: .fk) }
            if part.isLimb {
                Button(key?.mode == .ik ? "Key IK" : "Match IK") { editor.editCharacterControl(part, mode: .ik) }
            }
            Spacer()
            if key?.tick == tick {
                Button("Unkey") {
                    let owner = editor.controlSequence
                    editor.edit("Remove \(part.label) key") { game in
                        try game.deleteCharacterKey(on: actor, sequence: owner, part: part, at: tick)
                    }
                }
            }
        }
        if let goal = key?.goal {
            Text("Drag the circle for reach and the square for bend. Coordinates are in model space.")
                .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            vector(group.controller, D3(goal.target)) { editor.editCharacterControl(part, mode: .ik, target: V3($0)) }
            vector(group.poleName ?? "Pole", D3(goal.pole)) { editor.editCharacterControl(part, mode: .ik, pole: V3($0)) }
            vector("Tip rotation °", D3(goal.angles) * (180 / Double.pi), labels: ["Y", "P", "R"]) {
                editor.editCharacterControl(part, mode: .ik, rotation: $0 * (Double.pi / 180))
            }
        } else {
            Text("Select a joint and use its gizmo or the Bone fields below. Match FK to key the entire group.")
                .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
        if !group.keys.isEmpty {
            Text("\(group.keys.count) keys").font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
            Button("Clear \(part.label) keys", role: .destructive) {
                let shot = editor.controlSequence
                editor.edit("Clear \(part.label) keys") { game in
                    try game.deleteCharacterKey(on: actor, sequence: shot, part: part)
                }
            }
        }
    }

    private func vector(_ title: String, _ point: D3, labels: [String] = ["X", "Y", "Z"], update: @escaping (D3) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(Ink.muted)
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    NumberField(value: point[i], axis: i, labels: labels, fieldLabel: title) { value in
                        var edited = point
                        edited[i] = value
                        update(edited)
                    }
                }
            }
        }
    }
}

private struct CharacterMapping: View {
    @ObservedObject var editor: Editor
    let actor: String
    @State private var groups: [CharacterGroup] = []
    @State private var enabled = Set<CharacterPart>()
    @State private var names: [String] = []
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Map \(actor)").font(.title2.bold())
            Text("Check the suggested joints or pick your own. Include only the groups you need. Clear keys before remapping an animated group.")
                .fixedSize(horizontal: false, vertical: true)
            Form {
                ForEach($groups, id: \.part) { $group in
                    let part = group.part
                    Section {
                        Toggle(part.label, isOn: Binding(get: { enabled.contains(part) }, set: { on in
                            if on { enabled.insert(part) } else { enabled.remove(part) }
                        }))
                        if enabled.contains(part) {
                            ForEach(part.roles.indices, id: \.self) { i in
                                Picker(part.roles[i], selection: $group.joints[i]) {
                                    Text("Choose joint…").tag("")
                                    ForEach(names, id: \.self) { name in Text(name).tag(name) }
                                }
                            }
                        }
                    }
                }
            }.formStyle(.grouped)
            if let issue { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apply mapping") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 480, height: 580)
        .onAppear {
            do {
                let current = editor.activeControls
                names = try editor.game.jointNames(model: editor.game.entities[actor]?.mesh ?? "")
                groups = try editor.game.suggestCharacterRig(on: actor).map { current?.group($0.part) ?? $0 }
                let initial = current?.groups ?? groups.filter { !$0.joints.contains("") }
                enabled = Set(initial.map(\.part))
            } catch { issue = String(describing: error) }
        }
    }

    private func save() {
        let chosen = groups.filter { enabled.contains($0.part) }
        let shot = editor.controlSequence
        var saved = false
        editor.edit("Map character controls") { game in
            try game.configureCharacterRig(on: actor, sequence: shot, groups: chosen)
            saved = true
        }
        if saved { dismiss() } else { issue = editor.message }
    }
}
#endif
