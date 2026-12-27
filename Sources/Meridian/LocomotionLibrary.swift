import Foundation

/// Compiled at bind/load time, shared by previews and forks. No scene access
/// or skeleton evaluation in a transition search.
struct LocomotionLibrary: Sendable {
    struct Feature: Sendable {
        var left, right, leftVelocity, rightVelocity: V3
        var speed: Float

        func blended(with b: Self, weight: Float) -> Self {
            Feature(left: mix(left, b.left, weight), right: mix(right, b.right, weight),
                    leftVelocity: mix(leftVelocity, b.leftVelocity, weight),
                    rightVelocity: mix(rightVelocity, b.rightVelocity, weight),
                    speed: speed + (b.speed - speed) * weight)
        }
    }
    struct Take: Sendable {
        let duration: Float
        let loops: Bool
        let start, travel: V3
        let samples: [Feature]

        func feature(at phase: Float) -> Feature {
            let index = min(1, max(0, phase)) * Float(samples.count - 1)
            let i = Int(index)
            return samples[i].blended(with: samples[min(i + 1, samples.count - 1)], weight: index - Float(i))
        }
    }

    let graph: LocomotionGraph
    let rigIdentity: RetargetPlans
    let root: Int
    let takes: [String: Take]
    let sampleCount: Int

    init(_ graph: LocomotionGraph, on model: Model, left: String?, right: String?) throws {
        guard let scene = model.scene, let rig = scene.rig, let root = rig.byName[graph.root],
              scene.poses[rig.links[root].node].matrix == nil else {
            throw TrackError("locomotion.root needs a movable joint named \(graph.root)")
        }
        func foot(_ name: String?, _ alias: String) -> Int? {
            if let name { return rig.byName[name] }
            return rig.byAlias[alias]
        }
        guard let l = foot(left, "lfoot"), let r = foot(right, "rfoot"), l >= 0, r >= 0, l != r else {
            throw TrackError("Locomotion needs distinct leftFoot and rightFoot joints")
        }
        for foot in [l, r] {
            var i = rig.links[foot].parent
            while i >= 0 && i != root { i = rig.links[i].parent }
            guard i == root else { throw TrackError("locomotion.root must be an ancestor of both feet") }
        }
        try graph.validate(on: model)
        var takes: [String: Take] = [:], count = 0
        let names = Set(graph.states.flatMap { $0.motions.map(\.clip) })
        for name in names.sorted() {
            guard let clip = scene.clips.first(where: { $0.name == name }) else {
                throw TrackError("Missing locomotion clip \(name)")
            }
            let steps = min(120, max(2, Int(ceilf(clip.duration * 12))))
            count += steps + 1
            guard count <= 4096 else { throw TrackError("Locomotion index exceeds 4096 samples. Split the clip set.") }
            var points: [(root: V3, left: V3, right: V3)] = []
            for i in 0...steps {
                var local = scene.poses
                try clip.apply(time: clip.duration * Float(i) / Float(steps), to: &local, loop: false)
                let pose = LimbPose(rig, local: local)
                _ = try pose.parentFrame(root).linearInverse()
                let hip = pose.frames[root].t
                let a = pose.frames[l].t - hip, b = pose.frames[r].t - hip
                guard hip.within(1e5), a.within(1e4), b.within(1e4) else {
                    throw TrackError("Invalid root or foot position in \(name) sample \(i)")
                }
                points.append((hip, a, b))
            }
            let frames = points.indices.map { i -> Feature in
                let p = max(0, i - 1), q = min(steps, i + 1)
                let rate = Float(steps) / (clip.duration * Float(q - p))
                // Look at the next quarter second of root trajectory. Pose
                // velocities stay centred at the candidate frame.
                let end = min(steps, i + max(1, Int(ceilf(0.25 * Float(steps) / clip.duration))))
                let scale = Float(steps) / (clip.duration * Float(max(1, end - i)))
                let velocity = (points[end].root - points[i].root) * scale
                return Feature(left: points[i].left, right: points[i].right,
                               leftVelocity: (points[q].left - points[p].left) * rate,
                               rightVelocity: (points[q].right - points[p].right) * rate,
                               speed: hypotf(velocity.x, velocity.z))
            }
            let origin = points[0].root
            takes[name] = Take(duration: clip.duration, loops: clip.authored?.loops ?? true,
                               start: origin, travel: points[steps].root - origin, samples: frames)
        }
        self.graph = graph
        rigIdentity = rig.plans
        self.root = root
        self.takes = takes
        sampleCount = count
    }
}

extension LocomotionGraph {
    func validate(on model: Model) throws {
        let names = Set(states.map(\.name))
        guard (1...32).contains(states.count), names.count == states.count, names.contains(initial),
              transitions.count <= 256 else {
            throw TrackError("Use 1...32 uniquely named locomotion states, a known initial state and at most 256 transitions")
        }
        let durations = model.animationDurations
        for state in states {
            guard !state.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, state.name.count <= 80,
                  (1...16).contains(state.motions.count) else {
                throw TrackError("Each locomotion state needs a name of 1...80 characters and 1...16 motions")
            }
            for motion in state.motions {
                let field = "Locomotion state \(state.name), clip \(motion.clip)"
                guard let duration = durations[motion.clip], (0.001...3600).contains(duration) else {
                    throw TrackError("\(field) is missing or has no usable duration on the bound model")
                }
                guard abs(motion.forward ?? 0) <= 100, abs(motion.lateral ?? 0) <= 100, abs(motion.turn ?? 0) <= 100 else {
                    throw TrackError("\(field) needs finite velocities within ±100")
                }
                if let stride = motion.stride {
                    let right = motion.rightPlant ?? 0, left = motion.leftPlant ?? 0.5
                    guard (0.1...20).contains(stride), motion.loop != false,
                          (0..<1).contains(right), (0..<1).contains(left), right != left,
                          model.scene?.clips.first(where: { $0.name == motion.clip })?.authored?.loops != false else {
                        throw TrackError("\(field) needs a looping gait, stride 0.1...20 m and distinct plant phases in [0,1)")
                    }
                } else if motion.leftPlant != nil || motion.rightPlant != nil {
                    throw TrackError("\(field) needs a stride to synchronize contacts")
                }
            }
        }
        for (i, edge) in transitions.enumerated() {
            guard names.contains(edge.from), names.contains(edge.to), edge.from != edge.to,
                  (0...600).contains(edge.fadeTicks), edge.conditions.count <= 16 else {
                throw TrackError("Transition \(i) needs distinct known states, 0...600 fadeTicks and at most 16 conditions")
            }
            for test in edge.conditions {
                guard test.minimum != nil || test.maximum != nil, test.minimum?.isFinite != false,
                      test.maximum?.isFinite != false, (test.minimum ?? -.infinity) <= (test.maximum ?? .infinity) else {
                    throw TrackError("Transition \(i) needs an ordered finite range for \(test.parameter.rawValue)")
                }
            }
        }
    }
}

struct LocomotionLayer: Hashable, Sendable {
    let key: ClipSample
    let weight: Float
    /// Desired world-in-model XZ, or nil to lock to the bind position.
    let remove: V3?
}

struct LocomotionMix: Hashable, Sendable {
    let root: Int
    let layers: [LocomotionLayer]
}

extension GLTFScene {
    /// Apply controller root policy before blending. Never change the clip,
    /// so the same take can accumulate travel on an authored timeline.
    func sampledLocomotion(_ motion: LocomotionMix, skeleton: Set<Int>?) throws -> [GLTFPose] {
        guard let rig else { throw GLTFError("Locomotion needs a skin") }
        var result = poses, total: Float = 0
        let root = rig.links[motion.root]
        for layer in motion.layers where layer.weight > 0 {
            guard let clip = clips.first(where: { $0.name == layer.key.clip }) else {
                throw GLTFError("Missing locomotion clip \(layer.key.clip ?? "")")
            }
            var local = poses
            try clip.apply(time: layer.key.time, to: &local, skeleton: skeleton, loop: false)
            let pose = LimbPose(rig, local: local)
            var delta = (layer.remove ?? pose.frames[motion.root].t) - root.world.t
            delta.y = 0
            local[root.node].translation -= try pose.parentFrame(motion.root).linearInverse().direction(delta)
            total += layer.weight
            if total == layer.weight {
                result = local
            } else {
                for i in local.indices where skeleton?.contains(i) != false && local[i].matrix == nil {
                    try result[i].blend(towards: local[i], layer.weight / total)
                }
            }
        }
        return result
    }
}
