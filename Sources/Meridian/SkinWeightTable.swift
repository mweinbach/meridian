import Foundation

/// Dense working copy of a binding's weights: one row per cage vertex, one
/// column per skeleton joint. Editing and building use it; the scene stores
/// the sparse `JointWeights`.
struct WeightTable: Equatable {
    let joints: [String]
    let count: Int
    private(set) var values: [Float]

    init(joints: [String], count: Int) {
        self.joints = joints
        self.count = count
        values = [Float](repeating: 0, count: count * joints.count)
    }

    /// Groups naming joints the skeleton lacks are ignored; validation reports them.
    init(_ groups: [JointWeights], skeleton: Skeleton, count: Int) {
        self.init(joints: skeleton.joints.map(\.name), count: count)
        for group in groups {
            guard let j = skeleton.index(of: group.joint) else { continue }
            for (v, w) in zip(group.vertices, group.weights) where v < count { self[v, j] = w }
        }
    }

    subscript(v: Int, j: Int) -> Float {
        get { values[v * joints.count + j] }
        set { values[v * joints.count + j] = newValue }
    }

    func total(_ v: Int) -> Float {
        var sum: Float = 0
        for j in joints.indices { sum += self[v, j] }
        return sum
    }

    /// Sparse groups in joint-name order, without zero weights.
    var groups: [JointWeights] {
        joints.indices.sorted { joints[$0] < joints[$1] }.compactMap { j in
            let vertices = (0..<count).filter { self[$0, j] > 0 }
            return vertices.isEmpty ? nil : JointWeights(joint: joints[j], vertices: vertices, weights: vertices.map { self[$0, j] })
        }
    }

    /// Scale a vertex's weights to sum to one. With `keeping`, that joint's
    /// weight stays and the others share what is left.
    mutating func normalize(_ v: Int, keeping locked: Int? = nil) {
        guard let locked else {
            let sum = total(v)
            guard sum > 0 else { return }
            for j in joints.indices { self[v, j] /= sum }
            return
        }
        let kept = min(1, self[v, locked]), others = total(v) - self[v, locked]
        self[v, locked] = kept
        guard others > 0 else { return }
        for j in joints.indices where j != locked { self[v, j] *= (1 - kept) / others }
    }

    /// Keep each vertex's `limit` largest weights; ties go to the lower joint index.
    mutating func limit(_ v: Int, to limit: Int) {
        let order = joints.indices.filter { self[v, $0] > 0 }.sorted { self[v, $0] > self[v, $1] || (self[v, $0] == self[v, $1] && $0 < $1) }
        for j in order.dropFirst(limit) { self[v, j] = 0 }
    }

    /// The strongest influences of a vertex, normalised and strongest first.
    /// A vertex without weights follows the first joint.
    func influences(_ v: Int, limit: Int = SkinBinding.maximumInfluences) -> [(joint: Int, weight: Float)] {
        Self.strongest(joints.indices.map { self[v, $0] }, limit: limit)
    }

    static func strongest(_ row: [Float], limit: Int) -> [(joint: Int, weight: Float)] {
        let order = row.indices.filter { row[$0] > 0 }.sorted { row[$0] > row[$1] || (row[$0] == row[$1] && $0 < $1) }.prefix(limit)
        let sum = order.reduce(Float(0)) { $0 + row[$1] }
        guard sum > 0 else { return [(0, 1)] }
        return order.map { ($0, row[$0] / sum) }
    }

    /// Vertices no joint moves.
    var unweighted: Int { (0..<count).filter { total($0) <= 0 }.count }
}
