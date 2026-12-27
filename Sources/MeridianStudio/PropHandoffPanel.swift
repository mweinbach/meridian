#if os(macOS)
import SwiftUI
import Meridian

extension Editor {
    func applyHandoff(_ plan: PropHandoff, prop: String, recapture: Bool = false) {
        let name = sequenceName
        edit("Hand off \(prop)") { game in
            try game.setPropHandoff(plan, on: prop, in: name, recapture: recapture)
        }
    }

    func clearHandoff(_ prop: String, keepKeys: Bool) {
        let name = sequenceName
        edit(keepKeys ? "Detach handoff source" : "Remove handoff") { game in
            try game.removePropHandoff(on: prop, in: name, keepKeys: keepKeys)
        }
    }
}

struct PropHandoffPanel: View {
    @ObservedObject var editor: Editor
    let shot: Cutscene
    @State private var selected: String?

    var body: some View {
        let props = editor.game.entities.values.filter { $0.parent == nil && $0.body?.kind == .dynamic }.map(\.id).sorted()
        let prop = selected ?? (shot.handoffs ?? [:]).keys.sorted().first
        GroupPanel("Prop handoff", "hand.raised.fingers.spread", expanded: shot.handoffs?.isEmpty == false) {
            choice("Prop", value: prop, options: props, optional: false) { selected = $0 }
            if let prop, props.contains(prop) {
                let actors = editor.game.entities.values.filter { entity in
                    editor.game.model(entity.mesh)?.jointNames.isEmpty == false
                }.map(\.id).sorted()
                HandoffForm(editor: editor, prop: prop, actors: actors, shot: shot).id(prop)
            } else {
                Text("Choose a dynamic prop and two rigged actors. Place the prop at its resting spot before picking it up.")
                    .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.controlSize(.small)
    }
}

private struct HandoffForm: View {
    @ObservedObject var editor: Editor
    let prop: String
    let actors: [String]
    let shot: Cutscene
    @State private var plan: PropHandoff

    init(editor: Editor, prop: String, actors: [String], shot: Cutscene) {
        self.editor = editor
        self.prop = prop
        self.actors = actors
        self.shot = shot
        let unit = max(1, shot.duration / 4)
        let ramp = max(1, min(6, unit / 2))
        func window(_ n: Int) -> ContactWindow { ContactWindow(tick: n * unit, lead: ramp, trail: ramp) }
        _plan = State(initialValue: shot.handoffs?[prop] ?? PropHandoff(
            giver: HandGrip(actor: actors.first ?? "", joint: ""),
            receiver: HandGrip(actor: actors.dropFirst().first ?? "", joint: ""),
            pickUp: window(1), handOff: window(2), letGo: window(3)))
    }

    var body: some View {
        let saved = shot.handoffs?[prop]
        VStack(alignment: .leading, spacing: 8) {
            grip("Giver", $plan.giver)
            grip("Receiver", $plan.receiver)
            Toggle("Set transfer point", isOn: Binding(get: { plan.meeting != nil }, set: { enabled in
                plan.meeting = enabled ? editor.game.entities[prop]?.position : nil
            }))
            if let meeting = plan.meeting {
                vector("Prop at handoff · world m", meeting) { axis, value in plan.meeting?[axis] = value }
            }
            Text("Contact tick · approach · withdrawal").font(.caption).foregroundStyle(Ink.muted)
            event("Pick up", $plan.pickUp)
            event("Handoff", $plan.handOff)
            event("Let go", $plan.letGo)
            Button(saved == nil ? "Create handoff" : "Apply and keep contacts") {
                editor.applyHandoff(plan, prop: prop)
            }.disabled(plan.giver.joint.isEmpty || plan.receiver.joint.isEmpty || plan.giver.actor == plan.receiver.actor)
            if saved != nil {
                Button("Recapture from animation") { editor.applyHandoff(plan, prop: prop, recapture: true) }
                HStack {
                    Button("Remove") { editor.clearHandoff(prop, keepKeys: false) }
                    Button("Detach and keep keys") { editor.clearHandoff(prop, keepKeys: true) }
                }
                Text("Apply replaces this prop’s motion and physics keys. Detach before editing those keys directly.")
                    .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.onChange(of: saved) { _, updated in
            if let updated { plan = updated }
        }
    }

    @ViewBuilder private func grip(_ title: String, _ hand: Binding<HandGrip>) -> some View {
        let h = hand.wrappedValue
        let joints = editor.game.entities[h.actor].flatMap { editor.game.model($0.mesh) }?.jointNames ?? []
        choice(title, value: h.actor.isEmpty ? nil : h.actor, options: actors, optional: false) { id in
            if let id, id != h.actor { hand.wrappedValue = HandGrip(actor: id, joint: "") }
        }
        choice("Wrist", value: h.joint.isEmpty ? nil : h.joint, options: joints, optional: false) {
            hand.wrappedValue.joint = $0 ?? ""
        }
        choice("IK root", value: h.root, options: joints, fallback: "Move wrist directly") { hand.wrappedValue.root = $0 }
        vector("\(title) grip · prop axes, m", h.offset ?? .zero) { axis, value in
            var offset = hand.wrappedValue.offset ?? .zero
            offset[axis] = value
            hand.wrappedValue.offset = offset
        }
    }

    private func event(_ label: String, _ window: Binding<ContactWindow>) -> some View {
        HStack(spacing: 4) {
            Button(label) { window.wrappedValue.tick = editor.sequenceTick }
                .help("Set \(label) at tick \(editor.sequenceTick)").frame(width: 62, alignment: .leading)
            field("Tick", window.tick)
            field("Approach", window.lead)
            field("Withdraw", window.trail)
        }
    }

    private func field(_ title: String, _ value: Binding<Int>) -> some View {
        NumberField(value: Double(value.wrappedValue), fieldLabel: title) { n in
            if let ticks = Int(exactly: n.rounded()) { value.wrappedValue = ticks }
        }
    }
}
#endif
