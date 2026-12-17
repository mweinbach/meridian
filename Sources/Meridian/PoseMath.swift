import Foundation

/// glTF stores (x, y, z, w) in single precision; TrackRotation keeps w first
/// in double precision. Their matrices agree, so the bits convert directly.
extension TrackRotation {
    static let identity = TrackRotation(w: 1, x: 0, y: 0, z: 0)

    init(_ q: V4) { self.init(w: Double(q.w), x: Double(q.x), y: Double(q.y), z: Double(q.z)) }

    init(axis: D3, angle: Double) {
        let n = (axis * axis).sum().squareRoot()
        guard n > 0, angle.isFinite else { self = .identity; return }
        let s = sin(angle / 2) / n
        self.init(w: cos(angle / 2), x: axis.x * s, y: axis.y * s, z: axis.z * s)
    }

    var gltf: V4 { V4(Float(x), Float(y), Float(z), Float(w)) }

    /// Angle of the shortest equivalent turn, in 0...π.
    var angle: Double { 2 * atan2((x * x + y * y + z * z).squareRoot(), abs(w)) }

    func angle(to other: Self) -> Double { (conjugate * other).angle }

    func rotate(_ v: D3) -> D3 {
        let u = D3(x, y, z), t = 2 * cross3(u, v)
        return v + t * w + cross3(u, t)
    }

    /// Partial turn from the identity, for weights and influences.
    func scaled(_ t: Double) -> Self { TrackRotation.identity.slerp(self, t) }

    /// Orientation of a yaw, pitch and roll curve triple sharing key ticks.
    /// Matches property-track rotation: slerp for linear keys, squad for Bezier.
    static func sample(_ channels: [Curve], at time: Double) -> Self {
        let lead = channels[0]
        var t = time
        if let first = lead.keys.first, let last = lead.keys.last {
            let side = t < first.tick ? lead.before : (t > last.tick ? lead.after : nil)
            if let side, side != .hold && side != .linear { t = lead.folded(t, mode: side == .pingPong ? .pingPong : .cycle).tick }
        }
        let i = lead.segment(containing: t)
        func orientation(_ k: Int) -> Self {
            Self(yaw: channels[0].keys[k].value, pitch: channels[1].keys[k].value, roll: channels[2].keys[k].value)
        }
        let key = lead.keys[i]
        guard i + 1 < lead.keys.count, t > key.tick, key.shape != .constant else { return orientation(i) }
        let lo = max(0, i - 1), hi = min(lead.keys.count - 1, i + 2)
        var q: [Int: Self] = [i: orientation(i)]
        for k in (i + 1)...hi { q[k] = orientation(k).near(q[k - 1]!) }
        if lo < i { q[lo] = orientation(lo).near(q[i]!) }
        var u = (t - key.tick) / (lead.keys[i + 1].tick - key.tick)
        if key.shape == .linear {
            if let easing = key.easing { u = easing(u) }
            return q[i]!.slerp(q[i + 1]!, u)
        }
        let a = Self.control(q[i - 1], q[i]!, q[i + 1])
        let b = Self.control(q[i], q[i + 1]!, q[i + 2])
        return Self.squad(q[i]!, q[i + 1]!, a, b, u)
    }

    /// Quaternion of an orthonormal, right-handed basis given by its columns.
    init(columns x: D3, _ y: D3, _ z: D3) {
        let trace = x.x + y.y + z.z
        if trace > 0 {
            let s = (trace + 1).squareRoot() * 2
            self.init(w: s / 4, x: (y.z - z.y) / s, y: (z.x - x.z) / s, z: (x.y - y.x) / s)
        } else if x.x > y.y && x.x > z.z {
            let s = (1 + x.x - y.y - z.z).squareRoot() * 2
            self.init(w: (y.z - z.y) / s, x: s / 4, y: (y.x + x.y) / s, z: (z.x + x.z) / s)
        } else if y.y > z.z {
            let s = (1 + y.y - x.x - z.z).squareRoot() * 2
            self.init(w: (z.x - x.z) / s, x: (y.x + x.y) / s, y: s / 4, z: (z.y + y.z) / s)
        } else {
            let s = (1 + z.z - x.x - y.y).squareRoot() * 2
            self.init(w: (x.y - y.x) / s, x: (z.x + x.z) / s, y: (z.y + y.z) / s, z: s / 4)
        }
        self = normalized
    }
}

func cross3(_ a: D3, _ b: D3) -> D3 { D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }

/// One joint's local transform as offsets from its rest pose: a turn in the
/// joint's own axes, a translation in its parent's space and a scale factor.
public struct JointOffset: Codable, Equatable, Sendable {
    /// Yaw, pitch and roll in radians, the same convention as entity rotation.
    public var rotation: [Double]
    public var translation: [Double]
    public var scale: [Double]

    public init(rotation: [Double] = [0, 0, 0], translation: [Double] = [0, 0, 0], scale: [Double] = [1, 1, 1]) {
        self.rotation = rotation
        self.translation = translation
        self.scale = scale
    }

    init(rest: GLTFPose, posed source: GLTFPose) {
        // A retargeted joint arrives as a matrix; read its components.
        var posed = source
        if posed.matrix != nil && rest.matrix == nil { posed.setLocal(posed.transform) }
        let r = TrackRotation(rest.rotation).conjugate * TrackRotation(posed.rotation)
        rotation = r.normalized.angles
        translation = (0..<3).map { Double(posed.translation[$0] - rest.translation[$0]) }
        scale = (0..<3).map { rest.scale[$0] == 0 ? 1 : Double(posed.scale[$0] / rest.scale[$0]) }
    }

    var turn: TrackRotation { TrackRotation(yaw: rotation[0], pitch: rotation[1], roll: rotation[2]) }

    func applied(to rest: GLTFPose) -> GLTFPose {
        var pose = rest
        pose.rotation = (TrackRotation(rest.rotation) * turn).normalized.gltf
        pose.translation = rest.translation + V3(Float(translation[0]), Float(translation[1]), Float(translation[2]))
        pose.scale = rest.scale * V3(Float(scale[0]), Float(scale[1]), Float(scale[2]))
        return pose
    }
}

extension GLTFAffine {
    /// Translation, rotation and per-axis scale of a transform without shear.
    /// A reflection is carried by a negative x scale.
    var decomposed: (translation: V3, rotation: V4, scale: V3) {
        var sx = length(x)
        let sy = length(y), sz = length(z)
        if dot(cross(x, y), z) < 0 { sx = -sx }
        func unit(_ v: V3, _ s: Float) -> D3 { s == 0 ? D3(0, 0, 0) : D3(v / s) }
        let q = TrackRotation(columns: unit(x, sx), unit(y, sy), unit(z, sz))
        return (t, q.gltf, V3(sx, sy, sz))
    }

    /// Replace only the linear part's rotation, keeping axis lengths.
    func rotated(by turn: TrackRotation) -> Self {
        func r(_ v: V3) -> V3 { V3(turn.rotate(D3(v))) }
        return Self(x: r(x), y: r(y), z: r(z), t: t)
    }
}

extension GLTFPose {
    /// Write a world-space linear frame back into this node's local TRS.
    mutating func setLocal(_ transform: GLTFAffine) {
        let parts = transform.decomposed
        matrix = nil
        translation = parts.translation
        rotation = parts.rotation
        scale = parts.scale
    }
}

/// World frames of every rig link for a local pose, in model space.
struct PoseFrames {
    let rig: GLTFRig
    private(set) var frames: [GLTFAffine]

    init(_ rig: GLTFRig, local: [GLTFPose]) {
        self.rig = rig
        frames = []
        frames.reserveCapacity(rig.links.count)
        for link in rig.links {
            let transform = local[link.node].transform
            frames.append(link.parent < 0 ? transform : frames[link.parent].applied(to: transform))
        }
    }

    func parent(_ index: Int) -> GLTFAffine {
        let p = rig.links[index].parent
        return p < 0 ? .identity : frames[p]
    }

    /// Recompute a link and everything below it after its local pose changed.
    mutating func refresh(from index: Int, local: [GLTFPose]) {
        for i in index..<rig.links.count {
            let link = rig.links[i]
            guard i == index || link.parent >= index else { continue }
            let transform = local[link.node].transform
            frames[i] = link.parent < 0 ? transform : frames[link.parent].applied(to: transform)
        }
    }

    /// Turn a link's world frame about its own origin, keeping the local translation.
    mutating func turn(_ index: Int, by turn: TrackRotation, local: inout [GLTFPose]) throws {
        let node = rig.links[index].node
        let world = frames[index].rotated(by: turn)
        var transform = try parent(index).linearInverse().applied(to: world)
        transform.t = local[node].transform.t
        let keep = local[node].weights
        local[node].setLocal(transform)
        local[node].weights = keep
        refresh(from: index, local: local)
    }

    /// Model-space rotation of a link's frame with scale removed.
    func orientation(_ index: Int) -> TrackRotation { TrackRotation(frames[index].decomposed.rotation) }
}
