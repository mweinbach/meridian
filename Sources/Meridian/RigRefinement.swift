import Foundation

/// A conforming, interpolating split. Original vertices retain their indices.
/// Boundary edges stay linear so UV charts and adjacent materials meet even
/// when the incident faces have different normals or refinement levels.
struct RigRefinement: Sendable {
    /// The two incident faces provide the same local constraint to the
    /// offline bake, the skinned draw, and an individual attachment query.
    struct Edge: Sendable {
        private let i, j, left: UInt32
        private var right: UInt32 = .max
        var a: Int { Int(i) }
        var b: Int { Int(j) }
        var shared: Bool { right != .max && right != left }

        init(_ i: UInt32, _ j: UInt32, _ other: UInt32) {
            self.i = i
            self.j = j
            left = other
        }

        mutating func join(_ other: UInt32) {
            // More than two incident triangles have no single tangent plane.
            right = right == .max ? other : left
        }

        /// Each child starts with half the parent's minimum altitude.
        /// Reserve space for all three edges to move at the same time.
        func bounded(_ point: V3, _ position: (Int) throws -> V3) rethrows -> V3 {
            let p = try position(a), q = try position(b), center = (p + q) * 0.5
            guard shared else { return center }
            let u = q - p, u2 = dot(u,u)
            func limit2(_ r: V3) -> Float {
                let v = r - p, w = r - q, area = cross(u,v)
                let longest = max(u2, dot(v,v), dot(w,w))
                return longest > 0 ? dot(area,area) / (64 * longest) : 0
            }
            let delta = point - center, d2 = dot(delta,delta)
            let bound = try min(limit2(position(Int(left))), limit2(position(Int(right))))
            return d2 > bound ? center + delta * sqrtf(bound / d2) : point
        }
    }
    let baseCount: Int
    var edges = [Edge]()
    var triangles = [UInt32]()
    var count: Int { baseCount + edges.count }

    init(_ input: [UInt32], vertices: Int) throws {
        baseCount = vertices
        guard !input.isEmpty, input.count.isMultiple(of: 3), vertices > 0,
              input.allSatisfy({ $0 < vertices }) else { throw GLTFError("Invalid triangles for refinement") }
        var indices = [UInt64: Int]()
        func split(_ i: UInt32, _ j: UInt32, _ other: UInt32) -> UInt32 {
            let key = UInt64(min(i,j)) << 32 | UInt64(max(i,j))
            if let offset = indices[key] {
                edges[offset].join(other)
                return UInt32(vertices + offset)
            }
            let offset = edges.count
            indices[key] = offset
            edges.append(Edge(i,j,other))
            return UInt32(vertices + offset)
        }
        triangles.reserveCapacity(input.count * 4)
        for i in stride(from: 0, to: input.count, by: 3) {
            let a = input[i], b = input[i+1], c = input[i+2]
            let ab = split(a,b,c), bc = split(b,c,a), ca = split(c,a,b)
            triangles.append(contentsOf: [a,ab,ca, ab,b,bc, ca,bc,c, ab,bc,ca])
        }
    }

    /// Recover the edge neighborhoods once at import. The generated vertex
    /// indices already form a dense table, so no hash map is needed here.
    init(recovering t: [UInt32], controls: Int, vertices: Int) throws {
        guard controls > 0, controls < vertices, t.count.isMultiple(of: 12) else {
            throw GLTFError("Invalid refinement control count")
        }
        baseCount = controls
        triangles = t
        edges = Array(repeating: Edge(.max,.max,.max), count: vertices - controls)
        func add(_ mid: UInt32, _ i: UInt32, _ j: UInt32, _ other: UInt32) throws {
            let k = Int(mid) - controls
            guard edges.indices.contains(k) else { throw GLTFError("Invalid refinement midpoint") }
            let edge = edges[k]
            if edge.a == UInt32.max {
                edges[k] = Edge(i,j,other)
            } else {
                guard (edge.a == i && edge.b == j) || (edge.a == j && edge.b == i) else {
                    throw GLTFError("Inconsistent refinement edge")
                }
                edges[k].join(other)
            }
        }
        for k in stride(from: 0, to: t.count, by: 12) {
            let a = t[k], b = t[k+4], c = t[k+8]
            let ab = t[k+1], bc = t[k+5], ca = t[k+2]
            guard max(a,b,c) < controls,
                  ab == t[k+3], ab == t[k+9], bc == t[k+7], bc == t[k+10],
                  ca == t[k+6], ca == t[k+11] else {
                throw GLTFError("Invalid refinement triangle group")
            }
            try add(ab,a,b,c)
            try add(bc,b,c,a)
            try add(ca,c,a,b)
        }
        guard !edges.contains(where: { $0.a == UInt32.max }) else { throw GLTFError("Unused refinement vertex") }
    }

    /// Changing joint weights across a narrow fold can move the skinned
    /// midpoint outside its neighbors even when both rest poses were valid.
    func constrain(_ vertices: inout [Vertex]) {
        guard vertices.count == count else { return }
        vertices.withUnsafeMutableBufferPointer { buffer in
            for (k,edge) in edges.enumerated() {
                let i = baseCount + k
                buffer[i].position = edge.bounded(buffer[i].position) { buffer[$0].position }
            }
        }
    }

    func midpoints(_ p: [V3], _ n: [V3]) -> [V3] {
        edges.map { edge in
            let i = edge.a, j = edge.b, center = (p[i] + p[j]) * 0.5
            guard edge.shared, dot(n[i], n[j]) > 0.5 else { return center }
            let d = p[j] - p[i]
            let offset = (n[j] * dot(n[j], d) - n[i] * dot(n[i], d)) * 0.125
            return edge.bounded(center + offset) { p[$0] }
        }
    }

    func normals(_ n: [V3]) -> [V3] {
        n + edges.map { edge in
            let sum = n[edge.a] + n[edge.b]
            return dot(sum, sum) > 1e-10 ? normalized(sum) : n[edge.a]
        }
    }

    /// Merge by joint identity before sorting. Averaging corresponding
    /// slots would attach a new vertex to the wrong limb at a joint.
    func transfer(joints: inout [SIMD4<UInt16>], weights: inout [V4]) throws {
        joints.reserveCapacity(count)
        weights.reserveCapacity(count)
        for edge in edges {
            let i = edge.a, j = edge.b
            if joints[i] == joints[j] && weights[i] == weights[j] {
                joints.append(joints[i])
                weights.append(weights[i])
                continue
            }
            var ids = SIMD8<UInt16>.zero, values = SIMD8<Float>.zero, used = 0
            for k in [i,j] {
                for s in 0..<4 where weights[k][s] > 0 {
                    let id = joints[k][s]
                    var slot = 0
                    while slot < used && ids[slot] != id { slot += 1 }
                    if slot == used { ids[slot] = id; used += 1 }
                    values[slot] += weights[k][s]
                }
            }
            var w = V4.zero, bones = SIMD4<UInt16>.zero
            for s in 0..<min(4, used) {
                var top = 0
                for j in 1..<used where values[j] > values[top] { top = j }
                w[s] = values[top]
                bones[s] = ids[top]
                values[top] = 0
            }
            let sum = w.sum()
            guard sum.isFinite && sum > 0 else { throw GLTFError("Missing joint weight") }
            weights.append(w / sum)
            joints.append(bones)
        }
    }
}
