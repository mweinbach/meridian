import Foundation

private func product(_ a: V4, _ b: V4) -> Float {
    a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
}

private func quaternion(_ value: V4) throws -> V4 {
    let norm = product(value, value).squareRoot()
    guard norm > 0, norm.isFinite else { throw GLTFError("Invalid rotation quaternion") }
    return value / norm
}

/// Shortest arc between unit quaternions. Normalize again after interpolation.
func gltfSlerp(_ q: V4, _ r: V4, _ f: Float) throws -> V4 {
    let cosine = product(q, r)
    let next = cosine < 0 ? -r : r
    if abs(cosine) >= 0.9995 { return try quaternion(q * (1 - f) + next * f) }
    let angle = acosf(abs(cosine))
    return try quaternion(q * sinf(angle * (1 - f)) + next * sinf(angle * f))
}

/// Column-major 3×4 affine transforms. Keep the full linear part, including
/// shear introduced by composing rotations with nonuniform scales.
struct GLTFAffine: Sendable, Equatable {
    var x, y, z, t: V3
    static let identity = Self(x: V3(1, 0, 0), y: V3(0, 1, 0), z: V3(0, 0, 1), t: .zero)
    static let zero = Self(x: .zero, y: .zero, z: .zero, t: .zero)

    func direction(_ v: V3) -> V3 { x * v.x + y * v.y + z * v.z }
    func point(_ v: V3) -> V3 { direction(v) + t }
    func applied(to m: Self) -> Self {
        Self(x: direction(m.x), y: direction(m.y), z: direction(m.z), t: point(m.t))
    }
    mutating func add(_ m: Self, weight: Float) {
        x += m.x * weight
        y += m.y * weight
        z += m.z * weight
        t += m.t * weight
    }
    // Inverse transpose up to a positive scalar, removed by normalization.
    var normals: (matrix: Self, reversed: Bool) {
        let a = cross(y, z), b = cross(z, x), c = cross(x, y)
        let reversed = dot(a, x) < 0
        let m = reversed ? Self(x: -a, y: -b, z: -c, t: .zero) : Self(x: a, y: b, z: c, t: .zero)
        return (m, reversed)
    }
}

struct GLTFPose: Sendable {
    var matrix: GLTFAffine?
    var translation, scale: V3
    var rotation: V4
    var weights: [Float]

    init(_ node: GLTFDocument.Node, mesh: GLTFDocument.Geometry?) throws {
        if let a = node.matrix {
            guard node.rotation == nil, node.scale == nil, node.translation == nil,
                  a.count == 16, a[3] == 0, a[7] == 0, a[11] == 0, a[15] == 1
            else { throw GLTFError("Expected an affine matrix or TRS, not both") }
            matrix = GLTFAffine(x: V3(a[0], a[1], a[2]), y: V3(a[4], a[5], a[6]),
                                z: V3(a[8], a[9], a[10]), t: V3(a[12], a[13], a[14]))
        } else {
            matrix = nil
        }
        rotation = try quaternion(node.rotation ?? V4(0, 0, 0, 1))
        translation = node.translation ?? .zero
        scale = node.scale ?? V3(repeating: 1)
        let count = mesh?.primitives.first?.targets?.count ?? 0
        weights = node.weights ?? mesh?.weights ?? Array(repeating: 0, count: count)
        guard weights.count == count else { throw GLTFError("Mismatched morph weights") }
    }

    var transform: GLTFAffine {
        if let matrix { return matrix }
        return .trs(translation, rotation, scale)
    }
}

extension GLTFAffine {
    static func trs(_ translation: V3, _ rotation: V4, _ scale: V3) -> Self {
        let x = rotation.x, y = rotation.y, z = rotation.z, w = rotation.w
        let u = V3(1 - 2 * (y * y + z * z), 2 * (x * y + w * z), 2 * (x * z - w * y))
        let v = V3(2 * (x * y - w * z), 1 - 2 * (x * x + z * z), 2 * (y * z + w * x))
        let n = V3(2 * (x * z + w * y), 2 * (y * z - w * x), 1 - 2 * (x * x + y * y))
        return GLTFAffine(x: u * scale.x, y: v * scale.y, z: n * scale.z, t: translation)
    }
}

struct GLTFClip: Sendable {
    let name: String
    private let channels: [Channel]
    let duration: Float
    /// Set for clips authored in the scene library instead of imported.
    let authored: AuthoredClip?

    init(name: String, authored: AuthoredClip) {
        self.name = name
        channels = []
        duration = Float(authored.ticks / 60)
        self.authored = authored
    }

    init(_ animation: GLTFDocument.Animation, name: String, poses: [GLTFPose], source: GLTFSource) throws {
        self.name = name
        var tracks: [Channel] = []
        var end: Float = 0
        var paths: [Int: Set<String>] = [:]
        for channel in animation.channels {
            guard let index = channel.target.node else { continue }
            let pose = try poses.gltf(index, "animation node")
            let sampler = try animation.samplers.gltf(channel.sampler, "animation sampler")
            guard pose.matrix == nil, paths[index, default: []].insert(channel.target.path).inserted else {
                throw GLTFError("Animated nodes require unique TRS or morph weight channels")
            }
            let track = try Channel(index, channel.target.path, sampler, pose, source)
            end = max(end, track.times[track.times.count - 1])
            tracks.append(track)
        }
        guard !tracks.isEmpty else { throw GLTFError("No animation targets in \(name)") }
        channels = tracks
        duration = end
        authored = nil
    }

    func collectKeyTimes(into result: inout Set<Float>) {
        for channel in channels { result.formUnion(channel.times) }
    }

    func drives(_ nodes: Set<Int>) -> Bool {
        if let authored { return authored.drives(nodes) }
        return channels.contains { ($0.path == .translation || $0.path == .rotation) && nodes.contains($0.node) }
    }

    func apply(time: Float, to poses: inout [GLTFPose], skeleton: Set<Int>? = nil, loop: Bool = true) throws {
        if let authored { return authored.apply(time: time, to: &poses, skeleton: skeleton, loop: loop) }
        var t = loop && duration > 0 ? time.truncatingRemainder(dividingBy: duration) : max(0, min(duration, time))
        if t < 0 { t += duration }
        for channel in channels {
            if let skeleton, (channel.path != .rotation && channel.path != .translation) || !skeleton.contains(channel.node) { continue }
            try channel.sample(t, pose: &poses[channel.node])
        }
    }

    private struct Channel: Sendable {
        enum Path: String, Sendable { case translation, rotation, scale, weights }
        enum Interpolation: String, Sendable { case linear = "LINEAR", step = "STEP", cubic = "CUBICSPLINE" }
        let node: Int
        let path: Path
        let mode: Interpolation
        let times: [Float]
        let values: [V4]
        let width: Int

        init(_ node: Int, _ target: String, _ sampler: GLTFDocument.Animation.Sampler,
             _ pose: GLTFPose, _ source: GLTFSource) throws {
            guard let path = Path(rawValue: target), let mode = Interpolation(rawValue: sampler.interpolation ?? "LINEAR")
            else { throw GLTFError("Unsupported animation target or interpolation") }
            self.node = node
            self.path = path
            self.mode = mode
            let input = try source.accessor(sampler.input)
            guard input.componentType == 5126 else { throw GLTFError("Animation times must be floats") }
            times = try source.values(sampler.input, "SCALAR", zero: Float.zero) { try $0.scalar() }
            var last: Float = -1
            for t in times {
                guard t >= 0, t > last else { throw GLTFError("Animation times must be strictly increasing") }
                last = t
            }
            width = path == .weights ? pose.weights.count : 1
            guard width > 0 else { throw GLTFError("Weight channel on mesh without morph targets") }
            let count = times.count * width * (mode == .cubic ? 3 : 1)
            let type = path == .rotation ? "VEC4" : path == .weights ? "SCALAR" : "VEC3"
            values = try source.values(sampler.output, type, count: count, zero: V4.zero) { e in
                switch path {
                case .weights: return try V4(e.scalar(), 0, 0, 0)
                case .rotation: return try e.vector4()
                case .translation, .scale: return try V4(e.vector(), 0)
                }
            }
            if path == .rotation {
                let step = mode == .cubic ? 3 : 1
                for i in times.indices { _ = try quaternion(values[i * step + step / 2]) }
            }
        }

        func sample(_ t: Float, pose: inout GLTFPose) throws {
            var left = 0, right = times.count
            while right - left > 1 {
                let middle = (left + right) / 2
                if times[middle] <= t { left = middle } else { right = middle }
            }
            let dt = right < times.count ? times[right] - times[left] : 0
            let f = dt > 0 ? max(0, (t - times[left]) / dt) : 0
            func interpolate(_ i: Int) throws -> V4 {
                let size = mode == .cubic ? 3 : 1
                let k = (left * size + size / 2) * width + i
                let a = values[k]
                if mode == .step || f == 0 { return a }
                let b = values[k + size * width]
                if mode == .cubic {
                    // glTF cubic tangents are derivatives per second, not per key.
                    let h = f * f * (3 - 2 * f)
                    let outgoing = values[k + width] * (dt * f * (1 - f) * (1 - f))
                    let incoming = values[k + 2 * width] * (dt * f * f * (f - 1))
                    return a * (1 - h) + b * h + outgoing + incoming
                }
                if path != .rotation { return a * (1 - f) + b * f }
                return try gltfSlerp(quaternion(a), quaternion(b), f)
            }
            if path == .weights {
                for i in 0..<width { pose.weights[i] = try interpolate(i).x }
            } else {
                let v = try interpolate(0)
                if path == .rotation { pose.rotation = try quaternion(v) }
                else if path == .translation { pose.translation = V3(v.x, v.y, v.z) }
                else { pose.scale = V3(v.x, v.y, v.z) }
            }
        }
    }
}
