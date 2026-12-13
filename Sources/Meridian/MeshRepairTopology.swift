import Foundation

/// Connectivity of an indexed triangle list by position. Render vertices are
/// split along UV seams and hard edges, so adjacency is defined on welded
/// points: vertices whose positions are bit-identical (-0 equals +0).
struct MeshRepairTopology: Sendable {
    static let none = UInt32.max

    let positions: [V3]
    let pointOfVertex: [UInt32]
    /// Three point ids per triangle, parallel to the mesh index list.
    let corners: [UInt32]
    /// Undirected edge leaving each corner slot toward the next corner.
    /// Triangles that repeat a point have no edges.
    let edgeOfSlot: [UInt32]
    /// Slots of every edge in ascending order, as compressed rows.
    let edgeStart: [UInt32]
    let edgeSlots: [UInt32]

    var triangleCount: Int { corners.count / 3 }
    var edgeCount: Int { edgeStart.count - 1 }

    init(_ mesh: Mesh) throws {
        var lookup: [SIMD3<UInt32>: UInt32] = [:]
        lookup.reserveCapacity(mesh.vertices.count)
        var positions: [V3] = [], pointOfVertex = [UInt32](repeating: 0, count: mesh.vertices.count)
        for (i, vertex) in mesh.vertices.enumerated() {
            let p = vertex.position + V3.zero
            guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { throw ModelingError("Mesh has a non-finite position") }
            let key = SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern)
            if let point = lookup[key] { pointOfVertex[i] = point }
            else {
                pointOfVertex[i] = UInt32(positions.count)
                lookup[key] = UInt32(positions.count)
                positions.append(p)
            }
        }
        self.init(positions: positions, pointOfVertex: pointOfVertex, corners: mesh.indices.map { pointOfVertex[Int($0)] })
    }

    init(positions: [V3], pointOfVertex: [UInt32] = [], corners: [UInt32]) {
        self.positions = positions
        self.pointOfVertex = pointOfVertex
        self.corners = corners
        // Sort half-edges by their endpoint pair. Ties keep slot order, so
        // edge ids and incidence rows never depend on hashing.
        var keyed: [SIMD2<UInt64>] = []
        keyed.reserveCapacity(corners.count)
        for t in stride(from: 0, to: corners.count, by: 3) {
            let a = corners[t], b = corners[t + 1], c = corners[t + 2]
            guard a != b, b != c, c != a else { continue }
            for i in 0..<3 {
                let p = UInt64(corners[t + i]), q = UInt64(corners[t + (i + 1) % 3])
                keyed.append(SIMD2(min(p, q) << 32 | max(p, q), UInt64(t + i)))
            }
        }
        keyed.sort { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        var edgeOfSlot = [UInt32](repeating: Self.none, count: corners.count)
        var edgeStart: [UInt32] = [], edgeSlots: [UInt32] = []
        edgeSlots.reserveCapacity(keyed.count)
        edgeStart.reserveCapacity(keyed.count / 2 + 1)
        var previous = UInt64.max
        for record in keyed {
            if record.x != previous {
                edgeStart.append(UInt32(edgeSlots.count))
                previous = record.x
            }
            edgeOfSlot[Int(record.y)] = UInt32(edgeStart.count - 1)
            edgeSlots.append(UInt32(record.y))
        }
        edgeStart.append(UInt32(edgeSlots.count))
        self.edgeOfSlot = edgeOfSlot
        self.edgeStart = edgeStart
        self.edgeSlots = edgeSlots
    }

    @inline(__always) func slots(of edge: Int) -> ArraySlice<UInt32> {
        edgeSlots[Int(edgeStart[edge])..<Int(edgeStart[edge + 1])]
    }

    @inline(__always) func next(_ slot: Int) -> Int { slot % 3 == 2 ? slot - 2 : slot + 1 }
    @inline(__always) func previous(_ slot: Int) -> Int { slot % 3 == 0 ? slot + 2 : slot - 1 }

    /// A slot runs forward when it leaves the lower-numbered endpoint.
    @inline(__always) func isForward(_ slot: Int) -> Bool { corners[slot] < corners[next(slot)] }

    func isDegenerate(_ triangle: Int) -> Bool { edgeOfSlot[triangle * 3] == Self.none }

    /// Forward minus backward uses of each edge. A closed, consistently
    /// oriented surface balances every edge, whatever its valence.
    func imbalance(of edge: Int) -> Int {
        var sum = 0
        for slot in slots(of: edge) { sum += isForward(Int(slot)) ? 1 : -1 }
        return sum
    }

    /// The other face across a two-sided edge.
    func mate(_ slot: Int) -> Int? {
        let edge = edgeOfSlot[slot]
        guard edge != Self.none else { return nil }
        let row = slots(of: Int(edge))
        guard row.count == 2 else { return nil }
        return Int(row[row.startIndex]) == slot ? Int(row[row.startIndex + 1]) : Int(row[row.startIndex])
    }
}

/// Smallest-root union–find with path halving. The lowest index represents
/// each set so results are independent of the order of unions.
struct MeshRepairSets {
    private(set) var parent: [Int32]

    init(count: Int) { parent = Array(0..<Int32(count)) }

    mutating func find(_ index: Int) -> Int {
        var i = index
        while Int(parent[i]) != i {
            parent[i] = parent[Int(parent[i])]
            i = Int(parent[i])
        }
        return i
    }

    mutating func union(_ a: Int, _ b: Int) {
        let x = find(a), y = find(b)
        if x != y { parent[max(x, y)] = Int32(min(x, y)) }
    }
}

/// Measured validity of a triangle mesh as a surface. Counts refer to welded
/// positions, not render vertices.
public struct MeshRepairReport: Codable, Sendable, Equatable {
    public var vertices = 0, points = 0, triangles = 0, edges = 0
    /// Edges used by one triangle.
    public var boundaryEdges = 0
    /// Edges used by more than two triangles.
    public var nonManifoldEdges = 0
    /// Two-sided edges whose triangles wind the same way.
    public var misorientedEdges = 0
    /// Points whose triangles do not form a single fan.
    public var nonManifoldVertices = 0
    /// Triangles with a repeated position or no area.
    public var degenerateTriangles = 0
    /// Triangles beyond the first on the same three points.
    public var duplicateTriangles = 0
    /// Edge-connected components.
    public var shells = 0
    public var boundaryLoops = 0
    /// Points − edges + triangles; 2 per sphere-like closed shell.
    public var eulerCharacteristic = 0
    /// No boundary edges.
    public var isClosed = false
    /// Every edge is crossed equally often in both directions.
    public var isOriented = false
    public var isManifold = false
    public var area = 0.0
    /// Enclosed volume in m³, positive for outward winding. Meaningful when closed and oriented.
    public var volume = 0.0
    public var lower = V3.zero, upper = V3.zero

    /// A valid operand for solid modeling.
    public var isSolid: Bool { isClosed && isOriented && degenerateTriangles == 0 }
}

extension MeshRepairTopology {
    func report(vertexCount: Int) -> MeshRepairReport {
        var r = MeshRepairReport()
        r.vertices = vertexCount
        r.triangles = triangleCount
        r.edges = edgeCount
        var used = [Bool](repeating: false, count: positions.count)
        var canonical: [SIMD3<UInt32>] = []
        canonical.reserveCapacity(triangleCount)
        var low = V3(repeating: .infinity), high = -low
        for t in 0..<triangleCount {
            let i = corners[t * 3], j = corners[t * 3 + 1], k = corners[t * 3 + 2]
            let a = D3(positions[Int(i)]), b = D3(positions[Int(j)]), c = D3(positions[Int(k)])
            for index in [i, j, k] where !used[Int(index)] {
                used[Int(index)] = true
                r.points += 1
                low = pointwiseMin(low, positions[Int(index)])
                high = pointwiseMax(high, positions[Int(index)])
            }
            let u = b - a, v = c - a
            let n = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            let doubled = (n * n).sum().squareRoot()
            if isDegenerate(t) || doubled == 0 { r.degenerateTriangles += 1 }
            r.area += doubled / 2
            r.volume += (a * n).sum() / 6
            canonical.append(i < j && i < k ? (j < k ? SIMD3(i, j, k) : SIMD3(i, k, j))
                             : j < k ? (i < k ? SIMD3(j, i, k) : SIMD3(j, k, i)) : (i < j ? SIMD3(k, i, j) : SIMD3(k, j, i)))
        }
        if r.points > 0 { (r.lower, r.upper) = (low, high) }
        canonical.sort { $0.x != $1.x ? $0.x < $1.x : $0.y != $1.y ? $0.y < $1.y : $0.z < $1.z }
        for i in canonical.indices.dropFirst() where canonical[i] == canonical[i - 1] { r.duplicateTriangles += 1 }

        var shells = MeshRepairSets(count: triangleCount), fans = MeshRepairSets(count: corners.count)
        var balanced = true
        for edge in 0..<edgeCount {
            let row = slots(of: edge)
            if row.count == 1 { r.boundaryEdges += 1 }
            else if row.count > 2 { r.nonManifoldEdges += 1 }
            let sum = imbalance(of: edge)
            if sum != 0 { balanced = false }
            if row.count == 2 && sum != 0 { r.misorientedEdges += 1 }
            let first = Int(row[row.startIndex]), a = corners[first]
            func corner(_ slot: Int, at point: UInt32) -> Int { corners[slot] == point ? slot : next(slot) }
            for slot in row.dropFirst() {
                shells.union(first / 3, Int(slot) / 3)
                fans.union(corner(first, at: a), corner(Int(slot), at: a))
                fans.union(corner(first, at: corners[next(first)]), corner(Int(slot), at: corners[next(first)]))
            }
        }
        // A manifold point has one fan. Count the fans at each point.
        var fanCount = [UInt32](repeating: 0, count: positions.count)
        for slot in corners.indices where !isDegenerate(slot / 3) && fans.find(slot) == slot {
            fanCount[Int(corners[slot])] += 1
        }
        r.nonManifoldVertices = fanCount.reduce(0) { $0 + ($1 > 1 ? 1 : 0) }
        for t in 0..<triangleCount where !isDegenerate(t) && shells.find(t) == t { r.shells += 1 }
        r.boundaryLoops = boundaryLoops().count
        r.eulerCharacteristic = r.points - r.edges + r.triangles
        r.isClosed = r.boundaryEdges == 0 && r.triangles > 0
        r.isOriented = balanced && r.triangles > 0
        r.isManifold = r.nonManifoldEdges == 0 && r.nonManifoldVertices == 0 && r.misorientedEdges == 0
        return r
    }

    /// Chains of one-sided edges, each as slots in traversal order. A point
    /// visited twice closes its inner loop first, so a pinched boundary
    /// yields simple loops.
    func boundaryLoops() -> [[Int]] {
        var outgoing: [UInt32: [Int]] = [:]
        var open: [Int] = []
        for edge in 0..<edgeCount where slots(of: edge).count == 1 {
            let slot = Int(slots(of: edge).first!)
            open.append(slot)
            outgoing[corners[slot], default: []].append(slot)
        }
        open.sort()
        var visited = Set<Int>(), loops: [[Int]] = []
        for start in open where !visited.contains(start) {
            var path: [Int] = [], position: [UInt32: Int] = [:]
            var slot = start
            while true {
                visited.insert(slot)
                position[corners[slot]] = path.count
                path.append(slot)
                let end = corners[next(slot)]
                if let index = position[end] {
                    loops.append(Array(path[index...]))
                    for removed in path[index...] { position[corners[removed]] = nil }
                    path.removeSubrange(index...)
                    if path.isEmpty { break }
                }
                // The remaining path also ends at this point. An open chain is dropped.
                guard let following = outgoing[end]?.first(where: { !visited.contains($0) }) else { break }
                slot = following
            }
        }
        return loops
    }
}

public extension Mesh {
    /// Closedness, orientation, manifoldness, shells, area and volume.
    func topologyReport() throws -> MeshRepairReport {
        try MeshRepairTopology(self).report(vertexCount: vertices.count)
    }
}
