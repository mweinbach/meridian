import Foundation

public struct TrackError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// One animated property: a curve per channel. Rotation channels are yaw,
/// pitch and roll keys at shared ticks, interpolated as orientations.
public struct PropertyTrack: Codable, Equatable, Sendable {
    public static let maximumPerTimeline = 1024
    public var target: AnimationTarget
    public var path: String
    public var channels: [Curve]

    public init(target: AnimationTarget, path: String, channels: [Curve]) {
        self.target = target
        self.path = path
        self.channels = channels
    }

    /// Build a track from values at ticks, one array element per channel.
    public init(target: AnimationTarget, path: String, keys: [(tick: Double, value: [Double])],
                interpolation: CurveInterpolation? = nil, easing: CurveEasing? = nil) {
        let count = keys.first?.value.count ?? 0
        self.init(target: target, path: path, channels: (0..<count).map { c in
            Curve(keys: keys.map { CurveKey(tick: $0.tick, value: $0.value[c], interpolation: interpolation, easing: easing) })
        })
    }

    public var property: AnimatableProperty? { AnimationRegistry.property(path, on: target) }
    public var label: String { "\(target).\(path)" }
    var movesEntity: String? { AnimationRegistry.transformPaths.contains(path) ? target.entityID : nil }

    /// Values at a possibly fractional tick, clamped to the property's range.
    public func sample(at time: Double) -> [Double]? {
        guard let property, channels.count == property.kind.channels, channels.allSatisfy({ !$0.keys.isEmpty }) else { return nil }
        switch property.kind {
        case .rotation: return property.clamped(rotation(at: time))
        case .toggle:
            let curve = channels[0]
            return [curve.keys[curve.segment(containing: time)].value >= 0.5 ? 1 : 0]
        default: return property.clamped(channels.map { $0.value(at: time) })
        }
    }

    private func rotation(at time: Double) -> [Double] {
        let lead = channels[0]
        var t = time
        if let first = lead.keys.first, let last = lead.keys.last {
            let side = t < first.tick ? lead.before : (t > last.tick ? lead.after : nil)
            if let side, side != .hold && side != .linear { t = lead.folded(t, mode: side == .pingPong ? .pingPong : .cycle).tick }
        }
        let i = lead.segment(containing: t)
        func orientation(_ k: Int) -> TrackRotation {
            TrackRotation(yaw: channels[0].keys[k].value, pitch: channels[1].keys[k].value, roll: channels[2].keys[k].value)
        }
        let key = lead.keys[i]
        guard i + 1 < lead.keys.count, t > key.tick, key.shape != .constant else { return channels.map { $0.keys[i].value } }
        // Walk the keys into one hemisphere so the spline takes short arcs.
        let lo = max(0, i - 1), hi = min(lead.keys.count - 1, i + 2)
        var q: [Int: TrackRotation] = [i: orientation(i)]
        for k in (i + 1)...hi { q[k] = orientation(k).near(q[k - 1]!) }
        if lo < i { q[lo] = orientation(lo).near(q[i]!) }
        var u = (t - key.tick) / (lead.keys[i + 1].tick - key.tick)
        if key.shape == .linear {
            if let easing = key.easing { u = easing(u) }
            return q[i]!.slerp(q[i + 1]!, u).angles
        }
        let a = TrackRotation.control(q[i - 1], q[i]!, q[i + 1])
        let b = TrackRotation.control(q[i], q[i + 1]!, q[i + 2])
        return TrackRotation.squad(q[i]!, q[i + 1]!, a, b, u).angles
    }

    /// Check the target, path, channel layout, keys and values.
    func validate(entities: [String: Entity], lights: Int?, span: ClosedRange<Double>, allowsCamera: Bool,
                  materials: [String: VisualMaterial]? = nil) throws {
        switch target {
        case .entity(let id):
            guard let entity = entities[id] else { throw TrackError("No entity named '\(id)' for track \(label)") }
            if path.hasPrefix("light."), entity.light == nil { throw TrackError("\(label) needs a light on \(id)") }
            if path.hasPrefix("light.cone."), entity.light?.cone == nil { throw TrackError("\(label) needs a spot cone on \(id)") }
            if path.hasPrefix("audio."), entity.audio == nil { throw TrackError("\(label) needs an audio emitter on \(id)") }
            if path.hasPrefix("areaLight."), entity.areaLight == nil { throw TrackError("\(label) needs an area light on \(id)") }
            if path.hasPrefix("camera."), let problem = CameraRig.trackProblem(path, on: entity) { throw TrackError(problem) }
            if let key = AnimationRegistry.shapeKeyName(path), entity.shapeKeys?[key] == nil {
                throw TrackError("\(label) needs shape key '\(key)' set on \(id); give the entity a value for it first")
            }
        case .light(let index):
            if let lights, index >= lights {
                throw TrackError("\(target) does not exist; the environment has \(lights) light\(lights == 1 ? "" : "s")")
            }
        case .camera:
            guard allowsCamera else { throw TrackError("Camera tracks play only inside a sequence") }
        case .environment: break
        case .material(let name):
            if let materials, materials[name] == nil {
                throw TrackError("No library material named '\(name)' for track \(label). Copy a preset into the library to animate it.")
            }
        }
        guard let property else {
            let known = AnimationRegistry.properties(for: target).map(\.path).joined(separator: ", ")
            throw TrackError("Unknown property '\(path)' on \(target). Animatable: \(known)")
        }
        guard channels.count == property.kind.channels else {
            throw TrackError("\(label) needs \(property.kind.channels) channel\(property.kind.channels == 1 ? "" : "s"), got \(channels.count)")
        }
        for (c, curve) in channels.enumerated() {
            if let problem = curve.problem { throw TrackError("\(label) channel \(c): \(problem)") }
            for key in curve.keys {
                guard span.contains(key.tick) else {
                    throw TrackError("\(label) channel \(c) key at tick \(key.tick) is outside \(span.lowerBound)...\(span.upperBound)")
                }
                guard (property.minimum...property.maximum).contains(key.value) else {
                    throw TrackError("\(label) channel \(c) value \(key.value) at tick \(key.tick) is outside \(property.minimum)...\(property.maximum)")
                }
            }
        }
        if property.kind == .toggle, !channels[0].keys.allSatisfy({ ($0.value == 0 || $0.value == 1) && $0.shape == .constant }) {
            throw TrackError("Toggle track \(label) needs constant keys with values 0 or 1")
        }
        if path == AnimationRegistry.kinematic.path, channels[0].keys.contains(where: { $0.tick.rounded() != $0.tick }) {
            throw TrackError("\(label) transfers control on whole simulation ticks")
        }
        if property.kind == .rotation {
            let lead = channels[0].keys
            for curve in channels.dropFirst() {
                guard curve.keys.count == lead.count, zip(curve.keys, lead).allSatisfy({
                    $0.tick == $1.tick && $0.shape == $1.shape && $0.easing == $1.easing
                }), curve.before == channels[0].before, curve.after == channels[0].after else {
                    throw TrackError("Rotation channels of \(label) must share key ticks, interpolation, easing and extrapolation")
                }
            }
        }
    }
}

extension Array where Element == PropertyTrack {
    /// Validate a list together: unique paths and no two tracks writing one value.
    func validate(entities: [String: Entity], lights: Int?, span: ClosedRange<Double>, allowsCamera: Bool,
                  materials: [String: VisualMaterial]? = nil) throws {
        guard count <= PropertyTrack.maximumPerTimeline else {
            throw TrackError("At most \(PropertyTrack.maximumPerTimeline) property tracks")
        }
        var seen = Set<String>()
        for track in self {
            try track.validate(entities: entities, lights: lights, span: span, allowsCamera: allowsCamera, materials: materials)
            guard seen.insert(track.label).inserted else { throw TrackError("\(track.label) appears twice") }
            for other in AnimationRegistry.overlaps[track.path] ?? [] where seen.contains("\(track.target).\(other)") {
                throw TrackError("\(track.label) conflicts with \(track.target).\(other)")
            }
        }
        guard contains(where: { $0.movesEntity != nil || $0.path == AnimationRegistry.kinematic.path }) else { return }
        let motion = ColliderTracks(self)
        for id in motion.driven.sorted() {
            if let entity = entities[id] { try motion.validateTarget(entity) }
        }
        for entity in entities.values.sorted(by: { $0.id < $1.id }) where entity.collides {
            try motion.validate(entity, in: entities)
        }
    }

    func references(anyOf ids: Set<String>) -> Bool { contains { $0.target.entityID.map(ids.contains) == true } }

    func renamingEntity(_ old: String, to name: String) -> Self {
        map { track in
            var copy = track
            if track.target == .entity(old) { copy.target = .entity(name) }
            return copy
        }
    }

    /// Drop tracks of a removed scene light and renumber those after it.
    func removingLight(_ index: Int) -> Self {
        compactMap { track in
            guard case .light(let i) = track.target else { return track }
            if i == index { return nil }
            var copy = track
            if i > index { copy.target = .light(i - 1) }
            return copy
        }
    }

    var movedEntities: Set<String> { Set(compactMap(\.movesEntity)) }
    var animatesEntities: Bool { contains { $0.target.entityID != nil } }

    func apply(to entity: inout Entity, at time: Double) {
        var released: Bool?
        for track in self where track.target.entityID == entity.id {
            if track.movesEntity != nil {
                if released == nil {
                    let gate = first { $0.target == track.target && $0.path == AnimationRegistry.kinematic.path }
                    released = gate?.sample(at: time) == [0]
                }
                if released == true { continue }
            }
            guard let access = AnimationRegistry.entityAccess(track.path), let values = track.sample(at: time) else { continue }
            access.apply(values, to: &entity)
        }
    }

    func apply(to environment: inout SceneEnvironment, at time: Double) {
        for track in self {
            switch track.target {
            case .environment:
                guard let access = AnimationRegistry.environmentPaths[track.path], let values = track.sample(at: time) else { continue }
                access.apply(values, to: &environment)
            case .light(let i) where environment.lights.indices.contains(i):
                guard let access = AnimationRegistry.lightPaths[track.path], let values = track.sample(at: time) else { continue }
                access.apply(values, to: &environment.lights[i])
            default: continue
            }
        }
    }

    /// Aim follows every other camera property, so it sees the final position.
    func apply(to camera: inout Camera, at time: Double) {
        for track in self where track.target == .camera && track.path != "aim" {
            guard let access = AnimationRegistry.cameraPaths[track.path], let values = track.sample(at: time) else { continue }
            access.apply(values, to: &camera)
        }
        for track in self where track.target == .camera && track.path == "aim" {
            guard let values = track.sample(at: time) else { continue }
            AnimationRegistry.cameraPaths["aim"]?.apply(values, to: &camera)
        }
    }
}

extension Entity {
    func ancestor(in entities: [String: Entity], where match: (String) -> Bool) -> String? {
        var next: Entity? = self
        var depth = 0
        while let current = next, depth < 64 {
            if match(current.id) { return current.id }
            next = current.parent.flatMap { entities[$0] }
            depth += 1
        }
        return nil
    }
}
