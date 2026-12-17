#if os(macOS)
import Meridian
import SwiftUI

/// Rules for coupling two joints: which axis of each to tie, and where a
/// pulley's cord starts.
enum CouplingAuthoring {
    /// The axis a coupling ties by default: the twist if it moves, otherwise
    /// the first axis that is not locked.
    static func axis(of joint: Joint) -> String? {
        if joint.angular[0].motion != .locked { return "twist" }
        return Joint.axisNames.first { joint[axis: $0]?.motion != .locked }
    }

    /// Joints that have an axis to couple. A ragdoll's own joints are left
    /// out: they belong to the ragdoll and would crowd the list.
    static func couplable(in game: Game) -> [String] {
        let limbs = Set(game.ragdolls.values.flatMap { $0.bones.compactMap(\.link) })
        return game.bodyJoints.filter { !limbs.contains($0.key) && axis(of: $0.value) != nil }.keys.sorted()
    }

    /// A gear holds the two rates in ratio; a pulley starts taut at the two
    /// joints' present positions, so nothing jumps when it is added.
    static func make(_ kind: JointCoupling.Kind, a: String, b: String, ratio: Double, in game: Game) throws -> JointCoupling {
        guard let first = game.bodyJoints[a], let second = game.bodyJoints[b],
              let axisA = axis(of: first), let axisB = axis(of: second)
        else { throw JointError("Both joints need an axis that is not locked") }
        var length: Double?
        if kind == .pulley {
            func value(_ joint: String, _ axis: String) -> Double {
                game.jointState(named: joint)?.axes.first { $0.name == axis }?.value ?? 0
            }
            length = value(a, axisA) + ratio * value(b, axisB)
        }
        return JointCoupling(kind, a: a, axisA: axisA, b: b, axisB: axisB, ratio: ratio, length: length)
    }
}

extension Editor {
    @discardableResult func addCoupling(_ kind: JointCoupling.Kind, a: String, b: String, ratio: Double = 1) -> String? {
        var made: String?
        edit("Couple joints") { game in
            let name = JointAuthoring.freeName("\(a) \(kind.rawValue)", in: game)
            try game.setCoupling(try CouplingAuthoring.make(kind, a: a, b: b, ratio: ratio, in: game), named: name)
            made = name
        }
        return made
    }

    func changeCoupling(_ name: String, _ change: (inout JointCoupling) -> Void) {
        guard var coupling = game.couplings[name] else { return }
        let before = coupling
        change(&coupling)
        guard coupling != before else { return }
        edit("Edit coupling", coalesce: "coupling:\(name)") { try $0.setCoupling(coupling, named: name) }
    }

    func removeCoupling(_ name: String) { edit("Remove coupling") { try $0.setCoupling(nil, named: name) } }
}

/// Couplings that tie one of the entity's joints to another joint: a gear
/// holds their speeds in ratio, a pulley is a cord that only pulls.
struct CouplingSection: View {
    @ObservedObject var editor: Editor
    let joints: [String]
    @State private var other: String?
    @State private var kind = JointCoupling.Kind.gear

    var body: some View {
        let couplings = editor.game.couplings.filter { joints.contains($0.value.a) || joints.contains($0.value.b) }
        let own = joints.filter { CouplingAuthoring.couplable(in: editor.game).contains($0) }
        if !couplings.isEmpty || !own.isEmpty {
            Text("Couplings").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.muted).padding(.top, 4)
        }
        ForEach(couplings.keys.sorted(), id: \.self) { name in
            if let coupling = couplings[name] { row(name, coupling) }
        }
        if let first = own.first {
            let others = CouplingAuthoring.couplable(in: editor.game).filter { $0 != first }
            if !others.isEmpty {
                let partner = other.flatMap { others.contains($0) ? $0 : nil } ?? others[0]
                choice("Couple with", value: partner, options: others, optional: false, labelWidth: 78) { other = $0 }
                HStack {
                    Picker("Coupling", selection: $kind) {
                        Text("Gear").tag(JointCoupling.Kind.gear)
                        Text("Pulley").tag(JointCoupling.Kind.pulley)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 130)
                    Spacer()
                    Button("Couple") { editor.addCoupling(kind, a: first, b: partner) }
                }.controlSize(.small)
                    .help("Gear: the two turn in a fixed ratio, opposite ways for a positive ratio. Pulley: a cord that only pulls.")
            }
        }
    }

    private func row(_ name: String, _ coupling: JointCoupling) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(name).fontWeight(.medium).lineLimit(1)
                Spacer()
                GlyphButton("trash", "Remove coupling") { editor.removeCoupling(name) }
            }
            Text("\(coupling.kind == .gear ? "Gear" : "Pulley") · \(coupling.a) \(coupling.axisA) with \(coupling.b) \(coupling.axisB)")
                .font(.system(size: 11)).foregroundStyle(Ink.muted).lineLimit(2)
            number("Ratio", coupling.ratio) { v in editor.changeCoupling(name) { $0.ratio = v } }
                .help("How far the second joint moves for each unit of the first. Negative turns them the same way.")
            if coupling.kind == .pulley {
                number("Cord length", coupling.length ?? 0) { v in editor.changeCoupling(name) { $0.length = v } }
            }
            if editor.playing, let state = editor.game.couplingState(named: name) {
                Text(String(format: "Load %.3g", state.load)).font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
            }
        }.controlSize(.small)
    }
}
#endif
