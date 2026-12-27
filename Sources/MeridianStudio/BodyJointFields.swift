#if os(macOS)
import Meridian
import SwiftUI

/// One six-axis joint in the joint panel: its name, what it connects, its
/// live state while playing, and its anchor, axis, six axes and breaking load.
struct BodyJointFields: View {
    @ObservedObject var editor: Editor
    let name: String
    let joint: Joint
    /// The entity whose inspector shows the joint.
    let owner: String
    @State private var open = false

    private var handled: Bool { editor.physicsTools.joint == name }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Entry(value: name, numeric: false, fieldLabel: "Joint name") { editor.renameBodyJoint(name, to: $0) }
                    .frame(height: 22)
                GlyphButton("move.3d", handled ? "Hide the anchor and axis handles" : "Show the anchor and axis handles in the viewport",
                            active: handled) {
                    editor.physicsTools.joint = handled ? nil : name
                }
                GlyphButton("trash", "Remove joint") { editor.removeBodyJoint(name) }
            }
            Text("\(JointAuthoring.title(joint.kind)) · \(joint.a) to \(joint.b ?? "the world")")
                .font(.system(size: 11)).foregroundStyle(Ink.muted).lineLimit(2)
            if editor.playing && joint.bondDamage?.failed != true { JointLive(editor: editor, name: name) }
            if joint.bond != nil { BondInspector(editor: editor, name: name) }
            DisclosureGroup("Settings", isExpanded: $open) { settings.padding(.top, 5) }
        }.controlSize(.small)
    }

    @ViewBuilder private var settings: some View {
        let game = editor.game
        VStack(alignment: .leading, spacing: 7) {
            if let frame = JointAuthoring.frame(joint, side: false, in: game) {
                vector("Anchor · m (world)", frame.position) { axis, value in
                    var point = frame.position
                    point[axis] = value
                    editor.moveJointAnchor(name, to: point)
                }.help("Where the two objects are joined. Drag the ring in the viewport to move it.")
                vector("Axis direction (world)", frame.rotation.rotate(D3(1, 0, 0))) { axis, value in
                    var direction = frame.rotation.rotate(D3(1, 0, 0))
                    direction[axis] = value
                    editor.turnJointAxis(name, to: direction)
                }.help("The hinge pin, the slider's rail or the twist axis. Drag the axis tip in the viewport to turn it.")
            }
            ForEach(Joint.axisNames, id: \.self) { axis in
                if let entry = joint[axis: axis] { JointAxisFields(editor: editor, joint: name, axis: axis, entry: entry) }
            }
            number("Breaks above · N", joint.breakForce ?? 0) { value in
                editor.changeBodyJoint(name) { $0.breakForce = value <= 0 ? nil : value }
            }.help("The joint comes apart when the force it carries passes this. Zero never breaks.")
            number("Breaks above · N·m", joint.breakTorque ?? 0) { value in
                editor.changeBodyJoint(name) { $0.breakTorque = value <= 0 ? nil : value }
            }.help("The joint comes apart when the torque it carries passes this. Zero never breaks.")
            if joint.kind == .fixed && (joint.bond != nil || joint.breakForce != nil || joint.breakTorque != nil) {
                BondMaterialFields(material: joint.bond) { next in
                    editor.changeBodyJoint(name) { $0.bond = next }
                }
            }
            if joint.b != nil {
                Toggle("Joined objects collide", isOn: Binding(get: { joint.collideConnected }, set: { on in
                    editor.changeBodyJoint(name) { $0.collideConnected = on }
                })).help("Off lets the two objects overlap where they are joined.")
            }
        }
    }
}

/// The joint's state, refreshed ten times a second while the scene plays.
struct JointLive: View {
    @ObservedObject var editor: Editor
    let name: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let readout = readout
            VStack(alignment: .leading, spacing: 3) {
                if readout.broken {
                    Label("Broken", systemImage: "bolt.horizontal.circle").foregroundStyle(.red).fontWeight(.semibold)
                }
                ForEach(readout.rows, id: \.axis) { row in
                    HStack {
                        Text(row.axis).foregroundStyle(Ink.muted)
                        Spacer()
                        Text("\(row.value)  ·  \(row.load)").monospacedDigit()
                        if let stop = row.stop { Text(stop).foregroundStyle(Ink.gold) }
                    }
                }
                if !readout.broken {
                    Text("Carries \(readout.force) and \(readout.torque)").foregroundStyle(Ink.muted).monospacedDigit()
                }
                if let strain = readout.strain, let text = readout.strainText {
                    ProgressView(value: min(1, strain)).tint(strain >= 0.8 ? .red : Ink.mint)
                    Text(text).foregroundStyle(strain >= 0.8 ? .red : Ink.muted)
                }
            }.font(.system(size: 11))
        }
    }

    private var readout: JointReadout {
        editor.physicsTools.memory.observe(editor.game, playing: editor.playing)
        return editor.game.jointState(named: name).map(JointReadout.init) ?? .broke
    }
}
#endif
