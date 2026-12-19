import Foundation
import Meridian

extension Catalog {
    static let cameraRig = Operation("Camera component: the entity is a viewpoint, never drawn. Give fovY or focalLength, not both.", [
        "fovY": "vertical field of view in radians, 0.01...3.13, default 1.05",
        "focalLength": "lens focal length in mm, 1...5000, with sensorHeightMM", "sensorHeightMM": "vertical gate in mm 1...70, default 24",
        "fStop": "aperture 0.7...64 for depth of field; omit for a pinhole", "focusDistance": "meters 0.01...1e9, default 5",
        "focusTarget": "entity to hold in focus, overriding focusDistance", "focusOffset": "[x,y,z] meters added to the focus target",
        "near": "near plane meters, default the game camera's", "far": "far plane meters, default the game camera's"
    ])
    static let shot = Operation("A tick range of a sequence. Shots are ordered and never overlap; boundaries are cuts.",
                                required: ["name", "start", "end"], [
        "name": "unique shot name without /", "start": "first tick", "end": "tick after the last, at most the duration",
        "camera": "camera entity to look through; omit for the sequence's camera keys and tracks",
        "environment": "environment preset applied during the shot", "exposure": "display exposure in stops, -24...24",
        "transform": "display transform for the shot's renders: filmic, filmicRec709, agx, agxPunchy, pq or hlg",
        "lens": "lens override", "shadowRadius": "sun shadow half width in meters 0.1...1000",
        "hide": "entity IDs hidden during the shot", "show": "entity IDs shown during the shot"
    ])
    static let editClip = Operation("One clip: a sequence shot or tick range, trimmed, with an optional transition in.",
                                    required: ["sequence"], [
        "name": "label", "sequence": "source sequence", "shot": "shot of the sequence; or give start and end",
        "start": "first source tick", "end": "tick after the last", "trimStart": "ticks removed from the head",
        "trimEnd": "ticks removed from the tail", "dissolve": "cross-dissolve ticks from the previous clip, which runs on past its out",
        "fadeIn": "ticks fading up from black", "fadeOut": "ticks fading down to black"
    ])
    static let sceneEdit = Operation("An ordered cut of sequence shots and ranges, stored with the scene.", required: ["clips"], [
        "clips": "1...1024 editClip objects in record order", "fps": "conform rate 24 (default), 25, 30 or 60",
        "handles": "default handle ticks for shot renders and conform exports, 0...216000"
    ])
    private static let move: [String: String] = [
        "sequence": "sequence to key", "kind": "dolly | crane | orbit | lookAt | follow | shake | focusPull",
        "from": "first keyed tick", "to": "last keyed tick, at most the duration",
        "camera": "root camera entity; default the shot's camera at from, else the sequence camera",
        "target": "entity to orbit, aim at, follow or focus on", "offset": "[x,y,z] meters added to the target",
        "distance": "dolly meters along the view; negative pulls back", "height": "crane meters up",
        "degrees": "orbit angle, counter-clockwise from above", "damping": "follow or aim lag in seconds, 0...10",
        "amplitude": "shake peak degrees 0...45", "frequency": "shake roughness 0.05...30 Hz, default 2",
        "seed": "shake seed, default 1", "step": "ticks between keys 1...60", "easing": "smooth (default) | linear"
    ]
    static let shotCommands: [String: Operation] = [
        "shot": Operation("Set, replace or remove one shot of a sequence. Returns the sequence's shots.", required: ["sequence", "name", "shot"], [
            "sequence": "cutscene name", "name": "shot to replace or remove", "shot": "shot object, or null to remove"
        ]),
        "cameraMove": Operation("Key a camera move into the sequence's property tracks, replacing keys of the same paths between from and to.",
                                required: ["sequence", "kind", "from", "to"], move),
        "frameShot": Operation("Place a camera so entities fill a fraction of the frame from a direction, aimed and focused on them.",
                               required: ["entities"], [
            "entities": "entity IDs to frame", "fill": "fraction of the narrower frame axis, 0.01...1, default 0.6",
            "direction": "[x,y,z] from the subject toward the camera; default the current direction",
            "sequence": "pose the scene at a sequence tick", "tick": "sequence tick, default 0", "shot": "shot whose camera to start from",
            "camera": "camera entity to move; with apply", "aspect": "frame width over height, default 16/9",
            "apply": "write the pose: a root camera entity's transform, or a sequence camera key at tick; default false"
        ]),
        "shotReport": Operation("What a shot sees: entities in frame by coverage, and whether subjects are in focus.", [
            "sequence": "cutscene name; omit for the live view", "shot": "shot name; default the shot at tick",
            "tick": "sequence tick, default the shot's middle", "subjects": "entity IDs to check focus on",
            "acceptableMM": "circle of confusion limit in mm, default gate/800", "aspect": "frame width over height, default 16/9",
            "minimum": "smallest coverage listed, default 0.0001"
        ]),
        "edit": Operation("Set or remove a named edit.", required: ["name", "edit"], ["name": "unique edit name", "edit": "edit object or null"]),
        "sampleEdit": Operation("An edit's clips on the record timeline and, at a tick, the pictures and sound mixed there.", [
            "name": "edit name", "sequence": "use the sequence's shots in order instead", "tick": "record tick to inspect"
        ]),
        "exportEdit": Operation("Write an edit as a CMX 3600 EDL or OpenTimelineIO JSON for conforming shot renders.", required: ["path"], [
            "name": "edit name", "sequence": "use the sequence's shots in order instead", "path": "project-relative .edl or .otio file",
            "media": "render pattern with {sequence}, {shot} and {edit}, default renders/{sequence}/{shot}.mov",
            "fps": "24, 25, 30 or 60; default the edit's", "handles": "ticks the renders include around each shot; default the edit's",
            "firstFrame": "number of the first file of an image sequence, default 1"
        ])
    ]
}

struct EditSample: Encodable {
    struct Clip: Encodable { let clip: Int; let name, sequence: String; let shot: String?; let source, record: [Int] }
    struct Layer: Encodable { let clip: Int; let tick: Int; let weight: Double }
    struct Voice: Encodable { let clip: Int; let tick: Int; let gain: [Double] }
    let duration: Int
    let clips: [Clip]
    let tick: Int?
    let pictures: [Layer]?
    let sound: [Voice]?
}

struct ShotReport: Encodable {
    let sequence: String?, shot: String?, tick: Int?
    let camera: Camera
    let visible: [ShotVisibility]
    let focus: [FocusReport]
    var warnings: [String]? = nil
}

extension AgentSession {
    func shotOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        do { return try shotCommand(op, a) }
        catch let error as TrackError { throw Fault(error.message) }
        catch let error as RenderJobError { throw Fault(error.message) }
    }

    private func shotCommand(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "shot":
            let sequence = try a.string("sequence"), name = try a.string("name")
            let shot: Shot? = try a.patch("shot", nil, schema: Catalog.shot)
            try game.setShot(shot, named: name, in: sequence)
            return changed(game.cutscenes[sequence]?.shots ?? [])
        case "cameraMove":
            var move = try CameraMove(kind: kind(a), from: a.integer("from", default: 0), to: a.integer("to", default: 0))
            move.camera = try a.optionalString("camera")
            move.target = try a.optionalString("target")
            if a.fields["offset"] != nil { move.offset = try a.vector("offset", default: .zero) }
            for (key, path) in [("distance", \CameraMove.distance), ("height", \.height), ("degrees", \.degrees), ("damping", \.damping),
                                ("amplitude", \.amplitude), ("frequency", \.frequency)] where a.fields[key] != nil {
                move[keyPath: path] = try a.double(key, default: 0, in: -1e9...1e9)
            }
            if a.fields["seed"] != nil { move.seed = UInt64(max(0, try a.integer("seed", default: 1))) }
            if a.fields["step"] != nil { move.step = try a.integer("step", default: 4) }
            if let easing = try a.optionalString("easing") {
                guard let value = CameraMove.Easing(rawValue: easing) else { throw Fault("easing must be smooth or linear") }
                move.easing = value
            }
            return changed(try game.applyCameraMove(move, in: a.string("sequence")))
        case "frameShot": return try frameShot(a)
        case "shotReport":
            let (view, sequence, shot, tick) = try posed(a)
            let aspect = try a.double("aspect", default: 16.0 / 9.0, in: 0.1...10)
            let subjects = try a.fields["subjects"] == nil ? [] : a.array("subjects").map { value -> String in
                guard case .string(let id) = value else { throw Fault("subjects must be entity IDs") }
                return id
            }
            let limit = a.fields["acceptableMM"] == nil ? nil : try a.double("acceptableMM", default: 0.03, in: 1e-4...10)
            let minimum = try a.double("minimum", default: 1e-4, in: 0...1)
            return ShotReport(sequence: sequence, shot: shot, tick: tick, camera: view.viewCamera,
                              visible: view.visibleEntities(aspect: aspect, minimum: minimum),
                              focus: try subjects.map { try view.focus(on: $0, acceptableMM: limit) })
        case "edit":
            let name = try a.string("name")
            let edit: Edit? = try a.patch("edit", nil, schema: Catalog.sceneEdit)
            try game.setEdit(edit, named: name)
            guard let edit else { return changed(edit) }
            let warnings = try edit.timeline(game.cutscenes).handleWarnings(edit.handles ?? 0)
            guard !warnings.isEmpty, case .object(var reply) = try JSONDecoder().decode(JSON.self, from: JSONEncoder().encode(edit))
            else { return changed(edit) }
            reply["warnings"] = .array(warnings.map(JSON.string))
            return changed(JSON.object(reply))
        case "sampleEdit":
            let timeline = try chosenEdit(a).timeline(game.cutscenes)
            let tick = a.fields["tick"] == nil ? nil : try a.integer("tick", default: 0)
            if let tick, !(0..<timeline.duration).contains(tick) { throw Fault("tick must be 0..<\(timeline.duration)") }
            return EditSample(duration: timeline.duration, clips: timeline.spans.map {
                EditSample.Clip(clip: $0.index, name: $0.clip.label, sequence: $0.clip.sequence, shot: $0.clip.shot,
                                source: [$0.source.lowerBound, $0.source.upperBound], record: [$0.record.lowerBound, $0.record.upperBound])
            }, tick: tick, pictures: tick.map { timeline.layers(at: $0).map { EditSample.Layer(clip: $0.clip, tick: $0.tick, weight: $0.weight) } },
               sound: tick.map { timeline.audio(at: $0).map { EditSample.Voice(clip: $0.clip, tick: $0.tick, gain: [$0.gain.0, $0.gain.1]) } })
        case "exportEdit":
            let edit = try chosenEdit(a), path = try a.string("path")
            let title = try a.optionalString("name") ?? a.string("sequence")
            var conform = EditConform(title: title, fps: try a.integer("fps", default: edit.fps ?? 24),
                                      handles: try a.integer("handles", default: edit.handles ?? 0))
            conform.media = try a.string("media", default: conform.media)
            conform.firstFrame = try a.integer("firstFrame", default: 1)
            let otio = path.lowercased().hasSuffix(".otio")
            let url = try file(path, suffix: otio ? ".otio" : ".edl")
            let data = otio ? try EditExport.otio(edit, sequences: game.cutscenes, conform: conform)
                : Data(try EditExport.edl(edit, sequences: game.cutscenes, conform: conform).utf8)
            try data.write(to: url, options: .atomic)
            let events = try EditExport.events(edit, sequences: game.cutscenes, conform: conform)
            return JSON.object(["path": .string(path), "bytes": .integer(data.count), "events": .integer(events.count),
                                "frames": .integer(events.last?.recordOut ?? 0)])
        default: throw Fault("Unknown shot operation \(op)")
        }
    }

    private func kind(_ a: Arguments) throws -> CameraMove.Kind {
        let text = try a.string("kind")
        guard let kind = CameraMove.Kind(rawValue: text) else {
            throw Fault("kind must be one of \(CameraMove.Kind.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return kind
    }

    private func chosenEdit(_ a: Arguments) throws -> Edit {
        switch (try a.optionalString("name"), try a.optionalString("sequence")) {
        case (.some(let name), nil):
            guard let edit = game.edits[name] else { throw Fault("No edit named \(name)", code: "notFound") }
            return edit
        case (nil, .some(let name)):
            guard let sequence = game.cutscenes[name] else { throw Fault("No sequence named \(name)", code: "notFound") }
            return Edit.shots(of: name, in: sequence)
        default: throw Fault("Give exactly one of name or sequence")
        }
    }

    /// A fork posed at the requested sequence tick, or the live view.
    private func posed(_ a: Arguments) throws -> (Game, String?, String?, Int?) {
        guard let name = try a.optionalString("sequence") else { return (try game.fork(), nil, game.currentShot?.name, nil) }
        guard let sequence = game.cutscenes[name] else { throw Fault("No sequence named \(name)", code: "notFound") }
        let shotName = try a.optionalString("shot")
        let shot = try shotName.map { name in
            guard let shot = sequence.shot(named: name) else { throw Fault("\(name) is not a shot of this sequence", code: "notFound") }
            return shot
        }
        let middle = shot.map { $0.start + $0.duration / 2 } ?? 0
        let tick = try a.integer("tick", default: middle)
        let view = try game.posed(sequence: name, at: tick, shot: shotName)
        return (view, name, shotName ?? view.currentShot?.name, tick)
    }

    private func frameShot(_ a: Arguments) throws -> any Encodable {
        let ids = try a.array("entities").map { value -> String in
            guard case .string(let id) = value else { throw Fault("entities must be entity IDs") }
            return id
        }
        let (view, sequence, shot, tick) = try posed(a)
        let subject = try a.optionalString("camera")
        var start = view.viewCamera
        if let subject {
            guard let eye = view.cameraView(subject) else { throw Fault("\(subject) is not a camera entity", code: "notFound") }
            start = eye
        }
        let direction: D3? = a.fields["direction"] == nil ? nil : try a.vector("direction", default: D3(0, 0, 1))
        let eye = try view.framing(ids, fill: a.double("fill", default: 0.6, in: 0.01...1), direction: direction, from: start,
                                   aspect: a.double("aspect", default: 16.0 / 9.0, in: 0.1...10))
        let warnings = view.obstruction(of: ids, from: eye.position).map { hit in
            ["\(hit.id) is between the camera and the subjects, \(String(format: "%.2f", hit.distance)) m from the camera: "
             + "the camera is inside or behind it. Change direction to see past it"]
        }
        if try a.bool("apply", default: false) {
            if let subject {
                guard var entity = game.entities[subject], entity.parent == nil else { throw Fault("\(subject) must be a root camera entity") }
                entity.position = eye.position
                entity.yaw = eye.yaw
                entity.pitch = eye.pitch == 0 ? nil : eye.pitch
                if entity.camera?.focusTarget == nil, eye.lens != nil { entity.camera?.focusDistance = eye.lens?.focusDistance }
                try game.upsert(entity)
            } else {
                guard let sequence, let tick, var timeline = game.cutscenes[sequence] else {
                    throw Fault("apply needs a camera entity, or a sequence and tick for a camera key")
                }
                var key = CameraKey(tick: tick, position: eye.position, yaw: eye.yaw, pitch: eye.pitch, fovY: eye.fovY, lens: eye.lens)
                if let old = timeline.cameras.first(where: { $0.tick == tick }) { key.interpolation = old.interpolation }
                timeline.cameras.removeAll { $0.tick == tick }
                timeline.cameras.append(key)
                timeline.cameras.sort { $0.tick < $1.tick }
                try game.setCutscene(timeline, named: sequence)
            }
            frame = nil
        }
        return ShotReport(sequence: sequence, shot: shot, tick: tick, camera: eye, visible: [], focus: [], warnings: warnings)
    }
}
