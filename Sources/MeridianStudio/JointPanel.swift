#if os(macOS)
import Meridian
import SwiftUI

/// Every joint on the selected entity: six-axis joints with their live state
/// and handles, the older distance joints, and the couplings between joints.
struct JointPanel: View {
    @ObservedObject var editor: Editor
    let item: Entity
    /// What a new joint connects to. Nil is the world.
    @State private var target: String?
    @State private var targetChosen = false

    /// Shown for a dynamic body and for anything a joint already uses.
    static func shows(_ item: Entity, in game: Game) -> Bool {
        item.body?.kind == .dynamic || game.joints.values.contains { $0.a == item.id || $0.b == item.id }
            || game.bodyJoints.values.contains { $0.a == item.id || $0.b == item.id }
    }

    var body: some View {
        let joints = editor.game.joints, game = editor.game
        let names = joints.keys.filter { joints[$0]?.a == item.id || joints[$0]?.b == item.id }.sorted()
        let six = game.bodyJoints.filter { $0.value.a == item.id || $0.value.b == item.id }.keys.sorted()
        let broken = editor.physicsTools.memory.brokenJoints(of: item.id, in: game, playing: editor.playing)
        GroupPanel("Joints", "link", expanded: !names.isEmpty || !six.isEmpty) {
            ForEach(six, id: \.self) { name in
                if let joint = game.bodyJoints[name] {
                    BodyJointFields(editor: editor, name: name, joint: joint, owner: item.id)
                    Divider()
                }
            }
            ForEach(broken, id: \.self) { name in
                Label("\(name) broke", systemImage: "bolt.horizontal.circle").foregroundStyle(.red)
                    .help("The load passed its break force or torque. Stop playing to bring it back.")
            }
            ForEach(names, id: \.self) { name in
                if let link = joints[name] {
                    JointFields(editor: editor, name: name, link: link)
                    Divider()
                }
            }
            adding
            CouplingSection(editor: editor, joints: six)
        }
    }

    @ViewBuilder private var adding: some View {
        let candidates = JointAuthoring.candidates(for: item.id, in: editor.game)
        // With two objects selected, the other one is the natural partner.
        let partner = targetChosen ? target : editor.selectedIDs.first { $0 != item.id && candidates.contains($0) }
        choice("Connect to", value: partner, options: candidates, fallback: "World", labelWidth: 78) { id in
            target = id
            targetChosen = true
        }.help("The second object of a new joint. World holds it in place.")
        HStack {
            Menu("Add joint") {
                ForEach(Joint.Kind.allCases, id: \.self) { kind in
                    Button(JointAuthoring.title(kind)) { editor.addBodyJoint(kind, a: item.id, b: partner) }
                }
            }.help("Anchored halfway between the two objects, or at this object's origin, with the axis along its own X.")
            if item.body?.kind == .dynamic {
                Menu("Add rope or spring") {
                    ForEach(DistanceJoint.Mode.allCases, id: \.self) { mode in
                        Button(mode.rawValue.capitalized) {
                            let base = "\(item.id) \(mode.rawValue)"
                            var name = base, n = 1
                            while joints[name] != nil { n += 1; name = "\(base) \(n)" }
                            let joint = DistanceJoint(a: item.id, anchorB: item.position + D3(0, 2, 0), length: 2, mode: mode)
                            editor.edit { try $0.setJoint(joint, named: name) }
                        }
                    }
                }
            }
        }.controlSize(.small)
    }

    private var joints: [String: DistanceJoint] { editor.game.joints }
}

private struct JointFields: View {
    @ObservedObject var editor: Editor
    let name: String
    let link: DistanceJoint

    private func change(_ update: (inout DistanceJoint) -> Void) {
        guard var joint = editor.game.joints[name] else { return }
        update(&joint)
        if joint != link { editor.edit { try $0.setJoint(joint, named: name) } }
    }

    private func anchor(_ title: String, _ key: WritableKeyPath<DistanceJoint, D3>) -> some View {
        vector(title, link[keyPath: key]) { axis, v in change { $0[keyPath: key][axis] = v } }
    }

    var body: some View {
        let candidates = editor.game.entities.values.filter {
            $0.id != link.a && $0.fracture == nil && $0.body?.kind != .trigger && ($0.body != nil || $0.solid == true)
        }.map(\.id).sorted()
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(name).lineLimit(1).fontWeight(.medium)
                Spacer()
                GlyphButton("trash", "Disconnect joint") { editor.edit { try $0.setJoint(nil, named: name) } }
            }
            Picker("Joint type", selection: Binding(get: { link.mode }, set: { v in
                change {
                    $0.mode = v
                    if v != .rod { $0.swingDamping = nil }
                }
            })) {
                ForEach(DistanceJoint.Mode.allCases, id: \.self) { mode in Text(mode.rawValue.capitalized).tag(mode) }
            }.pickerStyle(.segmented).labelsHidden()
            Text("Body A · \(link.a)").foregroundStyle(Ink.muted).lineLimit(1)
            choice("Body B", value: link.b, options: candidates) { id in
                let first = editor.game.worldEntity(link.a)?.position ?? .zero
                let second = id.flatMap { editor.game.worldEntity($0)?.position }
                change {
                    $0.b = id
                    $0.anchorB = second == nil ? first + D3(0, $0.length, 0) : .zero
                    if let second { $0.length = max(0.001, (first - second).magnitude) }
                }
            }.help("None fixes the second anchor in world space.")
            anchor("Offset A · m", \.anchorA)
            anchor(link.b == nil ? "World anchor · m" : "Offset B · m", \.anchorB)
            number("Length · m", link.length) { v in change { $0.length = v } }
            if link.mode == .spring {
                number("Frequency · Hz", link.frequency) { v in change { $0.frequency = v } }
                number("Damping ratio", link.dampingRatio) { v in change { $0.dampingRatio = v } }
            } else if link.mode == .rod {
                number("Swing · N·m·s/rad", link.swingDamping ?? 0) { v in
                    change { $0.swingDamping = v == 0 ? nil : v }
                }.help("Viscous resistance to the rod swinging relative to body B.")
            }
            number("Break force · N", link.breakForce ?? 0) { v in change { $0.breakForce = v == 0 ? nil : v } }
                .help("Zero makes the joint unbreakable.")
            number("Wire radius · m", Double(link.wireRadius ?? 0)) { v in change { $0.wireRadius = v == 0 ? nil : Float(v) } }
                .help("Zero hides the connection.")
            if link.b != nil {
                Toggle("Connected bodies collide", isOn: Binding(get: { link.collideConnected },
                    set: { v in change { $0.collideConnected = v } }))
            }
        }.controlSize(.small)
    }
}

private extension D3 {
    var magnitude: Double { (self * self).sum().squareRoot() }
}
#endif
