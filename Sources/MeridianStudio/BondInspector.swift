#if os(macOS)
import Foundation
import Meridian
import SwiftUI

/// The same material is applied to a single support and to a whole set of cut faces.
struct BondMaterialFields: View {
    let material: BondMaterial?
    let change: (BondMaterial?) -> Void

    private func field(_ title: String, _ key: WritableKeyPath<BondMaterial, Double>) -> some View {
        number(title, (material ?? BondMaterial())[keyPath: key]) { value in
            guard var next = material else { return }
            next[keyPath: key] = value
            change(next)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("Progressive damage", isOn: Binding(get: { material != nil }, set: { change($0 ? BondMaterial() : nil) }))
                .help("Uses the force or torque rating above. Smaller loads can cause yielding and fatigue.")
            if material != nil {
                field("Endurance · fraction", \.endurance)
                field("Yield · fraction", \.yieldPoint)
                field("Plastic rate · /s", \.plasticRate)
                field("Fatigue rate · /s", \.fatigueRate)
                field("Stress recovery · /s", \.recovery)
                field("Yield travel · m", \.yieldTravel)
                field("Impact energy · J", \.impactEnergy)
            }
        }
    }
}

struct BondInspector: View {
    @ObservedObject var editor: Editor
    let name: String

    /// A test cut during Play belongs to that simulation. Outside Play it
    /// changes the authored scene and gets the usual undo record.
    private func perform(_ title: String, _ action: (Game) throws -> Void) {
        if editor.playing {
            do { try action(editor.game) }
            catch { editor.message = String(describing: error) }
        } else {
            editor.edit(title, action)
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            if let joint = editor.game.bodyJoints[name] {
                let history = joint.bondDamage ?? BondDamage()
                VStack(alignment: .leading, spacing: 4) {
                    if let tick = history.failedTick, let cause = history.cause {
                        Text("Failed · \(cause.rawValue) · tick \(tick)").foregroundStyle(.red).fontWeight(.semibold)
                    } else {
                        Text(String(format: "Load %.0f%%   Stress %.0f%%", history.load * 100, history.stress * 100))
                        ProgressView(value: history.damage).tint(history.damage >= 0.5 ? .red : .orange)
                    }
                    Text(String(format: "Plastic %.1f%%   Fatigue %.1f%%", history.plastic * 100, history.fatigue * 100))
                    let detached = editor.game.unsupportedFragments
                    if let loose = detached.first(where: { $0 == joint.a || $0 == joint.b }) {
                        Text("\(loose) has no anchored path").foregroundStyle(.orange)
                    }
                    HStack {
                        Button("Cut support") {
                            perform("Cut support \(name)") { try $0.cutBond(named: name) }
                        }.disabled(history.failed)
                        Button("Reset bond") {
                            perform("Reset bond \(name)") { try $0.resetBond(named: name) }
                        }.help("Clear wear and reconnect in the current pose. Stop Play to restore the scene.")
                    }
                }.font(.system(size: 11)).monospacedDigit()
            }
        }
    }
}
#endif
