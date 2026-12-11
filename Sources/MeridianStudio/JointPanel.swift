#if os(macOS)
import Meridian
import SwiftUI

struct JointPanel: View {
    @ObservedObject var editor: Editor
    let item: Entity

    var body: some View {
        let joints = editor.game.joints
        let names = joints.keys.filter { joints[$0]?.a == item.id || joints[$0]?.b == item.id }.sorted()
        GroupPanel("Joints", "link", expanded: !names.isEmpty) {
            ForEach(names, id: \.self) { name in
                if let link = joints[name] {
                    JointFields(editor: editor, name: name, link: link)
                    Divider()
                }
            }
            if item.body?.kind == .dynamic {
                Menu("Add joint") {
                    ForEach(DistanceJoint.Mode.allCases, id: \.self) { mode in
                        Button(mode.rawValue.capitalized) {
                            let base = "\(item.id) \(mode.rawValue)"
                            var name = base, n = 1
                            while joints[name] != nil { n += 1; name = "\(base) \(n)" }
                            let joint = DistanceJoint(a: item.id, anchorB: item.position + D3(0, 2, 0), length: 2, mode: mode)
                            editor.edit { try $0.setJoint(joint, named: name) }
                        }
                    }
                }.controlSize(.small)
            }
        }
    }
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
