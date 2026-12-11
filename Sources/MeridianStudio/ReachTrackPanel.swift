#if os(macOS)
import Meridian
import SwiftUI

struct ReachTrackPanel: View {
    @ObservedObject var editor: Editor
    let actor: String
    let joints: [String]
    @State private var selected = 0
    @State private var draft: Chain?

    private struct Chain {
        var index: Int?
        var root, joint, end: String?
    }

    var body: some View {
        let tracks = editor.sequence?.reaches?[actor] ?? []
        GroupPanel("Limb reaches", "hand.raised", expanded: !tracks.isEmpty) {
            HStack {
                Text(actor).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Add reach") { draft = Chain() }
                    .disabled(tracks.count >= ReachTrack.maximumPerActor || draft != nil)
            }
            if let draft {
                chainFields(draft, count: tracks.count)
            } else if !tracks.isEmpty {
                let i = min(selected, tracks.count - 1)
                let track = tracks[i]
                HStack {
                    Picker("Reach", selection: Binding(get: { i }, set: { selected = $0 })) {
                        ForEach(tracks.indices, id: \.self) { n in
                            Text("\(n + 1)  ·  \(tracks[n].end)").tag(n)
                        }
                    }.labelsHidden().lineLimit(1)
                    GlyphButton("pencil", "Change the three joints") {
                        draft = Chain(index: i, root: track.root, joint: track.joint, end: track.end)
                    }
                    GlyphButton("minus.circle", "Remove this reach") { editor.removeReach(i, on: actor) }
                }
                targetFields(track, at: i)
                weightFields(track, at: i)
            } else {
                Text("Guide a hand or foot to a point in the scene or to a moving object.")
                    .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.controlSize(.small)
    }

    @ViewBuilder private func chainFields(_ chain: Chain, count: Int) -> some View {
        Text("Choose three connected joints, such as upper arm, forearm and hand.")
            .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        choice("Root", value: chain.root, options: joints, optional: false) { draft?.root = $0 }
        choice("Bend", value: chain.joint, options: joints, optional: false) { draft?.joint = $0 }
        choice("Tip", value: chain.end, options: joints, optional: false) { draft?.end = $0 }
        HStack {
            Button("Cancel") { draft = nil }
            Spacer()
            Button("Apply joints") {
                guard let root = chain.root, let joint = chain.joint, let end = chain.end,
                      editor.bindReach(on: actor, index: chain.index, root: root, joint: joint, end: end) else { return }
                selected = chain.index ?? count
                draft = nil
            }.disabled(Set([chain.root, chain.joint, chain.end].compactMap { $0 }).count < 3)
        }
    }

    @ViewBuilder private func targetFields(_ track: ReachTrack, at index: Int) -> some View {
        choice("Anchor", value: track.anchor, options: editor.game.entities.keys.sorted()) { name in
            guard name != track.anchor else { return }
            editor.updateReach(index, on: actor) { current in
                if name == nil || current.anchor == nil {
                    current.target = name == nil ? editor.game.jointPosition(current.end, on: actor) : nil
                    current.pole = nil
                }
                current.anchor = name
            }
        }.help("Switching between world and anchor space resets the target and bend hint. Choose None for a world point.")
        let anchored = track.anchor != nil
        vector(anchored ? "Target offset · m" : "World target · m", track.target ?? .zero) { axis, value in
            editor.updateReach(index, on: actor) {
                var goal = $0.target ?? .zero
                goal[axis] = value
                $0.target = goal
            }
        }
        Toggle("Guide the bend", isOn: Binding(get: { track.pole != nil }, set: { on in
            editor.updateReach(index, on: actor) {
                $0.pole = on ? (anchored ? D3(0, 0.25, 0) : editor.game.jointPosition($0.joint, on: actor)) : nil
            }
        })).help("Set a pole to control which way the elbow or knee bends.")
        if let pole = track.pole {
            vector(anchored ? "Pole offset · m" : "World pole · m", pole) { axis, value in
                editor.updateReach(index, on: actor) { $0.pole?[axis] = value }
            }
        }
    }

    @ViewBuilder private func weightFields(_ track: ReachTrack, at index: Int) -> some View {
        let tick = editor.sequenceTick
        let key = track.keys.first { $0.tick == tick }
        HStack {
            Menu("Weight keys  ·  \(track.keys.count)") {
                ForEach(track.keys, id: \.tick) { key in
                    Button("Tick \(key.tick)  ·  \(Int((100 * key.weight).rounded()))%") {
                        editor.focusViewport()
                        editor.sequenceTick = key.tick
                    }
                }
            }
            GlyphButton("plus", "Add a weight key at tick \(tick)") {
                editor.keyReach(index, on: actor, weight: 1)
            }.disabled(key != nil || track.keys.count >= 4096)
            GlyphButton("minus", "Remove the weight key at tick \(tick)") {
                editor.keyReach(index, on: actor, weight: nil)
            }.disabled(key == nil || tick == 0)
        }
        if let key {
            number("Weight · %", Double(key.weight) * 100) { value in
                editor.keyReach(index, on: actor, weight: Float(value / 100))
            }
            choice("Curve", value: (key.interpolation ?? .smooth).rawValue,
                   options: Interpolation.allCases.map(\.rawValue), optional: false) { name in
                editor.updateReach(index, on: actor) { current in
                    if let i = current.keys.firstIndex(where: { $0.tick == tick }) {
                        current.keys[i].interpolation = name.flatMap(Interpolation.init(rawValue:))
                    }
                }
            }
        }
    }
}
#endif
