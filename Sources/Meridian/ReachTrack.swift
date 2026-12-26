import Foundation

/// Blend from the animation (zero) to the reachable goal (one). The outgoing
/// segment eases in and out unless the key specifies linear or cut.
public struct ReachKey: Codable, Equatable, Sendable, TimelineKey {
    public var tick: Int
    public var weight: Float
    public var interpolation: Interpolation?

    public init(tick: Int, weight: Float, interpolation: Interpolation? = nil) {
        self.tick = tick
        self.weight = weight
        self.interpolation = interpolation
    }

    var isValid: Bool { (0...1).contains(weight) }
}

/// One two-bone constraint on a cutscene actor. Target and pole are world
/// points or meter offsets in the anchor's rotating frame, like CameraKey.
/// Omit target to reach the anchor origin. Tracks apply in authored order.
public struct ReachTrack: Codable, Equatable, Sendable {
    public static let maximumPerActor = 16
    public var root, joint, end: String
    public var anchor: String?
    public var target, pole: D3?
    public var keys: [ReachKey]

    public init(root: String, joint: String, end: String, anchor: String? = nil,
                target: D3? = nil, pole: D3? = nil, keys: [ReachKey]) {
        self.root = root
        self.joint = joint
        self.end = end
        self.anchor = anchor
        self.target = target
        self.pole = pole
        self.keys = keys
    }

    func weight(at tick: Double) -> Float {
        let (a, b, t) = keys.segment(at: tick, defaultInterpolation: .smooth)
        return a.weight + (b.weight - a.weight) * t
    }
}

extension Assets {
    func validateReaches(_ tracks: [ReachTrack], on actor: Entity, through duration: Int,
                         in entities: [String: Entity]) throws {
        func fail(_ reason: String) -> SceneError { .invalidEntity(actor.id, reason: reason) }
        guard let rig = models[actor.mesh]?.scene?.rig else { throw fail("reaches need a skinned model; \(actor.mesh) has no rig") }
        guard (1...ReachTrack.maximumPerActor).contains(tracks.count) else {
            throw fail("has \(tracks.count) reaches; use 1...\(ReachTrack.maximumPerActor)")
        }
        for (i, track) in tracks.enumerated() {
            if let anchor = track.anchor, entities[anchor] == nil {
                throw SceneError.invalidEntity(anchor, reason: "does not exist, but reach \(i) of \(actor.id) anchors to it")
            }
            guard track.anchor != nil || track.target != nil else { throw fail("reach \(i) needs an anchor or a target") }
            guard track.target?.inWorld != false, track.pole?.inWorld != false else { throw fail("reach \(i) target and pole must lie within 1e13 m") }
            if let reason = track.keys.trackFault("reach \(i) weight", through: duration) { throw fail(reason) }
            guard LimbChain(rig, root: track.root, joint: track.joint, end: track.end) != nil else {
                throw fail("reach \(i) needs root, joint and end to be three joints of \(actor.mesh), each the ancestor of the next")
            }
        }
    }
}

/// Resolved model-space goals are part of the mesh cache key. Two actors
/// sharing a rig and clip can reach for different objects on the same tick.
struct ReachSample: Hashable, Sendable {
    let goal: LimbTarget
    let weight: Float
}

extension PoseClock {
    func reachSamples(_ tracks: [ReachTrack], at tick: Int, on actor: Entity, game: Game) -> [ReachSample] {
        // Resolve anchors on the staged, animated hierarchy before this layer.
        // This also makes a prop attached to this very hand a safe reference.
        var reference = self
        reference.shot?.reaches = nil
        let basis = Basis(actor)
        return tracks.compactMap { track in
            let weight = track.weight(at: Double(tick) + fraction)
            guard weight > 0 else { return nil }
            let anchor: Entity?
            if let id = track.anchor {
                guard let resolved = game.entities[id]?.resolved(in: game.entities, models: game.assets.models,
                                                                 clock: reference) else { return nil }
                anchor = resolved
            } else { anchor = nil }
            func local(_ point: D3) -> V3 {
                // Subtract the two large world origins before applying a small
                // grip offset, so distant scenes retain sub-centimeter detail.
                let delta = anchor.map { $0.position - actor.position + Basis($0).rotate(point) }
                    ?? (point - actor.position)
                return V3(basis.inverse(delta) / D3(actor.scale))
            }
            let goal = LimbTarget(root: track.root, joint: track.joint, end: track.end,
                                  target: local(track.target ?? .zero), pole: track.pole.map(local))
            return ReachSample(goal: goal, weight: weight)
        }
    }
}
