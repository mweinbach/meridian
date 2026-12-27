#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    func changeMixer(_ label: String, _ change: (inout EditAudioMix) -> Void) {
        updateEdit(label) { edit in
            var cut = edit, mix = edit.audioMix ?? EditAudioMix()
            change(&mix)
            cut.audioMix = mix
            return cut
        }
    }

    func changeStrip(_ name: String, _ change: (inout EditAudioBus) -> Void) {
        updateEdit("Mix \(name)") { edit in
            var cut = edit
            cut.changeStrip(name, change)
            return cut
        }
    }

    /// Keep routes valid in the same undo item as the rename or removal.
    func replaceBus(_ old: String, with name: String?) {
        updateEdit(name == nil ? "Remove audio bus" : "Rename audio bus") { edit in
            guard var mix = edit.audioMix, let index = mix.buses.firstIndex(where: { $0.name == old }) else { return edit }
            var cut = edit
            if let name { mix.buses[index].name = name }
            else {
                guard mix.buses.count > 1 else { return edit }
                mix.buses.remove(at: index)
            }
            if mix.defaultBus == old { mix.defaultBus = name ?? mix.buses[0].name }
            cut.audioMix = mix
            for i in (edit.audioTracks ?? []).indices {
                guard var track = edit.audioTracks?[i] else { continue }
                if track.bus == old { track.bus = name }
                if track.send?.bus == old {
                    if let name { track.send?.bus = name } else { track.send = nil }
                }
                if track.send?.bus == (track.bus ?? mix.defaultBus) { track.send = nil }
                cut.audioTracks?[i] = track
            }
            return cut
        }
    }

    func setDefaultBus(_ name: String) {
        updateEdit("Route scene sound") { edit in
            var cut = edit
            cut.audioMix?.defaultBus = name
            for i in (edit.audioTracks ?? []).indices {
                if let track = edit.audioTracks?[i], track.bus == nil, track.send?.bus == name {
                    cut.audioTracks?[i].send = nil
                }
            }
            return cut
        }
    }

    func removeMixer() {
        updateEdit("Remove mixer and routing") { edit in
            var cut = edit
            cut.audioMix = nil
            for i in (edit.audioTracks ?? []).indices {
                cut.audioTracks?[i].bus = nil
                cut.audioTracks?[i].send = nil
            }
            return cut
        }
    }
}

private extension Edit {
    mutating func changeStrip(_ name: String, _ change: (inout EditAudioBus) -> Void) {
        guard var mix = audioMix else { return }
        if name == EditAudioMix.masterName { change(&mix.master) }
        else if let index = mix.buses.firstIndex(where: { $0.name == name }) { change(&mix.buses[index]) }
        audioMix = mix
    }
}

/// Gain on individual clips already has a waveform lane. The other mixer
/// lanes share the same key editor and the document's drag transaction.
struct MixAutomation: View {
    enum Lane {
        case clipPan(Int), pan(String), gain(String)

        var isGain: Bool {
            if case .gain = self { return true }
            return false
        }

        func set(_ curve: Curve?, in edit: inout Edit) {
            switch self {
            case .clipPan(let i):
                if edit.audioTracks?.indices.contains(i) == true { edit.audioTracks?[i].panCurve = curve }
            case .pan(let bus): edit.changeStrip(bus) { $0.panCurve = curve }
            case .gain(let bus): edit.changeStrip(bus) { $0.gainCurve = curve }
            }
        }
    }

    let editor: Editor
    let lane: Lane
    let curve: Curve?
    let duration: Double
    @State private var start: Edit?

    private func set(_ next: Curve?) {
        editor.updateEdit("Edit mixer automation") { edit in
            var cut = edit
            lane.set(next, in: &cut)
            return cut
        }
    }

    var body: some View {
        Toggle(lane.isGain ? "Gain Curve" : "Pan Curve", isOn: Binding(
            get: { curve != nil },
            set: { on in
                let value: Double = lane.isGain ? 1 : 0
                set(on ? Curve(keys: [
                    CurveKey(tick: 0, value: value, interpolation: .linear),
                    CurveKey(tick: max(1, duration), value: value, interpolation: .linear)
                ]) : nil)
            }
        )).toggleStyle(.checkbox).controlSize(.small)
        if let curve {
            EditCurveEditor(
                curve: curve, duration: max(duration, curve.keys.last?.tick ?? 1),
                valueRange: lane.isGain ? 0...4 : -1...1, logScale: false,
                referenceValues: lane.isGain ? [0, 1, 2, 4] : [-1, 0, 1],
                strokeColor: Ink.mint, unit: "", waveform: nil,
                onAddKey: { tick, value in
                    guard !curve.keys.contains(where: { abs($0.tick - tick) < 0.05 }) else { return }
                    var next = curve
                    next.keys.append(CurveKey(tick: tick, value: value, interpolation: .linear))
                    next.keys.sort { $0.tick < $1.tick }
                    set(next)
                },
                onMoveKey: { i, tick, value, original in
                    guard let base = start ?? editor.openEdit, original.keys.indices.contains(i) else { return }
                    if start == nil { start = base }
                    var next = original
                    let lo = i > 0 ? original.keys[i - 1].tick + 0.05 : 0
                    let hi = i + 1 < original.keys.count ? original.keys[i + 1].tick - 0.05 : max(lo, tick)
                    next.keys[i].tick = max(lo, min(hi, tick))
                    next.keys[i].value = value
                    editor.dragEdit(from: base) { edit in
                        var cut = edit
                        lane.set(next, in: &cut)
                        return cut
                    }
                },
                onEndDrag: { start = nil; editor.endEditDrag("Move mixer key") },
                onRemoveKey: { i in
                    guard curve.keys.count > 1 else { return }
                    var next = curve
                    next.keys.remove(at: i)
                    set(next)
                },
                onSetInterpolation: { i, shape in
                    var next = curve
                    next.keys[i].interpolation = shape
                    if shape != .linear { next.keys[i].easing = nil }
                    set(next)
                }
            )
        }
    }
}
#endif
