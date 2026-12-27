import Foundation

/// Import settings are transient. The saved scene only needs the resulting clip.
public struct BVHOptions: Sendable, Equatable {
    public enum Handedness: String, Sendable, CaseIterable { case right, left }
    public enum Up: String, Sendable, CaseIterable { case y, z }
    public enum Rest: String, Sendable, CaseIterable { case offsets, firstFrame }
    public enum Root: String, Sendable, CaseIterable { case travel, inPlace, accumulate }

    public var metersPerUnit = 0.01
    public var handedness = Handedness.right
    public var up = Up.y
    public var rest = Rest.offsets
    public var root = Root.travel
    /// Source name to target name. Other joints use exact names then humanoid aliases.
    public var bones: [String: String] = [:]
    public var ignore: Set<String> = []
    public var smoothing = 0.0
    public var detectContacts = false
    public var locks: [BVHFootLock] = []

    public init() {}

    /// Coordinates are polar vectors. Rotation axes are axial vectors, so
    /// changing handedness also reverses the sign of each rotation angle.
    func axes(_ v: D3) -> D3 {
        // Reflect model depth after moving up to +Y so +Z-up stays up for
        // either handedness.
        let p = up == .y ? v : D3(v.x, v.z, -v.y)
        return handedness == .left ? D3(p.x, p.y, -p.z) : p
    }
}

public struct BVHPreview: Encodable, Sendable {
    public let frames: Int
    public let frameTime: Double
    public let ticks: Int
    public let source: [String]
    public let target: [String]
    public let bones: [String: String]
    public let unmatchedSource, unmatchedTarget: [String]
    public let warnings: [String]
    /// An incomplete mapping remains editable even if its hierarchy cannot be baked.
    public let problem: String?
}

extension BVHMotion {
    /// Compose intrinsic rotations in declared order, including the much less
    /// common translated child and interleaved position channels.
    func frame(_ index: Int, _ options: BVHOptions, base: [GLTFPose]) -> [GLTFPose] {
        var cursor = width * index
        var poses = base
        for (i, joint) in joints.enumerated() {
            var q = TrackRotation.identity, t = D3.zero
            for channel in joint.channels {
                let value = values[cursor]
                cursor += 1
                let axis = options.axes(channel.axis)
                switch channel {
                case .Xposition, .Yposition, .Zposition:
                    t += q.rotate(axis * (value * options.metersPerUnit))
                case .Xrotation, .Yrotation, .Zrotation:
                    let radians = value * (options.handedness == .left ? -Double.pi / 180 : Double.pi / 180)
                    q = (q * TrackRotation(axis: axis, angle: radians)).normalized
                }
            }
            poses[i].translation += V3(t)
            poses[i].rotation = q.gltf
        }
        return poses
    }

    public func preview(on target: Model, options: BVHOptions = BVHOptions()) throws -> BVHPreview {
        try BVHBinding(self, target, options).preview
    }
}

/// Compile a skeleton-only transfer. The target keeps its own bone lengths,
/// pre-rotations and rest offsets. Displacements already have explicit units.
struct BVHBinding {
    let target: GLTFScene
    let base, rest: [GLTFPose]
    let plan: TransferPlan?
    let preview: BVHPreview
    let mapped: [Int]
    let root: Int?

    init(_ motion: BVHMotion, _ model: Model, _ options: BVHOptions) throws {
        guard let scene = model.scene, let rig = scene.rig else { throw TrackError("BVH needs a skinned target model") }
        guard (1e-8...1e4).contains(options.metersPerUnit) else { throw TrackError("Meters per unit must be 1e-8...10000") }
        let names = motion.joints.map(\.name)
        for name in options.ignore.sorted() {
            guard names.contains(name) else { throw TrackError("Unknown skipped BVH joint '\(name)'") }
            guard options.bones[name] == nil else { throw TrackError("Cannot both skip and map '\(name)'") }
        }
        let nodes = motion.joints.map { joint in
            GLTFDocument.Node(name: joint.name, mesh: nil, skin: nil, children: nil,
                              translation: V3(options.axes(joint.offset) * options.metersPerUnit), scale: nil,
                              rotation: nil, matrix: nil, weights: nil, extras: nil)
        }
        let base = try nodes.map { try GLTFPose($0, mesh: nil) }
        let first = motion.frame(0, options, base: base)
        var rest = options.rest == .firstFrame ? first : base
        // Root position often encodes the capture volume's origin and actor's
        // height. Start on the target's own hips and keep displacement from there.
        rest[0].translation = first[0].translation
        let order = Array(nodes.indices)
        let source = GLTFRig(nodes: nodes, order: order, parent: motion.joints.map(\.parent), poses: rest, joints: Set(order))
        let match = try TransferPlan.matches(options.bones, source, rig, ignoring: options.ignore)
        let mapped = match.filter { $0 >= 0 }
        var bones: [String: String] = [:]
        for i in match.indices where match[i] >= 0 { bones[names[i]] = rig.links[match[i]].name }
        let taken = Set(bones.values)
        var warnings: [String] = []
        if match[0] < 0 { warnings.append("Unmapped root \(names[0]). Its motion passes to the first mapped descendants.") }
        let loose = names.filter { bones[$0] == nil && !options.ignore.contains($0) }
        if !loose.isEmpty { warnings.append("\(loose.count) unmatched source joints. Unmapped helpers still drive mapped children.") }
        var plan: TransferPlan?, problem: String?, root: Int?
        do {
            let compiled = try TransferPlan(match, source, rig, scaleBySpan: false)
            guard compiled.nodes.contains(where: { !motion.joints[$0].channels.isEmpty }) else {
                throw TrackError("No motion channels drive the matched joints")
            }
            let roots = compiled.steps.filter { $0.root && $0.destination != nil }
            if roots.count == 1 { root = match[roots[0].source] }
            if root == nil && options.root != .travel { throw TrackError("Map one root joint for in-place or accumulating motion") }
            for i in mapped where scene.poses[rig.links[i].node].matrix != nil {
                throw TrackError("Target joint \(rig.links[i].name!) has a fixed matrix. Skip it or choose another joint.")
            }
            plan = compiled
        } catch { problem = (error as? LocalizedError)?.errorDescription ?? String(describing: error) }
        self.target = scene
        self.base = base
        self.rest = rest
        self.plan = plan
        self.mapped = mapped.sorted()
        self.root = root
        preview = BVHPreview(frames: motion.frameCount, frameTime: motion.frameTime, ticks: motion.ticks,
                             source: names, target: rig.names, bones: bones, unmatchedSource: loose,
                             unmatchedTarget: rig.names.filter { !taken.contains($0) }, warnings: warnings, problem: problem)
    }

    /// Interpolate joint orientations, never Euler angles. Adjacent project
    /// ticks usually share at least one source frame.
    func sample(_ motion: BVHMotion, _ options: BVHOptions, joints: [Int]) throws -> [JointSamples] {
        guard let plan, let skeleton = target.rig else { throw TrackError(preview.problem ?? "Invalid BVH mapping") }
        guard (0...1).contains(options.smoothing) else { throw TrackError("Smoothing must be in 0...1") }
        guard joints.count <= 2_000_000 / (motion.ticks + 1) else { throw TrackError("BVH exceeds two million mapped joint ticks") }
        var samples = Array(repeating: JointSamples(), count: joints.count)
        var previous = -1, a = base, b = base
        for tick in 0...motion.ticks {
            let last = motion.frameCount - 1
            let f = tick == motion.ticks ? Double(last) : min(Double(last), Double(tick) / (60 * motion.frameTime))
            let frame = Int(f)
            if previous != frame {
                a = frame == previous + 1 && previous >= 0 ? b : motion.frame(frame, options, base: base)
                b = frame == last ? a : motion.frame(frame + 1, options, base: base)
                previous = frame
            }
            let u = f - Double(frame)
            var pose = a
            if u > 0 {
                for i in plan.nodes {
                    pose[i].translation += (b[i].translation - a[i].translation) * Float(u)
                    pose[i].rotation = TrackRotation(a[i].rotation).slerp(TrackRotation(b[i].rotation), u).normalized.gltf
                }
            }
            let local = try RetargetPose.transfer(plan, rest: rest, animated: pose, target: target, rootMotion: true, weight: 1)
            for (j, link) in joints.enumerated() {
                let node = skeleton.links[link].node, transform = local[node].transform
                let basis = target.poses[node]
                let delta = (TrackRotation(basis.rotation).conjugate * TrackRotation(transform.decomposed.rotation)).normalized
                samples[j].rotation.append(delta)
                samples[j].translation.append(D3(transform.t - basis.translation))
            }
        }
        if options.smoothing > 0 {
            for i in samples.indices { samples[i].smoothBVH(options.smoothing) }
        }
        return samples
    }
}

extension JointSamples {
    /// Pull towards the neighbours' midpoint, bounded to 2 cm and five
    /// degrees per tick, leaving endpoints and constant velocity untouched.
    mutating func smoothBVH(_ strength: Double) {
        let t = translation, q = rotation
        for i in 1..<(q.count - 1) {
            let shift = ((t[i - 1] + t[i + 1]) * 0.5 - t[i]) * (strength * 0.5)
            translation[i] += shift * (0.02 / max(0.02, norm(shift)))
            let middle = q[i - 1].slerp(q[i + 1], 0.5)
            let angle = q[i].angle(to: middle)
            let blend = min(strength * 0.5, (.pi / 36) / max(1e-9, angle))
            rotation[i] = q[i].slerp(middle, blend).normalized
        }
    }
}
