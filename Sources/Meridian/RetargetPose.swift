import Foundation

/// Keep the compiled mappings with the target, not in a global cache. The token
/// identifies one imported skeleton without retaining the source or its meshes.
final class RetargetPlans: @unchecked Sendable {
    private final class Token {}
    private struct Entry {
        let source: Token
        let clip: String
        let bones: [String: String]
        let plan: TransferPlan
    }
    private let token = Token()
    private let lock = NSLock()
    private var entries: [Entry] = []

    fileprivate func plan(_ binding: Retarget, _ clip: GLTFClip, _ from: GLTFRig, _ to: GLTFRig) throws -> TransferPlan {
        let source = from.plans.token
        // Only the bounded list is mutable; sampling and skinning never hold this lock.
        return try lock.withLock {
            if let cached = entries.first(where: {
                $0.source === source && $0.clip == binding.clip && $0.bones == binding.bones
            }) { return cached.plan }
            let match = try TransferPlan.matches(binding.bones, from, to)
            let plan = try TransferPlan(match, from, to)
            guard clip.drives(plan.nodes) else { throw GLTFError("Clip \(clip.name) does not drive the matched skeleton") }
            if entries.count == 4 { entries.removeFirst() }
            entries.append(Entry(source: source, clip: binding.clip, bones: binding.bones, plan: plan))
            return plan
        }
    }
}

struct TransferPlan {
    struct Step {
        let source, parent: Int
        let sourceParent, sourceFrame: GLTFAffine
        let root: Bool
        let destination: Destination?
    }
    struct Destination {
        let node: Int
        let frame, inverse: GLTFAffine
        let proportion: Float
    }
    let steps: [Step]
    let nodes: Set<Int>

    /// Also used by the BVH mapping preview, even before a partial map is playable.
    static func matches(_ bones: [String: String], _ from: GLTFRig, _ to: GLTFRig,
                        ignoring: Set<String> = []) throws -> [Int] {
        var match = Array(repeating: -1, count: from.links.count)
        var taken = Array(repeating: false, count: to.links.count)
        for (a, b) in bones.sorted(by: { $0.key < $1.key }) {
            guard let i = from.byName[a] else { throw GLTFError("Unknown source joint: \(a)") }
            guard let j = to.byName[b] else { throw GLTFError("Unknown target joint: \(b)") }
            guard !taken[j] else { throw GLTFError("Duplicate destination joint: \(b)") }
            match[i] = j
            taken[j] = true
        }
        for i in from.links.indices where match[i] < 0 {
            guard let name = from.links[i].name, !ignoring.contains(name),
                  let j = to.byName[name], !taken[j] else { continue }
            match[i] = j
            taken[j] = true
        }
        for i in from.links.indices where match[i] < 0 {
            guard let name = from.links[i].name, !ignoring.contains(name),
                  let key = from.links[i].alias, from.byAlias[key] == i,
                  let j = to.byAlias[key], j >= 0, !taken[j] else { continue }
            match[i] = j
            taken[j] = true
        }
        return match
    }

    init(_ match: [Int], _ from: GLTFRig, _ to: GLTFRig, scaleBySpan: Bool = true) throws {
        let taken = Set(match.filter { $0 >= 0 })
        guard !taken.isEmpty else { throw GLTFError("No matching joints; supply a source-to-target bone map") }

        // Compress both trees only at mapped joints. Helpers and twist bones may
        // differ, but a mapped ancestor must mean the same thing on both rigs.
        func ancestors(_ rig: GLTFRig, mapped: (Int) -> Bool) -> [Int] {
            var result = Array(repeating: -1, count: rig.links.count)
            for i in rig.links.indices {
                let p = rig.links[i].parent
                if p >= 0 { result[i] = mapped(p) ? p : result[p] }
            }
            return result
        }
        let src = ancestors(from) { match[$0] >= 0 }, dst = ancestors(to) { taken.contains($0) }
        var nodes = Set<Int>()
        var proportion: [Int: Float] = [:]
        var sourceLength: Float = 0, targetLength: Float = 0
        for i in from.links.indices.reversed() {
            let link = from.links[i], j = match[i], p = src[i]
            guard j >= 0 || nodes.contains(link.node) else { continue }
            nodes.insert(link.node)
            if link.parent >= 0 { nodes.insert(from.links[link.parent].node) }
            guard j >= 0 else { continue }
            guard dst[j] == (p < 0 ? -1 : match[p]) else {
                throw GLTFError("Incompatible joint ancestry at \(link.name ?? String(link.node))")
            }
            if p >= 0 {
                let a = length(link.world.t - from.links[p].world.t)
                let b = length(to.links[j].world.t - to.links[dst[j]].world.t)
                if a > 0, b > 0 {
                    proportion[i] = b / a
                    sourceLength += a
                    targetLength += b
                }
            }
        }
        self.nodes = nodes
        // A total over corresponding spans is invariant to extra helper nodes.
        let overall = sourceLength > 0 ? targetLength / sourceLength : 1
        var steps: [Step] = []
        var index = Array(repeating: -1, count: from.links.count)
        steps.reserveCapacity(nodes.count)
        for i in from.links.indices where nodes.contains(from.links[i].node) {
            let link = from.links[i], p = link.parent, j = match[i]
            let parent = p < 0 ? GLTFAffine.identity : from.links[p].world
            var destination: Destination?
            if j >= 0 {
                let target = to.links[j]
                let base = target.parent < 0 ? GLTFAffine.identity : to.links[target.parent].world
                let scale = scaleBySpan ? (proportion[i] ?? overall) : 1
                guard scale.isFinite else { throw GLTFError("Invalid skeleton proportions") }
                destination = try Destination(node: target.node, frame: base.rotationFrame(),
                                              inverse: base.linearInverse(), proportion: scale)
            }
            index[i] = steps.count
            // Restart accumulation below a matched parent. Its motion is already
            // inherited through the target hierarchy, even at partial weight.
            let previous = p >= 0 && match[p] < 0 ? index[p] : -1
            steps.append(try Step(source: link.node, parent: previous, sourceParent: parent,
                                  sourceFrame: parent.rotationFrame(), root: src[i] < 0, destination: destination))
        }
        self.steps = steps
    }
}

extension GLTFAffine {
    /// Quaternion vector parts are axial vectors, so a mirrored frame needs
    /// det(frame) * frame. Strip scale before converting any rotation axes.
    fileprivate func rotationFrame() throws -> Self {
        let a = normalized(x)
        let c = normalized(cross(a, y))
        let sign = dot(c, z)
        guard sign.isFinite, sign != 0 else { throw GLTFError("Singular skeleton rest frame") }
        let u = sign < 0 ? -a : a
        return Self(x: u, y: cross(c, u), z: c, t: .zero)
    }

    fileprivate func transposed(_ v: V3) -> V3 { V3(dot(v, x), dot(v, y), dot(v, z)) }

    func linearInverse() throws -> Self {
        let a = cross(y, z), b = cross(z, x), c = cross(x, y)
        let d = dot(a, x)
        guard d.isFinite, d != 0 else { throw GLTFError("Singular target parent") }
        return Self(x: V3(a.x, b.x, c.x) / d, y: V3(a.y, b.y, c.y) / d,
                    z: V3(a.z, b.z, c.z) / d, t: .zero)
    }
}

private let identityRotation = V4(0, 0, 0, 1)

private func compose(_ a: V4, _ b: V4) -> V4 {
    let u = V3(a.x, a.y, a.z), v = V3(b.x, b.y, b.z)
    return V4(u * b.w + v * a.w + cross(u, v), a.w * b.w - dot(u, v))
}

struct RetargetPose {
    private struct Delta {
        var rotation = identityRotation
        var offset = V3.zero
    }
    private let binding: Retarget
    private let source, target: GLTFScene
    private let clip: GLTFClip
    private let plan: TransferPlan

    init(_ binding: Retarget, source: Model, target: Model) throws {
        guard binding.isValid else { throw GLTFError("Invalid retarget binding, weight or duplicate destination joint") }
        guard let a = source.scene, let from = a.rig else { throw GLTFError("Retarget source needs a skin") }
        guard let b = target.scene, let to = b.rig else { throw GLTFError("Retarget target needs a skin") }
        guard let clip = a.clips.first(where: { $0.name == binding.clip }) else {
            throw GLTFError("Unknown source clip: \(binding.clip)")
        }
        self.binding = binding
        self.source = a
        self.target = b
        self.clip = clip
        plan = try to.plans.plan(binding, clip, from, to)
    }

    func sample(_ time: Float, rest: [Model.Part]) throws -> [Model.Part] {
        let key = ClipSample(clip: clip.name, time: time, loop: true)
        return try target.bake(local: localPose(PoseSample(current: key)), rest: rest)
    }

    func localPose(_ sample: PoseSample) throws -> [GLTFPose] {
        if binding.weight == 0 { return target.poses }
        let animated = try source.sampled(sample, skeleton: plan.nodes)
        return try Self.transfer(plan, rest: source.poses, animated: animated, target: target,
                                 rootMotion: binding.rootMotion, weight: binding.weight)
    }

    /// Transfer one sampled skeleton, including sources with no mesh or glTF clip.
    static func transfer(_ plan: TransferPlan, rest: [GLTFPose], animated: [GLTFPose], target: GLTFScene,
                         rootMotion: Bool, weight: Float) throws -> [GLTFPose] {
        var local = target.poses
        var deltas = Array(repeating: Delta(), count: plan.steps.count)
        for (i, step) in plan.steps.enumerated() {
            let base = rest[step.source], pose = animated[step.source]
            var delta = step.parent < 0 ? Delta() : deltas[step.parent]
            if !step.root || rootMotion {
                var offset = step.sourceParent.direction(pose.translation - base.translation)
                if delta.rotation != identityRotation {
                    let rotation = GLTFAffine.trs(.zero, delta.rotation, V3(repeating: 1))
                    offset = rotation.direction(offset)
                    // A rotating armature above the skin can move its root pivot.
                    if step.root {
                        let pivot = step.sourceParent.direction(base.transform.t)
                        offset += rotation.direction(pivot) - pivot
                    }
                }
                delta.offset += offset
            } else {
                // Without root motion only travel goes: the root keeps its bob, so planted feet stay down.
                delta.offset.y += step.sourceParent.direction(pose.translation - base.translation).y
            }
            if pose.rotation != base.rotation {
                let r = base.rotation
                let q = compose(pose.rotation, V4(-r.x, -r.y, -r.z, r.w))
                let axis = step.sourceFrame.direction(V3(q.x, q.y, q.z))
                delta.rotation = compose(delta.rotation, V4(axis, q.w))
            }
            guard let target = step.destination else { deltas[i] = delta; continue }
            var transform = local[target.node].transform
            let position = transform.t
            let q = delta.rotation
            if q != identityRotation {
                let axis = target.frame.transposed(V3(q.x, q.y, q.z))
                let blended = try gltfSlerp(identityRotation, V4(axis, q.w), weight)
                let rotation = GLTFAffine.trs(.zero, blended, V3(repeating: 1))
                transform = rotation.applied(to: transform)
            }
            transform.t = position + target.inverse.direction(delta.offset) * (target.proportion * weight)
            local[target.node].matrix = transform
        }
        return local
    }
}

extension Model {
    /// Carries a point authored in the model's rest space along with a joint.
    /// This is independent of a particular mesh's inverse-bind palette.
    func jointDelta(_ joint: String, animation: String?, retarget: Retarget?, source: Model?,
                    time: Float, sample: PoseSample? = nil) -> GLTFAffine? {
        guard time.isFinite, let scene, let rig = scene.rig, let index = rig.byName[joint] else { return nil }
        let rest = rig.links[index].world
        guard let inverse = try? rest.linearInverse() else { return nil }
        guard animation == nil || retarget == nil else { return nil }
        if sample == nil && animation == nil && retarget == nil { return .identity }
        let motion = sample ?? PoseSample(current: ClipSample(clip: animation ?? retarget?.clip, time: time, loop: true))
        guard let local = try? pose(motion, binding: retarget, source: source) else { return nil }

        // Walk just the joint's ancestors, including non-joint helpers. No
        // geometry allocation or vertex skinning is needed for an attachment.
        var posed = GLTFAffine.identity, moved = false, i = index
        while i >= 0 {
            let link = rig.links[i], transform = local[link.node].transform
            moved = moved || transform != scene.poses[link.node].transform
            posed = transform.applied(to: posed)
            i = link.parent
        }
        if !moved { return .identity }
        var delta = posed.applied(to: inverse)
        delta.t -= delta.direction(rest.t)
        guard dot(delta.x, delta.x).isFinite, dot(delta.y, delta.y).isFinite,
              dot(delta.z, delta.z).isFinite, dot(delta.t, delta.t).isFinite else { return nil }
        return delta
    }
}
