#if os(macOS)
import Foundation
import Meridian
import SwiftUI

extension Inspector {
    @ViewBuilder
    func wearableResponse(_ value: WearableResponse?, solids: Bool,
                          update: @escaping (WearableResponse?) -> Void) -> some View {
        Toggle("Swept contacts", isOn: Binding(get: { value != nil }, set: { enabled in
            update(enabled ? WearableResponse() : nil)
        }))
        .help("Follow moving folds, apply friction and transfer a limited impulse to dynamic props.")
        if let value {
            slider("Gap · mm", value.clearance * 1000, maximum: 20) { mm in
                var edit = value
                edit.clearance = mm / 1000
                update(edit)
            }
            slider("Friction", value.friction, maximum: 2) { friction in
                var edit = value
                edit.friction = friction
                update(edit)
            }
            slider("mN·s / tick", value.impulseLimit * 1000, maximum: 250) { budget in
                var edit = value
                edit.impulseLimit = budget / 1000
                update(edit)
            }.disabled(!solids).help("Total prop impulse per tick. Set to zero for one-way contact.")
            if !solids {
                Text("Enable World collisions to push dynamic props.").font(.caption).foregroundStyle(Ink.muted)
            }
            if let id = editor.entity?.id, let stats = editor.game.wearableContacts(for: id) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Last tick · \(stats.body) body · \(stats.fabric) fabric · \(stats.solids) world")
                    Text(String(format: "%d sweeps · %.1f mm peak · %.4f N·s", stats.sweeps,
                                Double(stats.maxCorrection) * 1000, stats.impulse))
                    if stats.limited > 0 || stats.truncated > 0 {
                        Text("Limited impulses \(stats.limited) · Query limits \(stats.truncated)")
                            .foregroundStyle(.orange)
                    }
                }.font(.caption.monospacedDigit()).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
