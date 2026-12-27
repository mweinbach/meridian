import Foundation
import Meridian

extension StudioDocument {
    var lastTick: Int { max(0, (shot?.duration ?? 1) - 1) }

    func newSequence(_ name: String) throws {
        guard game.cutscenes[name] == nil else { throw StudioIssue("Sequence already exists.") }
        let camera = CameraKey(tick: 0, position: eye.position, yaw: eye.yaw, pitch: eye.pitch, fovY: eye.fovY)
        try edit(sequence: name) { try $0.setCutscene(Cutscene(duration: 360, cameras: [camera]), named: name) }
    }

    func track(_ path: String) -> PropertyTrack? {
        guard let selection else { return nil }
        return shot?.tracks?.first { $0.target == .entity(selection) && $0.path == path }
    }

    func keyTimes(_ path: String) -> [Double] {
        guard let track = track(path) else { return [] }
        return Set(track.channels.flatMap { $0.keys.map(\.tick) }).sorted()
    }

    /// Property tracks animate the local value. Edit the posed channels at the
    /// playhead and leave the base transform intact outside the sequence.
    func set(_ path: String, values: [Double], dragging: Bool = false) throws {
        var entity = try editableSelection()
        guard let property = AnimationRegistry.property(path, on: .entity(entity.id)),
              values.count == property.kind.channels, values.allSatisfy({ (property.minimum...property.maximum).contains($0) })
        else { throw StudioIssue("Check the range and channel count for \(path).") }
        if let sequence, var shot {
            var tracks = shot.tracks ?? []
            let target = AnimationTarget.entity(entity.id), time = Double(tick)
            if let index = tracks.firstIndex(where: { $0.target == target && $0.path == path }) {
                var track = tracks[index]
                if track.channels.contains(where: { !$0.keys.contains { $0.tick == time } }) {
                    track.insertKey(at: time)
                }
                for c in values.indices {
                    guard let k = track.channels[c].keys.firstIndex(where: { $0.tick == time }) else {
                        throw StudioIssue("Cannot insert key.")
                    }
                    track.channels[c].keys[k].value = values[c]
                }
                tracks[index] = track
            } else {
                let shape: CurveInterpolation = property.kind == .toggle ? .constant : .linear
                tracks.append(PropertyTrack(target: target, path: path, keys: [(time, values)], interpolation: shape))
            }
            shot.tracks = tracks
            try edit(continuing: dragging) { try $0.setCutscene(shot, named: sequence) }
        } else {
            AnimationRegistry.set(values, path, on: &entity)
            if entity.visualMaterial != nil && ["roughness", "metallic"].contains(path) {
                entity.materialOverrides = Set((entity.materialOverrides ?? []) + [path]).sorted()
            }
            try edit(continuing: dragging) { try $0.upsert(entity) }
        }
    }

    func key(_ path: String, remove: Bool = false) throws {
        let item = try editableSelection()
        guard let sequence, var shot, let values = AnimationRegistry.value(path, of: shot.staging(item, at: Double(tick))) else {
            throw StudioIssue("Choose or create a sequence first.")
        }
        if !remove { return try set(path, values: values) }
        guard var tracks = shot.tracks,
              let index = tracks.firstIndex(where: { $0.target == .entity(item.id) && $0.path == path }),
              keyTimes(path).contains(Double(tick)) else { throw StudioIssue("No key at this tick.") }
        for c in tracks[index].channels.indices {
            tracks[index].channels[c].keys.removeAll { $0.tick == Double(tick) }
        }
        let empty = tracks[index].channels.filter { $0.keys.isEmpty }
        if !empty.isEmpty {
            guard empty.count == tracks[index].channels.count else {
                throw StudioIssue("Removing this key would empty only part of a multi-channel track.")
            }
            tracks.remove(at: index)
        }
        shot.tracks = tracks.isEmpty ? nil : tracks
        try edit { try $0.setCutscene(shot, named: sequence) }
    }
}
