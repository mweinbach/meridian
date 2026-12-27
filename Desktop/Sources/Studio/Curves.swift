import Foundation
import Meridian

enum CurveAction: Equatable {
    case shape(CurveInterpolation), value, move
    case incoming, outgoing, autoHandles
}

extension StudioDocument {
    func curveKey(_ path: String, channel: Int) -> CurveKey? {
        guard let track = track(path), track.channels.indices.contains(channel) else { return nil }
        return track.channels[channel].keys.first { $0.tick == Double(tick) }
    }

    /// Keep per-axis value edits independent. A retime moves every key at
    /// this tick, including linked orientation channels and their handles.
    func changeCurve(_ action: CurveAction, path: String, channel: Int, number: Double? = nil,
                     handle: CurveHandle? = nil) throws {
        // The curve panel shows the active (last selected) object, including
        // immediately after a transform keyed the whole selection.
        let item = try editableActiveObject()
        guard let sequence, var shot, var tracks = shot.tracks,
              let i = tracks.firstIndex(where: { $0.target == .entity(item.id) && $0.path == path }),
              tracks[i].channels.indices.contains(channel), let kind = tracks[i].property?.kind,
              curveKey(path, channel: channel) != nil else { throw StudioIssue("Select a channel key at the playhead.") }
        let time = Double(tick)
        var destination = tick
        for c in tracks[i].channels.indices {
            var curve = tracks[i].channels[c]
            guard let k = curve.keys.firstIndex(where: { $0.tick == time }) else { continue }
            switch action {
            case .value:
                guard channel == c else { continue }
                guard let number, number.isFinite, let property = tracks[i].property,
                      (property.minimum...property.maximum).contains(number) else {
                    throw StudioIssue("Enter a key value inside the property's range.")
                }
                curve.keys[k].value = number
            case .shape(let shape):
                guard channel == c || kind == .rotation else { continue }
                curve.keys[k].interpolation = shape
                curve.keys[k].easing = nil
            case .incoming, .outgoing, .autoHandles:
                guard c == channel else { continue }
                guard kind != .rotation else { throw StudioIssue("Orientation uses linked rotation curves.") }
                curve.freezeHandles(at: k)
                if action == .autoHandles {
                    curve.keys[k].handleMode = nil
                    curve.keys[k].inHandle = nil
                    curve.keys[k].outHandle = nil
                } else {
                    guard let handle, handle.ticks.isFinite, handle.value.isFinite,
                          action == .incoming ? handle.ticks <= 0 : handle.ticks >= 0 else {
                        throw StudioIssue("Use a negative incoming or positive outgoing tick offset and a finite value offset.")
                    }
                    curve.keys[k].handleMode = .free
                    if action == .incoming { curve.keys[k].inHandle = handle }
                    else { curve.keys[k].outHandle = handle }
                }
            case .move:
                guard let number, let target = Int(exactly: number), (0...lastTick).contains(target),
                      curve.retime(time...time, offset: number - time) else {
                    throw StudioIssue("Use a whole tick inside the take without crossing another key.")
                }
                destination = target
            }
            tracks[i].channels[c] = curve
        }
        shot.tracks = tracks
        try edit(at: destination) { try $0.setCutscene(shot, named: sequence) }
    }
}
