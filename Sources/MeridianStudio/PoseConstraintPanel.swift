#if os(macOS)
import Meridian
import SwiftUI

/// Chain IK, aim, copy-transform and rotation-limit constraints of the edited stack.
struct PoseConstraintPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let list = editor.editedStack.constraints ?? []
        ForEach(list.indices, id: \.self) { i in constraint(i, list[i]) }
        HStack(spacing: 6) {
            Menu("Add") {
                ForEach(PoseConstraintKind.allCases, id: \.self) { kind in Button(kind.title) { editor.addPoseConstraint(kind) } }
            }.fixedSize().disabled(editor.editedBones.isEmpty).help("Constrain the active bone; rotation limits take every selected bone")
            Spacer()
            Button("Bake to keys", action: editor.bakePoseConstraints).disabled(list.isEmpty)
                .help("Replace joint constraints with keys holding their result")
        }.controlSize(.small)
    }

    @ViewBuilder private func constraint(_ i: Int, _ c: PoseConstraint) -> some View {
        let joints = editor.presentedRig()?.names ?? []
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Text(c.kind.title).font(.system(size: 11, weight: .semibold))
                Text(c.joint.map(PoseLane.short) ?? "").foregroundStyle(Ink.muted).lineLimit(1)
                Spacer()
                if c.joint != nil, c.target?.offset != nil {
                    GlyphButton("scope", "Move the target to the bone as posed now") { editor.snapConstraintTarget(i) }
                }
                GlyphButton("trash", "Remove constraint") { editor.removePoseConstraint(i) }
            }
            HStack(spacing: 6) {
                Text("Influence").foregroundStyle(Ink.muted).frame(width: 60, alignment: .leading)
                let value = c.influence?.value(at: editor.stackTick) ?? 1
                Slider(value: Binding(get: { value }, set: { editor.setConstraintInfluence(i, $0) }), in: 0...1) { changing in
                    if changing { editor.beginGesture() } else { editor.finishGesture() }
                }.controlSize(.small).accessibilityLabel("Influence")
                Text(String(format: "%.2f", value)).font(.system(size: 11, design: .monospaced)).frame(width: 36)
                WeightKey(keyed: (c.influence?.keys.count ?? 0) > 1, hint: "Key the influence at the playhead") { editor.setConstraintInfluence(i, value, key: true) }
            }
            switch c.kind {
            case .chain:
                choice("Root", value: c.root, options: c.joint.map { editor.presentedRig()?.ancestors(of: $0) ?? [] } ?? [], optional: false) { root in
                    editor.updatePoseConstraint(i, "Chain root") { $0.root = root }
                }
                target(i, c)
                Toggle("Pole", isOn: Binding(get: { c.pole != nil }, set: { on in
                    let rig = editor.presentedRig()
                    let chain = c.joint.flatMap { tip in c.root.map { root in (rig?.ancestors(of: tip) ?? []).reversed().drop { $0 != root } + [tip] } } ?? []
                    let pole = Editor.bendPole(chain.compactMap { rig?[$0] })
                    editor.updatePoseConstraint(i, on ? "Add pole" : "Remove pole") { $0.pole = on ? pole.map { PoseTarget(offset: $0) } : nil }
                })).disabled(c.pole == nil && c.root == c.joint)
                number("Iterations", Double(c.iterations ?? 16)) { v in editor.updatePoseConstraint(i, "Iterations") { $0.iterations = min(64, max(1, Int(v))) } }
            case .aim:
                target(i, c)
            case .copyTransform:
                target(i, c)
                HStack {
                    Toggle("Location", isOn: Binding(get: { c.position != false }, set: { on in editor.updatePoseConstraint(i, "Copy location") { $0.position = on ? nil : false } }))
                    Toggle("Rotation", isOn: Binding(get: { c.rotation != false }, set: { on in editor.updatePoseConstraint(i, "Copy rotation") { $0.rotation = on ? nil : false } }))
                }
            case .limitRotation:
                ForEach((c.limits ?? []).indices, id: \.self) { n in limit(i, n, c.limits![n]) }
                choice("Add", value: nil, options: joints.filter { j in !(c.limits ?? []).contains { $0.joint == j } }, fallback: "Bone…") { joint in
                    guard let joint else { return }
                    editor.updatePoseConstraint(i, "Limit \(PoseLane.short(joint))") {
                        $0.limits = ($0.limits ?? []) + [JointLimit(joint: joint, min: [-.pi / 4, -.pi / 4, -.pi / 4], max: [.pi / 4, .pi / 4, .pi / 4])]
                    }
                }
            }
        }.padding(8).well()
    }

    /// A point target, or a joint of this or another entity.
    @ViewBuilder private func target(_ i: Int, _ c: PoseConstraint) -> some View {
        let joints = editor.presentedRig()?.names ?? []
        let entities = editor.game.entities.keys.sorted().filter { $0 != editor.posed?.entity }
        choice("Target", value: c.target?.joint.map(PoseLane.short) ?? c.target?.entity ?? "Point", options: ["Point"] + joints.map(PoseLane.short) + entities, optional: false) { pick in
            guard let pick else { return }
            editor.updatePoseConstraint(i, "Constraint target") { constraint in
                if pick == "Point" { constraint.target = PoseTarget(offset: editor.presentedRig()?[constraint.joint ?? ""]?.tail ?? .zero) }
                else if let joint = joints.first(where: { PoseLane.short($0) == pick }) { constraint.target = PoseTarget(joint: joint) }
                else { constraint.target = PoseTarget(entity: pick) }
            }
        }
        if let point = c.target?.offset, c.target?.entity == nil, c.target?.joint == nil {
            vector("Point · world", point) { axis, v in
                var p = point; p[axis] = v
                editor.updatePoseConstraint(i, "Constraint target") { $0.target?.offset = p }
            }
        }
    }

    @ViewBuilder private func limit(_ i: Int, _ n: Int, _ l: JointLimit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(PoseLane.short(l.joint)).font(.system(size: 11, weight: .medium))
                Spacer()
                GlyphButton("xmark", "Remove limit") {
                    editor.updatePoseConstraint(i, "Remove limit") { c in c.limits?.remove(at: n); if c.limits?.isEmpty == true { c.limits = nil } }
                }
            }
            ForEach(0..<3, id: \.self) { axis in
                HStack(spacing: 5) {
                    Text(["Yaw", "Pitch", "Roll"][axis]).font(.system(size: 10)).foregroundStyle(Ink.axes[axis]).frame(width: 34, alignment: .leading)
                    NumberField(value: (l.min[axis] * 180 / .pi).rounded(), fieldLabel: "Minimum °") { v in set(i, n, axis, min: v) }
                    NumberField(value: (l.max[axis] * 180 / .pi).rounded(), fieldLabel: "Maximum °") { v in set(i, n, axis, max: v) }
                }
            }
        }
    }

    private func set(_ i: Int, _ n: Int, _ axis: Int, min low: Double? = nil, max high: Double? = nil) {
        editor.updatePoseConstraint(i, "Rotation limit") { c in
            guard var l = c.limits?[safe: n] else { return }
            if let low { l.min[axis] = Swift.min(Swift.max(-360, low), l.max[axis] * 180 / .pi) * .pi / 180 }
            if let high { l.max[axis] = Swift.max(Swift.min(360, high), l.min[axis] * 180 / .pi) * .pi / 180 }
            c.limits?[n] = l
        }
    }
}
#endif
