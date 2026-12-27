import Foundation

/// A named span of a sequence, `start..<end` in 60 Hz ticks, seen through one
/// camera with an optional look. Shots are ordered and never overlap; ticks
/// outside every shot use the sequence's camera keys and tracks.
public struct Shot: Codable, Equatable, Sendable {
    public static let maximumPerSequence = 1024
    public var name: String
    public var start, end: Int
    /// Camera entity. Nil keeps the sequence's camera keys and camera tracks.
    public var camera: String?
    /// Trim a shared rig for this cut. Metres along its right, up and back axes, then bank in radians.
    public var cameraOffset: D3?
    public var rollOffset: Float?
    /// Environment preset used as the base look, under sky keys and tracks.
    public var environment: String?
    /// Display exposure in stops, added to the output's own exposure.
    public var exposure: Float?
    /// Display transform when this shot is rendered on its own.
    public var transform: DisplayTransform?
    /// Optional per-shot compositing stack, replacing the scene grade when set.
    public var grade: CompositeStack?
    /// Replaces the camera's lens. Without a focus distance, the camera's focus is kept.
    public var lens: CameraLens?
    /// Sun shadow half width in metres.
    public var shadowRadius: Float?
    /// Entities hidden or shown for the length of the shot.
    public var hide, show: [String]?

    public init(name: String, start: Int, end: Int, camera: String? = nil) {
        self.name = name
        self.start = start
        self.end = end
        self.camera = camera
    }

    public var duration: Int { end - start }
    public var range: Range<Int> { start..<end }
    var changesVisibility: Bool { hide?.isEmpty == false || show?.isEmpty == false }

    func references(_ ids: Set<String>) -> Bool {
        camera.map(ids.contains) == true || hide?.contains(where: ids.contains) == true || show?.contains(where: ids.contains) == true
    }

    func renaming(_ old: String, to name: String) -> Self {
        var copy = self
        if camera == old { copy.camera = name }
        copy.hide = hide?.map { $0 == old ? name : $0 }
        copy.show = show?.map { $0 == old ? name : $0 }
        return copy
    }

    var visibilityTracks: [PropertyTrack] {
        func toggle(_ id: String, _ value: Double) -> PropertyTrack {
            PropertyTrack(target: .entity(id), path: "hidden",
                          channels: [Curve(keys: [CurveKey(tick: 0, value: value, interpolation: .constant)])])
        }
        return (hide ?? []).map { toggle($0, 1) } + (show ?? []).map { toggle($0, 0) }
    }

    /// Apply framing after motion and before the lens override. Preserve the focus
    /// plane when the camera moves along its optical axis.
    func adjust(_ eye: inout Camera) {
        if let offset = cameraOffset {
            eye.position += displacement(offset, in: eye)
            if let distance = eye.lens?.focusDistance {
                eye.lens?.focusDistance = min(1e9, max(0.01, distance + Float(offset.z)))
            }
        }
        if let rollOffset { eye.roll = (eye.roll ?? 0) + rollOffset }
        guard var lens else { return }
        if lens.focusDistance == nil { lens.focusDistance = eye.lens?.focusDistance }
        if lens.sensorHeightMM == nil { lens.sensorHeightMM = eye.lens?.sensorHeightMM ?? eye.pinholeSensorHeightMM }
        eye.pinholeSensorHeightMM = nil
        eye.lens = lens
    }

    /// Convert a composed viewport pose back to the shared camera's frame.
    /// Undo the bank first since the trim is specified before that turn.
    public func untrimmedPose(_ view: Camera) -> Camera {
        var eye = view
        if let rollOffset { eye.roll = (eye.roll ?? 0) - rollOffset }
        if let cameraOffset { eye.position -= displacement(cameraOffset, in: eye) }
        return eye
    }

    private func displacement(_ offset: D3, in eye: Camera) -> D3 {
        let side = D3(eye.right) * offset.x + D3(eye.up) * offset.y
        return side - D3(eye.forward) * offset.z
    }

    /// The base environment for the shot. The world keeps its ocean, lights
    /// and weather system, so physics and light tracks never change with a cut.
    func base(_ world: SceneEnvironment, presets: [String: SceneEnvironment]) -> SceneEnvironment? {
        guard let name = environment, var look = presets[name] else { return nil }
        look.ocean = world.ocean
        look.lights = world.lights
        look.weatherSystem = world.weatherSystem
        return look
    }
}

extension Cutscene {
    /// Index of the shot covering a sequence tick.
    public func shotIndex(at tick: Int) -> Int? {
        guard let shots, !shots.isEmpty else { return nil }
        var lo = 0, hi = shots.count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if shots[mid].start <= tick { lo = mid } else { hi = mid }
        }
        return shots[lo].range.contains(tick) ? lo : nil
    }

    public func shot(named name: String) -> Shot? { shots?.first { $0.name == name } }

    /// Entities whose placement a cut can disturb: everything this sequence stages.
    var stagedEntities: Set<String> {
        var staged = Set<String>()
        if let actors { staged.formUnion(actors.keys) }
        if let clips { staged.formUnion(clips.keys) }
        if let reaches { staged.formUnion(reaches.keys) }
        if let tracks { staged.formUnion(tracks.movedEntities) }
        if let poses { staged.formUnion(poses.keys) }
        for shot in shots ?? [] { staged.formUnion((shot.hide ?? []) + (shot.show ?? [])) }
        return staged
    }

    func validateShots(name: String, entities: [String: Entity], presets: [String: SceneEnvironment]?) throws {
        guard let shots else { return }
        func fail(_ message: String) -> TrackError { TrackError("Sequence \(name): \(message)") }
        guard shots.count <= Shot.maximumPerSequence else { throw fail("at most \(Shot.maximumPerSequence) shots") }
        var names = Set<String>(), end = 0
        for shot in shots {
            let label = "shot \(shot.name)"
            guard !shot.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, shot.name.count <= 160,
                  !shot.name.contains("/") else { throw fail("shot names are nonblank, up to 160 characters, without /") }
            guard names.insert(shot.name).inserted else { throw fail("\(label) appears twice") }
            guard shot.start >= end, shot.start < shot.end, shot.end <= duration else {
                throw fail("\(label) needs \(end) ≤ start < end ≤ \(duration); shots are ordered and never overlap")
            }
            end = shot.end
            if let id = shot.camera {
                guard let entity = entities[id] else { throw fail("\(label) uses unknown camera \(id)") }
                guard entity.camera != nil else { throw fail("\(label): \(id) has no camera component") }
            }
            if let preset = shot.environment {
                guard !preset.isEmpty else { throw fail("\(label) names an empty environment preset") }
                if let presets, presets[preset] == nil { throw fail("\(label) uses unknown environment preset \(preset)") }
            }
            guard (-24...24).contains(shot.exposure ?? 0) else { throw fail("\(label) exposure must be -24...24 stops") }
            if let grade = shot.grade {
                do { try grade.validate() } catch let error as CompositeError { throw fail("\(label) grade: \(error.message)") }
            }
            guard shot.lens?.isValid != false else { throw fail("\(label) has an invalid lens") }
            guard (shot.cameraOffset ?? .zero).norm <= 1e6, abs(shot.rollOffset ?? 0) <= 1e6 else {
                throw fail("\(label) needs a finite cameraOffset and rollOffset within 1e6 metres and radians")
            }
            guard (0.1...1000).contains(shot.shadowRadius ?? 60) else { throw fail("\(label) shadowRadius must be 0.1...1000 m") }
            let hidden = shot.hide ?? [], shown = shot.show ?? []
            guard hidden.count <= 256, shown.count <= 256, Set(hidden).count == hidden.count, Set(shown).count == shown.count,
                  Set(hidden).isDisjoint(with: shown) else { throw fail("\(label) hides or shows an entity twice") }
            for id in hidden + shown where entities[id] == nil { throw fail("\(label) names unknown entity \(id)") }
        }
    }
}

extension Game {
    /// The shot on screen, honouring a pinned shot.
    public var currentShot: Shot? {
        guard let playback, let sequence = cutscenes[playback.name] else { return nil }
        return shotIndex(in: sequence, playback: playback).map { sequence.shots![$0] }
    }

    func shotIndex(in sequence: Cutscene, playback: CutscenePlayback) -> Int? {
        if let pinned = playback.shot { return sequence.shots?.firstIndex { $0.name == pinned } }
        return sequence.shotIndex(at: playback.tick)
    }

    /// Hold one shot's camera and look for the rest of playback, including
    /// ticks outside it. Shot renders use this for handles and transitions.
    public func pinShot(_ name: String?) throws {
        guard let current = playback, let sequence = cutscenes[current.name] else {
            throw SceneError.invalidSnapshot(reason: "No cutscene is playing, so no shot can be pinned")
        }
        if let name, sequence.shot(named: name) == nil { throw SceneError.missingAsset(name) }
        playback?.shot = name
    }

    /// Replace one shot by name, append a new one, or remove it with nil.
    /// The list stays sorted by start tick.
    public func setShot(_ shot: Shot?, named name: String, in sequence: String) throws {
        guard var timeline = cutscenes[sequence] else { throw SceneError.missingAsset(sequence) }
        var shots = timeline.shots ?? []
        let index = shots.firstIndex { $0.name == name }
        if var shot {
            shot.name = name
            if let index { shots[index] = shot } else { shots.append(shot) }
            shots.sort { $0.start < $1.start }
        } else if let index {
            shots.remove(at: index)
        } else { throw SceneError.missingAsset(name) }
        timeline.shots = shots.isEmpty ? nil : shots
        try setCutscene(timeline, named: sequence)
    }
}
