import Foundation

/// How automatic weights are computed for a binding.
public struct AutoWeights: Codable, Sendable, Equatable {
    public enum Method: String, Codable, Sendable, CaseIterable {
        /// Inverse fourth power of the distance to each bone, then smoothed
        /// over the cage. Fast, and bleeds across gaps narrower than a limb.
        case distance
        /// Bone heat: each vertex is heated by its nearest bone when that
        /// bone is visible from it, and the heat diffuses over the surface.
        case heat
    }

    public var method: Method
    /// Smoothing passes over the cage after the distance method, 0...32.
    public var smoothing: Int
    /// The joints that may take weight; all of them when absent.
    public var joints: [String]?

    public init(method: Method = .heat, smoothing: Int = 2, joints: [String]? = nil) {
        self.method = method
        self.smoothing = smoothing
        self.joints = joints
    }

    /// What the weighting did, for judging whether to trust it.
    public struct Report: Codable, Sendable, Equatable {
        public var method: Method
        public var vertices: Int
        /// Joints that ended with weight.
        public var joints: Int
        /// Heat only: vertices whose nearest bone was hidden behind the
        /// surface, so they took their weights from neighbours.
        public var hidden = 0
        /// Heat only: vertices of shells in which no vertex saw a bone;
        /// they were heated by their nearest bone regardless.
        public var fallback = 0
        /// Heat only: the most solver iterations any joint needed.
        public var iterations = 0
        /// Vertices that had more than four influences before the cap.
        public var capped = 0
    }

    /// Below this a weight is dropped before the cap; what is left is renormalised.
    static let floor: Float = 0.002

    func weights(cage: PolyMesh, skeleton: Skeleton) throws -> (table: WeightTable, report: Report) {
        guard (0...32).contains(smoothing) else { throw ModelingError("smoothing must be 0...32") }
        let bones = skeleton.bones
        var allowed = [Bool](repeating: joints == nil, count: skeleton.joints.count)
        for name in joints ?? [] { allowed[try skeleton.joint(name)] = true }
        let active = allowed.indices.filter { allowed[$0] }
        guard !active.isEmpty else { throw ModelingError("Automatic weights need at least one joint") }
        var report = Report(method: method, vertices: cage.vertexCount, joints: 0)
        var table = WeightTable(joints: skeleton.joints.map(\.name), count: cage.vertexCount)
        switch method {
        case .distance: distance(&table, cage: cage, bones: bones, active: active)
        case .heat: try BoneHeat(cage: cage, bones: bones, active: active).solve(into: &table, report: &report)
        }
        for v in 0..<cage.vertexCount {
            for j in active where table[v, j] < Self.floor { table[v, j] = 0 }
            if active.filter({ table[v, $0] > 0 }).count > SkinBinding.maximumInfluences { report.capped += 1 }
            table.limit(v, to: SkinBinding.maximumInfluences)
            table.normalize(v)
        }
        report.joints = active.filter { j in (0..<cage.vertexCount).contains { table[$0, j] > 0 } }.count
        return (table, report)
    }

    private func distance(_ table: inout WeightTable, cage: PolyMesh, bones: [[Skeleton.Bone]], active: [Int]) {
        var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
        for p in cage.positions {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        // Keeps a vertex lying on a bone finite without changing anything visible.
        let epsilon = max(1e-12, 1e-8 * dot(high - low, high - low))
        for (v, p) in cage.positions.enumerated() {
            for j in active {
                let d = Skeleton.distance(p, to: bones[j])
                table[v, j] = 1 / ((d * d + epsilon) * (d * d + epsilon))
            }
            table.limit(v, to: SkinBinding.maximumInfluences)
            table.normalize(v)
        }
        let neighbours = (0..<cage.vertexCount).map(cage.neighbors)
        for _ in 0..<smoothing {
            let before = table
            for v in 0..<cage.vertexCount where !neighbours[v].isEmpty {
                for j in active {
                    var sum: Float = 0
                    for n in neighbours[v] { sum += before[n, j] }
                    table[v, j] = 0.5 * before[v, j] + 0.5 * sum / Float(neighbours[v].count)
                }
            }
        }
    }
}

extension Skeleton {
    typealias Bone = (a: V3, b: V3)

    /// Each joint's bones in model space: a segment from its head to every
    /// child's head; a joint without children reaches to its tail, or is a
    /// point at its head.
    var bones: [[Bone]] {
        let world = restWorld, parents = parents
        var result = [[Bone]](repeating: [], count: joints.count)
        for (j, p) in parents.enumerated() where p >= 0 { result[p].append((world[p].t, world[j].t)) }
        for j in joints.indices where result[j].isEmpty {
            result[j] = [(world[j].t, joints[j].tail.map(world[j].point) ?? world[j].t)]
        }
        return result
    }

    static func closest(_ p: V3, on bone: Bone) -> V3 {
        let d = bone.b - bone.a, squared = dot(d, d)
        return squared > 0 ? bone.a + d * min(1, max(0, dot(p - bone.a, d) / squared)) : bone.a
    }

    static func distance(_ p: V3, to bones: [Bone]) -> Float {
        bones.reduce(Float.infinity) { min($0, length(p - closest(p, on: $1))) }
    }
}
