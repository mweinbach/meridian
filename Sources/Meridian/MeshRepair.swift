import Foundation

public struct MeshRepairOptions: Sendable, Equatable {
    /// Merge positions within this many metres. Zero joins only identical positions.
    public var weldDistance: Float = 0
    /// Drop triangles without area, splitting the neighbor across a collinear
    /// triangle's long edge so no T-junction is left behind.
    public var removeDegenerate = true
    /// Keep one of several triangles on the same points. A pair facing
    /// opposite ways encloses nothing and is removed entirely.
    public var removeDuplicates = true
    /// Wind each shell consistently, outward when it is closed.
    public var orient = true
    /// Close boundary loops of at most this many edges. Zero leaves holes open.
    public var maximumHoleEdges = 4096

    public init(weldDistance: Float = 0, removeDegenerate: Bool = true, removeDuplicates: Bool = true,
                orient: Bool = true, maximumHoleEdges: Int = 4096) {
        self.weldDistance = weldDistance
        self.removeDegenerate = removeDegenerate
        self.removeDuplicates = removeDuplicates
        self.orient = orient
        self.maximumHoleEdges = maximumHoleEdges
    }
}

public struct MeshRepairResult: Sendable {
    public let mesh: Mesh
    public let before, after: MeshRepairReport
    /// Vertices moved onto another position.
    public let weldedVertices: Int
    public let removedDegenerate, removedDuplicates, flippedTriangles: Int
    public let filledHoles, addedTriangles: Int
}

public extension Mesh {
    /// Make an imported mesh a valid surface: weld, drop degenerate and
    /// duplicate faces, unify orientation and close holes, in that order.
    /// The reports before and after say what remains, such as non-manifold
    /// edges, which are counted but never guessed away.
    func repaired(_ options: MeshRepairOptions = .init()) throws -> MeshRepairResult {
        guard options.weldDistance.isFinite, (0...1_000_000).contains(options.weldDistance),
              (0...1_000_000).contains(options.maximumHoleEdges) else {
            throw ModelingError("Expected a weld distance in 0...1000000 meters and at most 1000000 hole edges")
        }
        for vertex in vertices {
            guard vertex.uv.x.isFinite, vertex.uv.y.isFinite, dot(vertex.normal, vertex.normal).isFinite else {
                throw ModelingError("Mesh has non-finite normals or texture coordinates")
            }
        }
        let before = try topologyReport()
        var work = MeshRepairWork(vertices: vertices, indices: indices)
        if options.weldDistance > 0 { try work.weld(options.weldDistance) }
        if options.removeDegenerate { try work.removeDegenerate() }
        if options.removeDuplicates { try work.removeDuplicates() }
        if options.orient { try work.orient() }
        if options.maximumHoleEdges >= 3 { try work.fillHoles(maximumEdges: options.maximumHoleEdges) }
        work.compact()
        let mesh = Mesh(vertices: work.vertices, indices: work.indices)
        return MeshRepairResult(mesh: mesh, before: before, after: try mesh.topologyReport(), weldedVertices: work.welded,
                                removedDegenerate: work.degenerate, removedDuplicates: work.duplicates,
                                flippedTriangles: work.flipped, filledHoles: work.holes, addedTriangles: work.added)
    }
}

struct MeshRepairWork {
    var vertices: [Vertex]
    var indices: [UInt32]
    /// The input triangle each triangle descends from, or -1 for a hole cap.
    var source: [Int32]
    /// Optional source-edge tag (`0...2`, or `0xFF` for interior) per half-edge slot, when tracked.
    var edgeSource: [UInt8]
    var welded = 0, degenerate = 0, duplicates = 0, flipped = 0, holes = 0, added = 0

    init(vertices: [Vertex], indices: [UInt32], edgeSource: [UInt8] = []) {
        self.vertices = vertices
        self.indices = indices
        self.edgeSource = edgeSource
        source = (0..<Int32(indices.count / 3)).map { $0 }
    }

    private func topology() throws -> MeshRepairTopology {
        try MeshRepairTopology(Mesh(vertices: vertices, indices: indices))
    }

    private mutating func remove(_ triangles: Set<Int>) {
        guard !triangles.isEmpty else { return }
        var kept: [UInt32] = [], origin: [Int32] = [], keptEdges: [UInt8] = []
        kept.reserveCapacity(indices.count)
        if !edgeSource.isEmpty { keptEdges.reserveCapacity(edgeSource.count) }
        for t in 0..<indices.count / 3 where !triangles.contains(t) {
            kept.append(contentsOf: indices[t * 3..<t * 3 + 3])
            origin.append(source[t])
            if !edgeSource.isEmpty { keptEdges.append(contentsOf: edgeSource[t * 3..<t * 3 + 3]) }
        }
        (indices, source) = (kept, origin)
        if !edgeSource.isEmpty { edgeSource = keptEdges }
    }

    /// Snap each vertex to the first earlier position within the distance.
    /// Representatives never move, so chains of near points cannot drift.
    mutating func weld(_ distance: Float) throws {
        var cells: [SIMD3<Int32>: [Int32]] = [:], representatives: [V3] = []
        var snapped: [SIMD3<UInt32>: V3] = [:]
        for i in vertices.indices {
            let p = vertices[i].position + V3.zero
            let bits = SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern)
            if let target = snapped[bits] {
                if target != p { welded += 1 }
                vertices[i].position = target
                continue
            }
            let scaled = p / distance
            guard let x = Int32(exactly: scaled.x.rounded(.down)), let y = Int32(exactly: scaled.y.rounded(.down)),
                  let z = Int32(exactly: scaled.z.rounded(.down)), abs(x) < .max - 1, abs(y) < .max - 1, abs(z) < .max - 1 else {
                throw ModelingError("Weld distance is too small for this mesh")
            }
            var best: (distance: Float, index: Int32)?
            for dx: Int32 in -1...1 {
                for dy: Int32 in -1...1 {
                    for dz: Int32 in -1...1 {
                        for candidate in cells[SIMD3(x + dx, y + dy, z + dz)] ?? [] {
                            let d = length(representatives[Int(candidate)] - p)
                            if d <= distance && (best == nil || d < best!.distance) { best = (d, candidate) }
                        }
                    }
                }
            }
            if let best {
                snapped[bits] = representatives[Int(best.index)]
                vertices[i].position = representatives[Int(best.index)]
                welded += 1
            } else {
                cells[SIMD3(x, y, z), default: []].append(Int32(representatives.count))
                representatives.append(p)
                snapped[bits] = p
            }
        }
    }

    /// Exactly collinear corners. The double test is only a filter.
    private static func isFlat(_ a: V3, _ b: V3, _ c: V3) -> Bool {
        let u = D3(b) - D3(a), v = D3(c) - D3(a)
        let n = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
        if (n * n).sum() > 1e-20 * (u * u).sum() * (v * v).sum() { return false }
        return MeshBooleanPoints([a, b, c]).projection(0, 1, 2) == nil
    }

    mutating func removeDegenerate() throws {
        for _ in 0..<16 {
            let topology = try topology()
            var removed = Set<Int>()
            for t in 0..<topology.triangleCount where topology.isDegenerate(t) { removed.insert(t) }
            // A triangle that repeats a point has no interior. Its edges cancel.
            if !removed.isEmpty {
                degenerate += removed.count
                remove(removed)
                continue
            }
            var modified = Set<Int>(), appended: [UInt32] = [], origin: [Int32] = [], appendedEdges: [UInt8] = []
            for t in 0..<topology.triangleCount where !modified.contains(t) {
                let p = (0..<3).map { topology.positions[Int(topology.corners[t * 3 + $0])] }
                guard Self.isFlat(p[0], p[1], p[2]) else { continue }
                // Along the axis of greatest extent the middle corner is the
                // median, exactly. The edge opposite it spans the other two.
                let extent = pointwiseMax(p[0], pointwiseMax(p[1], p[2])) - pointwiseMin(p[0], pointwiseMin(p[1], p[2]))
                let axis = extent.x >= extent.y && extent.x >= extent.z ? 0 : extent.y >= extent.z ? 1 : 2
                let inner = (0..<3).first { i in
                    let v = p[i][axis], a = p[(i + 1) % 3][axis], b = p[(i + 2) % 3][axis]
                    return (a < v && v < b) || (b < v && v < a)
                }
                guard let inner else { continue }
                let slot = t * 3 + (inner + 1) % 3, middle = vertices[Int(indices[t * 3 + inner])].position
                let others = topology.slots(of: Int(topology.edgeOfSlot[slot])).map { Int($0) }.filter { $0 != slot }
                guard !others.contains(where: { modified.contains($0 / 3) }) else { continue }
                for other in others {
                    // Split the neighbor (x, y, d) at the middle point into (x, m, d) and (m, y, d).
                    let x = indices[other], y = indices[topology.next(other)], d = indices[topology.previous(other)]
                    let a = vertices[Int(x)], b = vertices[Int(y)]
                    let span = length(b.position - a.position), along = span > 0 ? length(middle - a.position) / span : 0
                    var m = along < 0.5 ? a : b
                    m.position = middle
                    m.normal = normalized(mix(a.normal, b.normal, along))
                    if m.normal == .zero { m.normal = a.normal }
                    m.uv = a.uv + (b.uv - a.uv) * along
                    let index = UInt32(vertices.count)
                    vertices.append(m)
                    indices[topology.next(other)] = index
                    appended.append(contentsOf: [index, y, d])
                    origin.append(source[other / 3])
                    if !edgeSource.isEmpty {
                        let s0 = other, s1 = topology.next(other)
                        let e0 = edgeSource[s0], e1 = edgeSource[s1]
                        edgeSource[s1] = 0xFF
                        appendedEdges.append(contentsOf: [e0, e1, 0xFF])
                    }
                    modified.insert(other / 3)
                }
                removed.insert(t)
                modified.insert(t)
            }
            guard !removed.isEmpty else { return }
            degenerate += removed.count
            indices.append(contentsOf: appended)
            source.append(contentsOf: origin)
            if !edgeSource.isEmpty { edgeSource.append(contentsOf: appendedEdges) }
            remove(removed)
        }
    }

    mutating func removeDuplicates(cancellingOnly: Bool = false) throws {
        let topology = try topology()
        let (cancelling, repeated) = topology.duplicateTriangles()
        duplicates += cancelling.count + (cancellingOnly ? 0 : repeated.count)
        remove(cancellingOnly ? cancelling : cancelling.union(repeated))
    }

    /// Propagate one winding across every two-sided edge of a shell. A closed
    /// shell then faces outward; an open one keeps the winding most of its
    /// area already had.
    mutating func orient() throws {
        let topology = try topology(), count = topology.triangleCount
        var flip = [Bool](repeating: false, count: count), visited = flip
        func signedVolume(_ t: Int) -> Double {
            let a = D3(topology.positions[Int(topology.corners[t * 3])]), b = D3(topology.positions[Int(topology.corners[t * 3 + 1])])
            let c = D3(topology.positions[Int(topology.corners[t * 3 + 2])])
            return (a * D3(b.y * c.z - b.z * c.y, b.z * c.x - b.x * c.z, b.x * c.y - b.y * c.x)).sum()
        }
        func area(_ t: Int) -> Double {
            let a = D3(topology.positions[Int(topology.corners[t * 3])]), u = D3(topology.positions[Int(topology.corners[t * 3 + 1])]) - a
            let v = D3(topology.positions[Int(topology.corners[t * 3 + 2])]) - a
            let n = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            return (n * n).sum().squareRoot()
        }
        for seed in 0..<count where !visited[seed] && !topology.isDegenerate(seed) {
            var shell = [seed], head = 0, closed = true
            visited[seed] = true
            while head < shell.count {
                let face = shell[head]
                head += 1
                for i in 0..<3 {
                    guard let mate = topology.mate(face * 3 + i) else {
                        closed = false
                        continue
                    }
                    let other = mate / 3, same = topology.isForward(face * 3 + i) == topology.isForward(mate)
                    guard !visited[other] else { continue }
                    visited[other] = true
                    flip[other] = flip[face] != same
                    shell.append(other)
                }
            }
            var volume = 0.0, turned = 0.0, total = 0.0
            for face in shell {
                volume += flip[face] ? -signedVolume(face) : signedVolume(face)
                total += area(face)
                if flip[face] { turned += area(face) }
            }
            if closed ? volume < 0 : turned > total / 2 { for face in shell { flip[face].toggle() } }
        }
        // Reverse the faces. A vertex normal that now opposes its face is
        // turned as well, on a copy when other faces still need the original.
        var agree = [Bool](repeating: false, count: vertices.count), oppose = agree
        var normals: [D3] = []
        normals.reserveCapacity(count)
        for t in 0..<count {
            if flip[t] {
                indices.swapAt(t * 3 + 1, t * 3 + 2)
                flipped += 1
            }
            let a = D3(vertices[Int(indices[t * 3])].position), u = D3(vertices[Int(indices[t * 3 + 1])].position) - a
            let v = D3(vertices[Int(indices[t * 3 + 2])].position) - a
            let n = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            normals.append(n)
            for i in 0..<3 {
                let index = Int(indices[t * 3 + i])
                if (n * D3(vertices[index].normal)).sum() < 0 { oppose[index] = true } else { agree[index] = true }
            }
        }
        guard flipped > 0 else { return }
        var copies: [UInt32: UInt32] = [:]
        for t in 0..<count where flip[t] {
            for i in 0..<3 {
                let index = indices[t * 3 + i]
                guard (normals[t] * D3(vertices[Int(index)].normal)).sum() < 0 else { continue }
                if !agree[Int(index)] {
                    if oppose[Int(index)] {
                        vertices[Int(index)].normal = -vertices[Int(index)].normal
                        oppose[Int(index)] = false
                    }
                } else if let copy = copies[index] {
                    indices[t * 3 + i] = copy
                } else {
                    var vertex = vertices[Int(index)]
                    vertex.normal = -vertex.normal
                    copies[index] = UInt32(vertices.count)
                    indices[t * 3 + i] = UInt32(vertices.count)
                    vertices.append(vertex)
                }
            }
        }
    }

    /// Cap each boundary loop with flat-shaded triangles. A loop that is not
    /// a simple polygon in its own plane gets a fan around its centroid,
    /// which closes it whatever its shape.
    mutating func fillHoles(maximumEdges: Int) throws {
        let topology = try topology()
        for loop in topology.boundaryLoops() where (3...maximumEdges).contains(loop.count) {
            // Walk the loop backwards so the cap opposes the boundary edges.
            let ring = loop.reversed().map { indices[$0] }
            let origin = D3(vertices[Int(ring[0])].position)
            var normal = D3.zero, center = D3.zero, uv = V2.zero
            var previous = D3(vertices[Int(ring[1])].position) - origin
            for index in ring.dropFirst(2) {
                let next = D3(vertices[Int(index)].position) - origin
                normal += D3(previous.y * next.z - previous.z * next.y, previous.z * next.x - previous.x * next.z,
                             previous.x * next.y - previous.y * next.x)
                previous = next
            }
            for index in ring {
                center += D3(vertices[Int(index)].position)
                uv += vertices[Int(index)].uv
            }
            let size = (normal * normal).sum().squareRoot()
            let facing = size > 0 ? V3(normal / size) : V3(0, 1, 0)
            let base = UInt32(vertices.count)
            for index in ring {
                var vertex = vertices[Int(index)]
                vertex.normal = facing
                vertices.append(vertex)
            }
            var axis = abs(normal.x) > abs(normal.y) ? 0 : 1
            if abs(normal.z) > abs(normal[axis]) { axis = 2 }
            let u = (axis + (normal[axis] > 0 ? 1 : 2)) % 3, v = (axis + (normal[axis] > 0 ? 2 : 1)) % 3
            var polygon = ring.indices.map { i -> ProjectedCorner in
                let p = vertices[Int(ring[i])].position
                return ProjectedCorner(x: Double(p[u]), y: Double(p[v]), index: base + UInt32(i))
            }
            var cap: [UInt32] = []
            do { try ProjectedCorner.triangulate(&polygon, into: &cap) }
            catch {
                cap.removeAll()
                var hub = vertices[Int(ring[0])]
                hub.position = V3(center / Double(ring.count))
                hub.normal = facing
                hub.uv = uv / Float(ring.count)
                vertices.append(hub)
                for i in ring.indices {
                    cap.append(contentsOf: [base + UInt32(i), base + UInt32((i + 1) % ring.count), base + UInt32(ring.count)])
                }
            }
            indices.append(contentsOf: cap)
            source.append(contentsOf: [Int32](repeating: -1, count: cap.count / 3))
            holes += 1
            added += cap.count / 3
        }
    }

    /// Drop unreferenced vertices and merge those identical in every
    /// attribute, keeping the order of the rest.
    mutating func compact() {
        struct Key: Hashable {
            let position, normal: SIMD3<UInt32>
            let uv: SIMD2<UInt32>
            let extra: SIMD4<Int16>
        }
        var used = [Bool](repeating: false, count: vertices.count)
        for index in indices { used[Int(index)] = true }
        var lookup: [Key: UInt32] = [:], kept: [Vertex] = [], remap = [UInt32](repeating: 0, count: vertices.count)
        for i in vertices.indices where used[i] {
            let vertex = vertices[i], p = vertex.position, n = vertex.normal
            let key = Key(position: SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern),
                          normal: SIMD3(n.x.bitPattern, n.y.bitPattern, n.z.bitPattern),
                          uv: SIMD2(vertex.uv.x.bitPattern, vertex.uv.y.bitPattern), extra: vertex.liquid)
            if let known = lookup[key] { remap[i] = known }
            else {
                lookup[key] = UInt32(kept.count)
                remap[i] = UInt32(kept.count)
                kept.append(vertex)
            }
        }
        for i in indices.indices { indices[i] = remap[Int(indices[i])] }
        vertices = kept
    }
}

extension MeshRepairTopology {
    /// Triangles on the same three points: pairs facing opposite ways, which
    /// cancel, and surplus copies facing the same way.
    func duplicateTriangles() -> (cancelling: Set<Int>, repeated: Set<Int>) {
        // Rotate the lowest point first. What follows tells the winding.
        var keyed: [(points: SIMD3<UInt32>, even: Bool, triangle: Int)] = []
        keyed.reserveCapacity(triangleCount)
        for t in 0..<triangleCount where !isDegenerate(t) {
            let i = corners[t * 3], j = corners[t * 3 + 1], k = corners[t * 3 + 2]
            let (a, b, c) = i < j && i < k ? (i, j, k) : j < k ? (j, k, i) : (k, i, j)
            keyed.append((SIMD3(a, min(b, c), max(b, c)), b < c, t))
        }
        keyed.sort {
            $0.points.x != $1.points.x ? $0.points.x < $1.points.x : $0.points.y != $1.points.y ? $0.points.y < $1.points.y
                : $0.points.z != $1.points.z ? $0.points.z < $1.points.z : $0.triangle < $1.triangle
        }
        var cancelling = Set<Int>(), repeated = Set<Int>(), start = 0
        while start < keyed.count {
            var end = start + 1
            while end < keyed.count && keyed[end].points == keyed[start].points { end += 1 }
            if end - start > 1 {
                let even = keyed[start..<end].filter(\.even).map(\.triangle), odd = keyed[start..<end].filter { !$0.even }.map(\.triangle)
                let pairs = min(even.count, odd.count)
                cancelling.formUnion(even.prefix(pairs))
                cancelling.formUnion(odd.prefix(pairs))
                repeated.formUnion(even.dropFirst(pairs).dropFirst())
                repeated.formUnion(odd.dropFirst(pairs).dropFirst())
            }
            start = end
        }
        return (cancelling, repeated)
    }
}
