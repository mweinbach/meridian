import Foundation

/// Points and constraint segments that other triangles leave on one triangle.
struct MeshBooleanCut {
    var points: [Int32] = []
    var segments: [SIMD2<Int32>] = []
}

/// Where a face stands relative to the other operand.
enum MeshBooleanStanding: UInt8 {
    case outside, inside, shared, opposed
}

/// One operand: welded connectivity, the cuts made into its triangles and,
/// after triangulation, the faces of its refined surface.
struct MeshBooleanSide {
    let mesh: Mesh
    let topology: MeshRepairTopology
    /// Offset of this operand's points among the input vertices.
    let base: Int32
    var low: [V3] = [], high: [V3] = []
    var cuts: [Int32: MeshBooleanCut] = [:]
    var edgePoints: [UInt32: [Int32]] = [:]
    /// Triangles of the other operand in the same plane, and whether they face the same way.
    var coplanar: [Int32: [(triangle: Int32, same: Bool)]] = [:]
    /// Three point ids per face. Face t < triangleCount is source triangle t
    /// when uncut; the pieces of cut triangles follow.
    var faceCorners: [Int32] = []
    var faceSource: [Int32] = []
    /// Relation of each face corner to its source triangle: 0...2 a corner,
    /// 3...5 on the edge leaving that corner, 6 interior.
    var faceTags: [UInt8] = []
    var alive: [Bool] = []
    var standing: [MeshBooleanStanding] = []
    /// Faces that replace each cut triangle.
    var pieces: [Int32: Range<Int>] = [:]
    /// Pairs of pieces joined by a free edge inside one cut triangle.
    var links: [SIMD2<Int32>] = []
    /// Pieces along each source edge slot, keyed by their sub-edge.
    var borders: [Int32: [(key: UInt64, face: Int32)]] = [:]

    var triangleCount: Int { topology.triangleCount }
}

/// The exact arrangement of two closed triangle meshes: every point where
/// they meet, every triangle retriangulated along the intersection, and each
/// resulting face classified against the other solid.
final class MeshBooleanArrangement {
    let points: MeshBooleanPoints
    var sides: [MeshBooleanSide]
    /// Sub-edges on the intersection, as low and high point ids.
    var barriers = Set<UInt64>()
    var statistics = MeshBooleanStatistics()
    /// Approximate location where a failure (such as a self-intersection) was detected, if known.
    var failurePoint: V3?

    init(_ a: Mesh, _ b: Mesh, allowDegenerateFirst: Bool = false) throws {
        let first = try MeshRepairTopology(a), second = try MeshRepairTopology(b)
        guard first.positions.count + second.positions.count < Int(Int32.max) / 4 else {
            throw ModelingError("Boolean operands are too large")
        }
        points = MeshBooleanPoints(first.positions + second.positions)
        sides = [MeshBooleanSide(mesh: a, topology: first, base: 0),
                 MeshBooleanSide(mesh: b, topology: second, base: Int32(first.positions.count))]
        for side in 0..<2 { try validate(side, allowDegenerate: side == 0 && allowDegenerateFirst) }
    }

    /// Canonical point ids of a source triangle.
    @inline(__always) func corners(_ side: Int, _ triangle: Int) -> SIMD3<Int32> {
        let t = sides[side].topology, base = sides[side].base
        return SIMD3(points.resolved(base + Int32(t.corners[triangle * 3])),
                     points.resolved(base + Int32(t.corners[triangle * 3 + 1])),
                     points.resolved(base + Int32(t.corners[triangle * 3 + 2])))
    }

    /// Booleans are defined on solids: every edge crossed equally often in
    /// both directions, no triangle without area and a positive volume. Triangles that repeat a
    /// position cancel out of the boundary and are ignored.
    private func validate(_ side: Int, allowDegenerate: Bool = false) throws {
        let name = side == 0 ? "first" : "second", topology = sides[side].topology
        guard topology.triangleCount > 0 else { throw ModelingError("The \(name) boolean operand has no triangles") }
        var open = 0
        for edge in 0..<topology.edgeCount where topology.imbalance(of: edge) != 0 { open += 1 }
        guard open == 0 else {
            throw ModelingError("The \(name) boolean operand is not a closed, consistently oriented surface (\(open) unmatched edges). Repair it first.")
        }
        var low = [V3](repeating: .zero, count: topology.triangleCount), high = low
        var volume = 0.0
        for t in 0..<topology.triangleCount where !topology.isDegenerate(t) {
            let c = corners(side, t)
            if !allowDegenerate, points.projection(c.x, c.y, c.z) == nil {
                failurePoint = topology.positions[Int(topology.corners[t * 3])]
                throw ModelingError("The \(name) boolean operand has a zero-area triangle (\(t)). Repair it first.")
            }
            let p = topology.positions[Int(topology.corners[t * 3])], q = topology.positions[Int(topology.corners[t * 3 + 1])]
            let r = topology.positions[Int(topology.corners[t * 3 + 2])]
            low[t] = pointwiseMin(p, pointwiseMin(q, r))
            high[t] = pointwiseMax(p, pointwiseMax(q, r))
            let a = D3(p), u = D3(q) - a, v = D3(r) - a
            volume += (a * D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)).sum()
        }
        // Inside is where the surface winds around a point. A shell facing
        // inward encloses the complement, which is not a finite solid.
        guard volume > 0 else { throw ModelingError("The \(name) boolean operand is inside out. Repair its orientation first.") }
        sides[side].low = low
        sides[side].high = high
    }

    /// Find every pair of triangles whose boxes touch, give coincident
    /// vertices of the two operands one id, then intersect the pairs exactly.
    func intersect() {
        let a = sides[0].topology, b = sides[1].topology
        let tree = MeshBooleanTree(low: sides[1].low, high: sides[1].high) { !b.isDegenerate($0) }
        var pairs: [SIMD2<Int32>] = []
        var touched = [[Bool](repeating: false, count: a.triangleCount), [Bool](repeating: false, count: b.triangleCount)]
        for t in 0..<a.triangleCount where !a.isDegenerate(t) {
            let start = pairs.count
            tree.overlapping(sides[0].low[t], sides[0].high[t]) { other in
                pairs.append(SIMD2(Int32(t), Int32(other)))
                touched[0][t] = true
                touched[1][other] = true
            }
            // Sort each triangle's candidates so traversal does not depend on Morton rounding across scales.
            if pairs.count - start > 1 { pairs[start...].sort { $0.y < $1.y } }
        }
        // An intersection point can coincide with a vertex only if that
        // vertex belongs to a candidate triangle, so index those first.
        for side in 0..<2 {
            let topology = sides[side].topology, base = sides[side].base
            for t in 0..<topology.triangleCount where touched[side][t] {
                for i in 0..<3 { _ = points.canonical(base + Int32(topology.corners[t * 3 + i])) }
            }
        }
        statistics.candidatePairs = pairs.count
        for pair in pairs { intersect(Int(pair.x), Int(pair.y)) }
    }

    func record(_ side: Int, _ triangle: Int, point: Int32) {
        sides[side].cuts[Int32(triangle), default: MeshBooleanCut()].points.append(point)
    }

    func record(_ side: Int, _ triangle: Int, segment a: Int32, _ b: Int32) {
        sides[side].cuts[Int32(triangle), default: MeshBooleanCut()].segments.append(SIMD2(min(a, b), max(a, b)))
    }

    @inline(__always) static func edgeKey(_ a: Int32, _ b: Int32) -> UInt64 {
        UInt64(UInt32(min(a, b))) << 32 | UInt64(UInt32(max(a, b)))
    }
}
