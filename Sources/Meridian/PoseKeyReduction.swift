import Foundation

/// Error bounds for turning dense samples into keys. Rotation is radians of
/// orientation error, translation is meters, scale is a ratio and weight is
/// a morph weight. Zero keeps every sample that changes the motion.
public struct PoseTolerance: Codable, Equatable, Sendable {
    public var rotation, translation, scale, weight: Double

    public init(rotation: Double = 0.002, translation: Double = 0.0005, scale: Double = 0.001, weight: Double = 0.001) {
        self.rotation = rotation
        self.translation = translation
        self.scale = scale
        self.weight = weight
    }

    var isValid: Bool { [rotation, translation, scale, weight].allSatisfy { $0.isFinite && (0...1).contains($0) } }
}

/// Douglas–Peucker over samples at consecutive ticks: keep the sample that
/// breaks the bound worst, then recurse on both halves. Interpolation between
/// kept samples is linear for vectors and slerp for orientations, matching how
/// linear keys evaluate, so every dropped sample stays within the bound.
enum KeyReduction {
    static func indices(count: Int, tolerance: Double, error: (Int, Int, Int) -> Double) -> [Int] {
        guard count > 2 else { return Array(0..<count) }
        var keep = [false] + Array(repeating: false, count: count - 2) + [false]
        keep[0] = true
        keep[count - 1] = true
        var spans = [(0, count - 1)]
        while let (a, b) = spans.popLast() {
            guard b - a > 1 else { continue }
            var worst = -1.0, at = -1
            for i in (a + 1)..<b {
                let e = error(a, b, i)
                if e > worst { worst = e; at = i }
            }
            guard worst > tolerance else { continue }
            keep[at] = true
            spans.append((a, at))
            spans.append((at, b))
        }
        return keep.indices.filter { keep[$0] }
    }

    static func vectors(_ samples: [D3], tolerance: Double) -> [Int] {
        indices(count: samples.count, tolerance: tolerance) { a, b, i in
            let u = Double(i - a) / Double(b - a)
            let d = samples[a] + (samples[b] - samples[a]) * u - samples[i]
            return (d * d).sum().squareRoot()
        }
    }

    static func scalars(_ samples: [Double], tolerance: Double) -> [Int] {
        indices(count: samples.count, tolerance: tolerance) { a, b, i in
            let u = Double(i - a) / Double(b - a)
            return abs(samples[a] + (samples[b] - samples[a]) * u - samples[i])
        }
    }

    /// Samples must already be walked into one hemisphere.
    static func rotations(_ samples: [TrackRotation], tolerance: Double) -> [Int] {
        indices(count: samples.count, tolerance: tolerance) { a, b, i in
            samples[a].slerp(samples[b], Double(i - a) / Double(b - a)).angle(to: samples[i])
        }
    }

    static func walked(_ samples: [TrackRotation]) -> [TrackRotation] {
        var out: [TrackRotation] = []
        out.reserveCapacity(samples.count)
        for q in samples { out.append(out.last.map { q.near($0) } ?? q) }
        return out
    }

    /// Linear keys at the kept samples, which sit `step` ticks apart from `start`.
    static func curves(_ channels: [[Double]], keep: [Int], start: Double, step: Double = 1) throws -> [Curve] {
        guard keep.count <= Curve.maximumKeys else {
            throw TrackError("Reduction kept \(keep.count) keys, over \(Curve.maximumKeys); raise the tolerance")
        }
        return channels.map { values in
            Curve(keys: keep.map { CurveKey(tick: start + Double($0) * step, value: values[$0], interpolation: .linear) })
        }
    }
}

/// Dense per-tick local offsets for one joint, reduced to curves on demand.
struct JointSamples {
    var rotation: [TrackRotation] = []
    var translation: [D3] = []
    var scale: [D3] = []

    mutating func append(rest: GLTFPose, posed: GLTFPose) {
        rotation.append((TrackRotation(rest.rotation).conjugate * TrackRotation(posed.rotation)).normalized)
        translation.append(D3(posed.translation - rest.translation))
        scale.append(D3((0..<3).map { rest.scale[$0] == 0 ? 1 : Double(posed.scale[$0] / rest.scale[$0]) }))
    }

    /// Curves for the channels that leave rest by more than the bound. With
    /// `keepAll`, every channel is written even when it rests.
    func curves(_ tolerance: PoseTolerance, start: Double, keepAll: Bool = false) throws
        -> (rotation: [Curve]?, translation: [Curve]?, scale: [Curve]?) {
        var r: [Curve]?, t: [Curve]?, s: [Curve]?
        if keepAll || rotation.contains(where: { $0.angle > tolerance.rotation }) {
            let walked = KeyReduction.walked(rotation)
            let keep = KeyReduction.rotations(walked, tolerance: tolerance.rotation)
            let angles = keep.map { walked[$0].angles }
            var channels = Array(repeating: Array(repeating: 0.0, count: walked.count), count: 3)
            for (n, i) in keep.enumerated() { for c in 0..<3 { channels[c][i] = angles[n][c] } }
            r = try KeyReduction.curves(channels, keep: keep, start: start)
        }
        func vector(_ samples: [D3], rest: D3, _ bound: Double) throws -> [Curve]? {
            guard keepAll || samples.contains(where: { (($0 - rest) * ($0 - rest)).sum().squareRoot() > bound }) else { return nil }
            let keep = KeyReduction.vectors(samples, tolerance: bound)
            return try KeyReduction.curves((0..<3).map { c in samples.map { $0[c] } }, keep: keep, start: start)
        }
        t = try vector(translation, rest: D3(0, 0, 0), tolerance.translation)
        s = try vector(scale, rest: D3(1, 1, 1), tolerance.scale)
        return (r, t, s)
    }
}
