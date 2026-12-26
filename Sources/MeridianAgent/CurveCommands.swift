import Foundation
import Meridian

extension Catalog {
    static let curveKey = Operation("One key of a channel curve.", required: ["tick", "value"], [
        "tick": "60 Hz time, may be fractional", "value": "channel value",
        "interpolation": "outgoing segment: constant | linear | bezier (default)",
        "easing": "linear segments only: smooth | easeIn | easeOut | easeInOut | backIn | backOut",
        "handleMode": "auto | autoClamped (default) | aligned | free | vector",
        "inHandle": "[ticks ≤ 0, value] offset used by aligned and free keys",
        "outHandle": "[ticks ≥ 0, value] offset used by aligned and free keys"
    ])
    static let curve = Operation("One channel. Keys increase strictly in time.", required: ["keys"], [
        "keys": "1...4096 curve keys", "before": "hold (default) | linear | cycle | cycleOffset | pingPong",
        "after": "hold (default) | linear | cycle | cycleOffset | pingPong"
    ])
    static let propertyTrack = Operation("Animate one property. List paths with animatable.", required: ["target", "path", "channels"], [
        "target": "entity:<id> | light:<index> | material:<name> | environment | camera (sequences only)",
        "path": "property path such as position, rotation or physics.kinematic (constant 1 to drive colliders, 0 to release)",
        "channels": "one curve per channel: 1 for scalar, angle and toggle; 3 for vector, color and rotation"
    ])
    static let sceneLoop = Operation("Tracks repeating on the world clock outside sequences.", required: ["duration", "tracks"], [
        "duration": "ticks per repeat, 1...5184000; keys lie in 0...duration",
        "offset": "world tick where local time is zero, default 0", "tracks": "array of propertyTrack objects"
    ])
    private static let place: [String: String] = [
        "sequence": "cutscene holding the track", "loop": "scene loop holding the track",
        "target": "entity:<id> | light:<index> | material:<name> | environment | camera",
        "path": "property path; key physics.kinematic before moving a collider or carrier (whole ticks, 1 to drive, 0 to release)"
    ]
    static let curveCommands: [String: Operation] = [
        "animatable": Operation("List a target's animatable properties with kind, range and current value.", required: ["target"], [
            "target": "entity:<id> | light:<index> | material:<name> | environment | camera"
        ]),
        "sceneLoop": Operation("Set world-clock loops, or remove with null. To move colliders, key physics.kinematic on each moving transform.", required: ["name", "loop"], [
            "name": "unique loop name", "loop": "sceneLoop object or null"
        ]),
        "track": Operation("Set, replace or remove one property track in a sequence or loop. Returns the track.",
                           required: ["target", "path", "channels"], place.merging([
            "channels": "array of curves, or null to remove the track",
            "duration": "ticks per repeat when this creates a new loop"
        ]) { a, _ in a }),
        "trackKey": Operation("Insert, set or delete a key on every channel of a track. Without value, insert on the curve without changing its shape.",
                              required: ["target", "path", "tick"], place.merging([
            "tick": "60 Hz time, may be fractional", "value": "number, or one number per channel; creates the track if needed",
            "delete": "remove the key at this tick, and the track with its last key", "interpolation": "constant | linear | bezier",
            "easing": "preset for a linear key", "handleMode": "auto | autoClamped | aligned | free | vector",
            "duration": "ticks per repeat when this creates a new loop"
        ]) { a, _ in a }),
        "sampleTrack": Operation("Evaluate a track at one tick or over a range. Values are clamped like playback.",
                                 required: ["target", "path"], place.merging([
            "tick": "single, possibly fractional time", "from": "first sample tick", "to": "last sample tick",
            "step": "ticks between samples, default 1; at most 100000 samples"
        ]) { a, _ in a }),
        "retimeTrack": Operation("Move and scale the keys in a tick range with their handles. Fails if keys would cross.",
                                 required: ["target", "path", "from", "to"], place.merging([
            "from": "range start tick", "to": "range end tick", "offset": "ticks to add, default 0",
            "scale": "positive time scale about pivot, default 1", "pivot": "scale origin, default from"
        ]) { a, _ in a }),
        "bakeTrack": Operation("Replace a track with linear keys sampled every step, for export.", required: ["target", "path"], place.merging([
            "from": "first tick, default first key", "to": "last tick, default last key", "step": "ticks between keys, default 1"
        ]) { a, _ in a }),
        "convertTrack": Operation("Replace a sequence's actor or camera keys with equivalent property tracks.", required: ["sequence"], [
            "sequence": "cutscene name", "actor": "entity whose actor keys to convert",
            "camera": "true to convert camera keys", "step": "sampling ticks for anchored, targeted or lensed cameras"
        ])
    ]

    /// Check unknown fields in nested curve objects before decoding.
    static func decodeChannels(_ value: JSON, at path: String) throws -> [Curve] {
        guard case .array(let items) = value else { throw Fault("\(path) must be an array of curves") }
        return try curve.decode(items, at: path) { args in
            _ = try curveKey.decode(args.array("keys"), at: "keys") { $0 }
            do { return try JSONDecoder().decode(Curve.self, from: JSONEncoder().encode(args.fields)) }
            catch { throw Fault("Invalid curve: \(error)") }
        }
    }
}

struct TrackSamples: Encodable {
    let ticks: [Double]
    let values: [[Double]]
}

extension AgentSession {
    func curveOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "animatable":
            let target = try animationTarget(a)
            guard let values = game.animatableValues(of: target) else { throw Fault("No \(target) in this scene", code: "notFound") }
            return values
        case "sceneLoop":
            let name = try a.string("name")
            let loop: SceneLoop? = try a.patch("loop", nil, schema: Catalog.sceneLoop)
            try game.setLoop(loop, named: name)
            return changed(loop)
        case "convertTrack":
            let sequence = try a.string("sequence")
            if let actor = a.fields["actor"] {
                guard case .string(let id) = actor, a.fields["camera"] == nil else { throw Fault("Give one actor ID or camera: true") }
                return changed(try game.convertActorKeys(in: sequence, actor: id))
            }
            guard try a.bool("camera", default: false) else { throw Fault("Give actor or camera: true") }
            let step = a.fields["step"] == nil ? nil : try a.integer("step", default: 1)
            if let step, step < 1 { throw Fault("step must be a positive integer") }
            return changed(try game.convertCameraKeys(in: sequence, step: step))
        case "sampleTrack":
            let track = try existingTrack(a)
            if a.fields["tick"] != nil {
                let tick = try a.double("tick", default: 0, in: -1e9...1e9)
                return TrackSamples(ticks: [tick], values: [track.sample(at: tick) ?? []])
            }
            let span = track.span
            let from = try a.double("from", default: span.lowerBound, in: -1e9...1e9)
            let to = try a.double("to", default: span.upperBound, in: from...1e9)
            let step = try a.double("step", default: 1, in: 1e-3...1e9)
            let count = Int(((to - from) / step).rounded(.down)) + 1
            guard count <= 100_000 else { throw Fault("At most 100000 samples; increase step") }
            let ticks = (0..<count).map { from + Double($0) * step }
            return TrackSamples(ticks: ticks, values: ticks.map { track.sample(at: $0) ?? [] })
        default:
            return changed(try editTrack(op, a))
        }
    }

    private func animationTarget(_ a: Arguments) throws -> AnimationTarget {
        let text = try a.string("target")
        guard let target = AnimationTarget(text) else {
            throw Fault("Unknown animation target '\(text)'. Use entity:<id>, light:<index>, material:<name>, environment or camera.")
        }
        return target
    }

    private func existingTrack(_ a: Arguments) throws -> PropertyTrack {
        let target = try animationTarget(a), path = try a.string("path")
        guard let track = try tracks(a).first(where: { $0.target == target && $0.path == path }) else {
            throw Fault("No track \(target).\(path) here", code: "notFound")
        }
        return track
    }

    private func tracks(_ a: Arguments) throws -> [PropertyTrack] {
        switch (a.fields["sequence"], a.fields["loop"]) {
        case (.string(let name), nil):
            guard let shot = game.cutscenes[name] else { throw Fault("No sequence named \(name)", code: "notFound") }
            return shot.tracks ?? []
        case (nil, .string(let name)): return game.animations[name]?.tracks ?? []
        default: throw Fault("Give exactly one of sequence or loop")
        }
    }

    /// Edit one track in place and store the result through full validation.
    private func editTrack(_ op: String, _ a: Arguments) throws -> PropertyTrack? {
        let target = try animationTarget(a), path = try a.string("path")
        var list = try tracks(a)
        let index = list.firstIndex { $0.target == target && $0.path == path }
        var track = index.map { list[$0] }
        switch op {
        case "track":
            if a.fields["channels"] == .null { track = nil }
            else { track = try PropertyTrack(target: target, path: path, channels: Catalog.decodeChannels(a.fields["channels"]!, at: "channels")) }
        case "trackKey": track = try editKey(track, target: target, path: path, a)
        case "retimeTrack":
            guard var edited = track else { throw Fault("No track \(target).\(path) here", code: "notFound") }
            let from = try a.double("from", default: 0, in: -1e9...1e9), to = try a.double("to", default: 0, in: from...1e9)
            let pivot = try a.double("pivot", default: from, in: -1e9...1e9)
            let offset = try a.double("offset", default: 0, in: -1e9...1e9), scale = try a.double("scale", default: 1, in: 1e-6...1e6)
            for c in edited.channels.indices {
                guard edited.channels[c].retime(from...to, offset: offset, scale: scale, pivot: pivot) else {
                    throw Fault("Retiming would make keys cross or leave the valid range")
                }
            }
            track = edited
        case "bakeTrack":
            guard let source = track else { throw Fault("No track \(target).\(path) here", code: "notFound") }
            let span = source.span
            let from = try a.double("from", default: span.lowerBound, in: -1e9...1e9)
            let to = try a.double("to", default: span.upperBound, in: from...1e9)
            let step = try a.double("step", default: 1, in: 1e-3...1e9)
            guard let baked = source.baked(from: from, through: to, step: step) else {
                throw Fault("Baking needs 1...\(Curve.maximumKeys) samples; increase step")
            }
            track = baked
        default: throw Fault("Unknown curve operation \(op)")
        }
        if let index { if let track { list[index] = track } else { list.remove(at: index) } }
        else if let track { list.append(track) }
        try store(list, a)
        return track
    }

    private func editKey(_ track: PropertyTrack?, target: AnimationTarget, path: String, _ a: Arguments) throws -> PropertyTrack? {
        let tick = try a.double("tick", default: 0, in: -1e9...1e9)
        if try a.bool("delete", default: false) {
            guard var edited = track else { throw Fault("No track \(target).\(path) here", code: "notFound") }
            guard edited.channels.contains(where: { $0.keys.contains { $0.tick == tick } }) else { throw Fault("No key at tick \(tick)") }
            if edited.channels.allSatisfy({ $0.keys.count == 1 }) { return nil }
            for c in edited.channels.indices { edited.channels[c].removeKeys(in: tick...tick) }
            return edited
        }
        guard let property = AnimationRegistry.property(path, on: target) else {
            let known = AnimationRegistry.properties(for: target).map(\.path).joined(separator: ", ")
            throw Fault("Unknown property '\(path)' on \(target). Animatable: \(known)")
        }
        func option<T: RawRepresentable>(_ key: String) throws -> T? where T.RawValue == String {
            guard let value = a.fields[key] else { return nil }
            guard case .string(let text) = value, let parsed = T(rawValue: text) else { throw Fault("Unknown \(key)") }
            return parsed
        }
        let interpolation: CurveInterpolation? = try option("interpolation") ?? (property.kind == .toggle ? .constant : nil)
        let easing: CurveEasing? = try option("easing"), mode: HandleMode? = try option("handleMode")
        guard let raw = a.fields["value"] else {
            guard var edited = track else { throw Fault("Give a value to start the track \(target).\(path)") }
            edited.insertKey(at: tick)
            for c in edited.channels.indices {
                guard let i = edited.channels[c].keys.firstIndex(where: { $0.tick == tick }) else { continue }
                if let interpolation { edited.channels[c].keys[i].interpolation = interpolation }
                if let easing { edited.channels[c].keys[i].easing = easing }
                if let mode { edited.channels[c].keys[i].handleMode = mode }
            }
            return edited
        }
        let values: [Double]
        switch raw {
        case .array(let items): values = try items.map { guard let n = $0.number else { throw Fault("value must hold numbers") }; return n }
        default:
            guard let n = raw.number else { throw Fault("value must be a number or an array of numbers") }
            values = [n]
        }
        guard values.count == property.kind.channels else {
            throw Fault("\(target).\(path) needs \(property.kind.channels) value\(property.kind.channels == 1 ? "" : "s")")
        }
        var edited = track ?? PropertyTrack(target: target, path: path, channels: values.map { _ in Curve(keys: []) })
        for c in edited.channels.indices {
            edited.channels[c].setKey(CurveKey(tick: tick, value: values[c], interpolation: interpolation, easing: easing,
                                               handleMode: mode))
        }
        return edited
    }

    private func store(_ list: [PropertyTrack], _ a: Arguments) throws {
        if case .string(let name) = a.fields["sequence"] {
            guard var shot = game.cutscenes[name] else { throw Fault("No sequence named \(name)", code: "notFound") }
            shot.tracks = list.isEmpty ? nil : list
            try game.setCutscene(shot, named: name)
            return
        }
        let name = try a.string("loop")
        if list.isEmpty { try game.setLoop(nil, named: name); return }
        var loop = game.animations[name]
        if loop == nil {
            guard a.fields["duration"] != nil else { throw Fault("Give duration to create the loop \(name)") }
            loop = SceneLoop(duration: try a.integer("duration", default: 60), tracks: [])
        }
        loop?.tracks = list
        try game.setLoop(loop, named: name)
    }
}
