import Foundation
import Meridian

extension Catalog {
    static let cameraRig = Operation("Camera component: the entity is a viewpoint, never drawn. Choose orthographicHeight, fovY or focalLength.", [
        "orthographicHeight": "parallel projection, vertical span in metres, 0.00001...1e9",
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
        "cameraOffset": "[right,up,back] meters in the animated camera's frame", "rollOffset": "additional bank in radians for this shot",
        "environment": "environment preset applied during the shot", "exposure": "display exposure in stops, -24...24",
        "transform": "display transform for the shot's renders: filmic, filmicRec709, agx, agxPunchy, pq or hlg",
        "lens": "lens override", "shadowRadius": "sun shadow half width in meters 0.1...1000",
        "hide": "entity IDs hidden during the shot", "show": "entity IDs shown during the shot"
    ])
    static let editClip = Operation("One clip. Give either a sequence or a registered video, with optional trims, retiming and grade.", [
        "video": "registered movie key instead of sequence/shot. Ticks count from the first video sample. Omit end for whole movie",
        "gain": "linked source audio level 0...4, default 1, zero mutes",
        "name": "label", "sequence": "source sequence", "shot": "shot of the sequence; or give start and end",
        "start": "first source tick", "end": "tick after the last", "trimStart": "ticks removed from the head",
        "trimEnd": "ticks removed from the tail", "dissolve": "cross-dissolve ticks from the previous clip, which runs on past its out",
        "fadeIn": "ticks fading up from black", "fadeOut": "ticks fading down to black",
        "speed": "playback speed multiplier 0.1...16.0; default 1.0 (mutually exclusive with speedCurve)",
        "speedCurve": "optional curve object over clip-local record ticks defining instantaneous speed in 0.1...16.0 (mutually exclusive with speed)",
        "grade": "optional per-clip compositeStack object applied before blending; see setGrade"
    ])
    static let editOverlay = Operation("A timed text title or image overlay composited over an edit in display space.",
                                       required: ["kind", "start", "duration"], [
        "name": "label", "kind": "text or image",
        "start": "first 60 Hz record tick, >= 0", "duration": "length in 60 Hz record ticks, >= 1",
        "track": "optional z-order lane 0...63; higher tracks draw over lower tracks (default 0)",
        "fadeIn": "fade-in length in record ticks, >= 0", "fadeOut": "fade-out length in record ticks, >= 0",
        "opacity": "peak opacity 0...1, default 1.0",
        "position": "normalized [x, y] in 0...1 (top-left origin); default [0.5, 0.85] for text, [0.5, 0.5] for image",
        "anchor": "center (default), topLeft, topRight, bottomLeft or bottomRight",
        "text": "text string 1...500 characters (required for kind text; supports \\n line breaks)",
        "fontSize": "font height in px at 1080p reference height, 8...256, default 48",
        "color": "sRGB [r, g, b] in 0...1, default [1, 1, 1]",
        "background": "optional sRGB [r, g, b] pill tint in 0...1",
        "backgroundOpacity": "background pill opacity 0...1, default 0",
        "padding": "text padding in px at 1080p reference height, 0...64, default 0",
        "texture": "registered texture asset key (required for kind image)",
        "scale": "image height as fraction of frame height, 0.01...4.0, default 0.25"
    ])
    static let editAudioClip = Operation("An extra audio clip mixed into an edit's 48 kHz stereo soundtrack.",
                                         required: ["audio", "start"], [
        "name": "label", "audio": "registered sound asset key",
        "start": "first 60 Hz record tick, >= 0",
        "trimStart": "offset into the source audio clip in seconds, >= 0, default 0",
        "duration": "length in 60 Hz record ticks, >= 1; omit for remainder of clip (or edit end when loop is true)",
        "fadeIn": "fade-in length in record ticks, >= 0", "fadeOut": "fade-out length in record ticks, >= 0",
        "gain": "linear gain multiplier 0...4, default 1.0",
        "gainCurve": "optional curve object over clip-local ticks multiplying gain, clamped 0...4",
        "loop": "wrap around the source clip until duration or edit end, default false"
    ])
    static let editVideoClip = Operation("Independent composited picture clip with linked audio. Tracks draw above the main cut, before titles.",
                                         required: ["clip", "at", "track"], [
        "clip": "editClip with a video or sequence, optional trims, speed, speedCurve, fades, grade and gain. No dissolve",
        "at": "first record tick at 60 Hz", "track": "lane 1...63. Higher lanes draw over lower lanes. Ties follow array order",
        "position": "normalized center [x,y] from top left", "scale": "picture scale 0.01...4", "opacity": "opacity 0...1"
    ])
    static let sceneEdit = Operation("An ordered cut of sequence shots and registered movies, stored with the scene.", required: ["clips"], [
        "videoTracks": "independent editVideoClip objects. Each has at (record tick), track (1...63), clip, optional position [x,y], opacity and scale. Each can extend edit duration",
        "clips": "1...1024 editClip objects in record order", "fps": "conform numerator, default 24. Rates: \(PictureRate.options)",
        "fpsDenominator": "1001 with fps 24000, 30000 or 60000. Omit for whole rates",
        "handles": "handle duration in 60 Hz ticks for shot renders and conform, 0...216000. Round frames × 60 / fps once (one frame is 3 at 24 fps, 2 at 25).",
        "grade": "optional master compositeStack object applied once after clip blending and before overlays",
        "overlays": "optional array of up to \(EditOverlay.maximumCount) editOverlay objects",
        "audioTracks": "optional array of up to \(EditAudioClip.maximumCount) editAudioClip objects"
    ])
    private static let move: [String: String] = [
        "sequence": "sequence to key", "kind": "dolly | crane | rail | orbit | lookAt | follow | shake | focusPull | bank",
        "from": "first keyed tick", "to": "last keyed tick, at most the duration",
        "camera": "camera entity, including animated joint mounts; default the shot's camera at from, else the sequence camera",
        "rail": "three [x,y,z] world points in meters: two handles and the end of a cubic starting at the eye",
        "rollAmplitude": "optional peak bank for shake, 0...45 degrees",
        "target": "entity to orbit, aim at, follow or focus on", "offset": "[x,y,z] meters added to the target",
        "distance": "dolly meters along the view; negative pulls back", "height": "crane meters up",
        "degrees": "bank around the optical axis or orbit counter-clockwise from above", "damping": "follow or aim lag in seconds, 0...10",
        "amplitude": "shake peak degrees 0...45", "frequency": "shake roughness 0.05...30 Hz, default 2",
        "seed": "shake seed, default 1", "step": "ticks between keys 1...60", "easing": "smooth (default) | linear"
    ]
    static let shotCommands: [String: Operation] = [
        "shot": Operation("Set, replace or remove one shot of a sequence. Returns the sequence's shots.", required: ["sequence", "name", "shot"], [
            "sequence": "cutscene name", "name": "shot to replace or remove", "shot": "shot object, or null to remove"
        ]),
        "cameraMove": Operation("Key a camera move into the sequence's property tracks, replacing keys of the same paths between from and to.",
                                required: ["sequence", "kind", "from", "to"], move),
        "solveCamera": Operation("Fit a centred perspective camera to an undistorted plate. Returns optics and per-match, RMS and maximum errors in pixels.",
                                 required: ["width", "height", "world", "pixels"], [
            "width": "plate width in square pixels", "height": "plate height in square pixels",
            "world": "6...4096 world [x,y,z] landmarks in metres, not coplanar",
            "pixels": "corresponding [x,y] pixels from the upper left in the same order",
            "sequence": "active camera at this sequence tick, required to apply", "tick": "60 Hz sequence tick, default 0",
            "apply": "key the solve on the active rig or director camera, default false",
            "maximumError": "worst acceptable reprojection error when applying, in pixels, default 2"
        ]),
        "frameShot": Operation("Place a camera so entities fill a fraction of the frame from a direction, aimed and focused on them.",
                               required: ["entities"], [
            "entities": "entity IDs to frame", "fill": "fraction of the narrower frame axis, 0.01...1, default 0.6",
            "direction": "[x,y,z] from the subject toward the camera; default the current direction",
            "sequence": "pose the scene at a sequence tick", "tick": "sequence tick, default 0", "shot": "shot whose camera to start from",
            "camera": "camera entity to move; with apply", "aspect": "frame width over height, default 16/9",
            "apply": "write a camera entity's local pose, or a sequence camera key at tick; default false"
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
        "importEdit": Operation("Conform an OpenTimelineIO cut against registered footage, sounds and sequences. Validates every track before changing the scene.", required: ["name", "path"], [
            "name": "destination edit name", "path": "project-relative .otio file", "replace": "replace an existing edit, default false"
        ]),
        "exportEdit": Operation("Write multitrack OpenTimelineIO or a CMX 3600 picture EDL. Returns timing, event count and interchange warnings.", required: ["path"], [
            "name": "edit name", "sequence": "use the sequence's shots in order instead", "path": "project-relative .edl or .otio file",
            "media": "render pattern with {sequence}, {shot} and {edit}, default renders/{sequence}/{shot}.mov",
            "fps": "numerator of \(PictureRate.options), default the edit's rate",
            "fpsDenominator": "1001 for fractional fps overrides, omit for whole rates",
            "handles": "ticks the renders include around each shot; default the edit's",
            "firstFrame": "number of the first file of an image sequence, default 1",
            "reference": "for .edl only, link an existing full-length project movie as one flattened picture event, source timecode zero"
        ])
    ]
}

struct EditSample: Encodable {
    struct Clip: Encodable {
        let clip: Int
        let name, sequence: String
        let shot, video: String?
        let placement: EditVideoClip?
        let source, record: [Int]
        let speed: Double?
        let speedCurve: Curve?
    }
    struct Layer: Encodable { let clip: Int; let tick: Int; let sourceTick: Double; let weight: Double }
    struct Voice: Encodable { let clip: Int; let tick: Int; let gain: [Double] }
    struct Overlay: Encodable { let index: Int; let name: String; let kind: EditOverlayKind; let track: Int?; let opacity: Float }
    struct AudioTrack: Encodable { let index: Int; let name: String; let audio: String; let gain: Float }
    let duration: Int
    let clips: [Clip]
    let tick: Int?
    let pictures: [Layer]?
    let sound: [Voice]?
    let overlays: [Overlay]?
    let audioTracks: [AudioTrack]?
}

struct ShotReport: Encodable {
    let sequence: String?, shot: String?, tick: Int?
    let camera: Camera
    let visible: [ShotVisibility]
    let focus: [FocusReport]
    var optics: CameraMetadata? = nil
    var warnings: [String]? = nil
}

extension AgentSession {
    func shotOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        do { return try shotCommand(op, a) }
        catch let error as TrackError { throw Fault(error.message) }
        catch let error as RenderJobError { throw Fault(error.message) }
        catch let error as CompositeError { throw Fault(error.message) }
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
            if a.fields["rail"] != nil { move.rail = try a.vectors("rail") }
            if a.fields["rollAmplitude"] != nil { move.rollAmplitude = try a.double("rollAmplitude", default: 0, in: 0...45) }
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
        case "solveCamera":
            let plate = try CameraPlate(width: a.integer("width", default: 0), height: a.integer("height", default: 0),
                                        world: a.vectors("world"), pixels: a.vectors("pixels"))
            let apply = try a.bool("apply", default: false)
            guard let name = try a.optionalString("sequence") else {
                guard !apply && a.fields["tick"] == nil else { throw Fault("apply or tick needs a sequence") }
                return try plate.solve(from: game.viewCamera)
            }
            let solution = try game.solveCamera(plate, in: name, at: a.integer("tick", default: 0), apply: apply,
                                                maximumError: a.double("maximumError", default: 2, in: 0...65536))
            if apply { return changed(solution) }
            return solution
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
                              focus: try subjects.map { try view.focus(on: $0, acceptableMM: limit) },
                              optics: view.viewCamera.metadata(aspect: aspect))
        case "edit":
            let name = try a.string("name")
            var edit: Edit? = try a.patch("edit", nil, schema: Catalog.sceneEdit)
            if var parsed = edit {
                if var master = parsed.grade { try expandGradeAssets(&master); parsed.grade = master }
                for i in parsed.clips.indices where parsed.clips[i].grade != nil {
                    var clipGrade = parsed.clips[i].grade!
                    try expandGradeAssets(&clipGrade)
                    parsed.clips[i].grade = clipGrade
                }
                for i in (parsed.videoTracks ?? []).indices {
                    if var look = parsed.videoTracks?[i].clip.grade {
                        try expandGradeAssets(&look)
                        parsed.videoTracks?[i].clip.grade = look
                    }
                }
                edit = parsed
            }
            try game.setEdit(edit, named: name)
            guard let edit else { return changed(edit) }
            let warnings = try edit.timeline(game.cutscenes, videos: game.videos, edits: game.edits).handleWarnings(edit.handles ?? 0)
            guard !warnings.isEmpty, case .object(var reply) = try JSONDecoder().decode(JSON.self, from: JSONEncoder().encode(edit))
            else { return changed(edit) }
            reply["warnings"] = .array(warnings.map(JSON.string))
            return changed(JSON.object(reply))
        case "sampleEdit":
            let chosen = try chosenEdit(a)
            let timeline = try chosen.timeline(game.cutscenes, videos: game.videos, edits: game.edits)
            let tick = a.fields["tick"] == nil ? nil : try a.integer("tick", default: 0)
            if let tick, !(0..<timeline.duration).contains(tick) { throw Fault("tick must be 0..<\(timeline.duration)") }
            let activeOverlays = tick.map { t in
                EditOverlayRenderer.active(chosen.overlays, at: t).map {
                    EditSample.Overlay(index: $0.index, name: $0.overlay.label, kind: $0.overlay.kind, track: $0.overlay.track, opacity: $0.opacity)
                }
            }
            let activeAudio = tick.map { t in
                EditAudioMixer.active(chosen.audioTracks, at: t, editDuration: timeline.duration, sound: game.sound).map {
                    EditSample.AudioTrack(index: $0.index, name: $0.track.label, audio: $0.track.audio, gain: $0.gain)
                }
            }
            return EditSample(duration: timeline.duration, clips: timeline.allSpans.map {
                EditSample.Clip(clip: $0.index, name: $0.clip.label, sequence: $0.clip.sequence, shot: $0.clip.shot,
                                video: $0.clip.video, placement: $0.videoTrack,
                                source: [$0.source.lowerBound, $0.source.upperBound], record: [$0.record.lowerBound, $0.record.upperBound],
                                speed: $0.clip.speed, speedCurve: $0.clip.speedCurve)
            }, tick: tick, pictures: tick.map { timeline.layers(at: $0).map { EditSample.Layer(clip: $0.clip, tick: $0.tick, sourceTick: $0.sourceTick, weight: $0.weight) } },
               sound: tick.map { timeline.audio(at: $0).map { EditSample.Voice(clip: $0.clip, tick: $0.tick, gain: [$0.gain.0, $0.gain.1]) } },
               overlays: activeOverlays, audioTracks: activeAudio)
        case "importEdit":
            let name = try a.string("name"), path = try a.string("path")
            let replace = try a.bool("replace", default: false)
            guard replace || game.edits[name] == nil else { throw Fault("Edit '\(name)' already exists. Choose another name or set replace to true.") }
            let data = try Data(contentsOf: file(path, suffix: ".otio"))
            let imported = try EditImport.otio(data, game: game, assetRoot: root)
            try game.setEdit(imported.edit, named: name)
            return changed(JSON.object(["name": .string(name), "events": .integer(imported.edit.pictureClips.count),
                                        "warnings": .array(imported.warnings.map(JSON.string))]))
        case "exportEdit":
            let edit = try chosenEdit(a), path = try a.string("path")
            let title = try a.optionalString("name") ?? a.string("sequence")
            var conform = EditConform(title: title, fps: try a.integer("fps", default: edit.fps ?? 24),
                                      fpsDenominator: try a.integer("fpsDenominator", default: a.fields["fps"] == nil ? edit.pictureRate.denominator : 1),
                                      handles: try a.integer("handles", default: edit.handles ?? 0))
            conform.media = try a.string("media", default: conform.media)
            conform.firstFrame = try a.integer("firstFrame", default: 1)
            let otio = path.lowercased().hasSuffix(".otio")
            let url = try file(path, suffix: otio ? ".otio" : ".edl")
            var format: EditExchangeFormat = otio ? .otio : .edl
            if let reference = try a.optionalString("reference") {
                guard !otio, ["mov", "mp4", "m4v"].contains((reference as NSString).pathExtension.lowercased()) else {
                    throw Fault("reference requires an .edl destination and a .mov, .mp4 or .m4v render")
                }
                format = .referenceEDL(try file(reference, suffix: "." + (reference as NSString).pathExtension.lowercased()))
            }
            let result = try EditExport.exchange(edit, game: game, assetRoot: root, conform: conform, format: format)
            try result.data.write(to: url, options: .atomic)
            return JSON.object(["path": .string(path), "bytes": .integer(result.data.count), "events": .integer(result.events),
                                "frames": .integer(result.frames), "warnings": .array(result.warnings.map(JSON.string))])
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
                var entity = try view.placingCamera(subject, at: eye)
                if let height = eye.orthographicHeight { entity.camera?.orthographicHeight = height }
                if entity.camera?.focusTarget == nil, eye.lens != nil { entity.camera?.focusDistance = eye.lens?.focusDistance }
                try game.upsert(entity)
            } else {
                guard let sequence, let tick, var timeline = game.cutscenes[sequence] else {
                    throw Fault("apply needs a camera entity, or a sequence and tick for a camera key")
                }
                var key = CameraKey(tick: tick, position: eye.position, yaw: eye.yaw, pitch: eye.pitch, fovY: eye.fovY,
                                    roll: eye.roll, lens: eye.lens, orthographicHeight: eye.orthographicHeight,
                                    pinholeSensorHeightMM: eye.pinholeSensorHeightMM)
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
