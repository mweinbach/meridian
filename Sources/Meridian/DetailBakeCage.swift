import Foundation

/// Where the rays of each low vertex start and which way they point. A ray
/// starts on the cage, outside the low surface, and runs inward as far
/// past the low surface as the cage lies outside it.
struct DetailBakeCage: Sendable {
    /// Per low vertex: the outward unit direction and the offset along it.
    let directions: [V3]
    let offsets: [Float]
    /// An explicit cage: one point per low vertex.
    let points: [V3]?

    var range: [Float] { [offsets.min() ?? 0, offsets.max() ?? 0] }

    init(high: DetailBakeSurface, low: DetailBakeSurface, groups: DetailBakeGroups, options: DetailBakeOptions,
         explicit: [Mesh]?) throws {
        let (weld, count) = low.welded()
        // Angle-weighted face normals, so a corner of three faces points out along the diagonal.
        var smooth = [V3](repeating: .zero, count: count)
        for t in 0..<low.triangles.count {
            let (a, b, c) = low.corners(t)
            let pa = low.positions[a], pb = low.positions[b], pc = low.positions[c]
            let face = normalized(cross(pb - pa, pc - pa))
            guard face != .zero else { continue }
            func angle(_ p: V3, _ q: V3, _ r: V3) -> Float {
                let u = normalized(q - p), v = normalized(r - p)
                return acosf(max(-1, min(1, dot(u, v))))
            }
            smooth[Int(weld[a])] += face * angle(pa, pb, pc)
            smooth[Int(weld[b])] += face * angle(pb, pc, pa)
            smooth[Int(weld[c])] += face * angle(pc, pa, pb)
        }
        directions = low.positions.indices.map { v in
            let own = low.normals[v], shared = normalized(smooth[Int(weld[v])])
            if options.hardEdges || shared == .zero { return own == .zero ? shared : own }
            return shared
        }
        if let explicit {
            let vertices = explicit.reduce(0) { $0 + $1.vertices.count }
            guard explicit.count == low.parts.count, vertices == low.positions.count,
                  zip(explicit, low.parts).allSatisfy({ $0.indices.count / 3 == $1.triangles.count }) else {
                throw ModelingError("The cage must have the low model's parts, vertices and triangles: \(low.parts.count) parts, "
                    + "\(low.positions.count) vertices and \(low.triangles.count) triangles")
            }
            var points: [V3] = []
            points.reserveCapacity(vertices)
            for (p, (mesh, part)) in zip(explicit, low.parts).enumerated() {
                let base = Int32(part.vertices.lowerBound)
                for (t, i) in part.triangles.enumerated() {
                    let index = mesh.indices
                    guard low.triangles[i] == SIMD3(Int32(index[3 * t]) + base, Int32(index[3 * t + 1]) + base,
                                                    Int32(index[3 * t + 2]) + base) else {
                        throw ModelingError("Triangle \(t) of cage part \(p) joins other vertices than the low model's")
                    }
                }
                for v in mesh.vertices {
                    guard PolyBuilder.valid(v.position) else { throw ModelingError("The cage has a vertex that is not finite") }
                    points.append(v.position)
                }
            }
            self.points = points
            offsets = low.positions.indices.map { length(points[$0] - low.positions[$0]) }
            return
        }
        points = nil
        if let distance = options.cageDistance {
            offsets = [Float](repeating: distance, count: low.positions.count)
            return
        }
        offsets = Self.automatic(high: high, low: low, groups: groups, weld: weld, count: count,
                                 limit: options.cageLimit ?? 0.1 * max(low.diagonal, 1e-6))
    }

    /// The offset each welded vertex needs to enclose the high detail near
    /// it: the distance from every high vertex to the nearest point of the
    /// low surface, given to that triangle's corners, and from every low
    /// vertex to the high surface. Grown by 15% and smoothed with the
    /// neighbours so the cage stays even.
    private static func automatic(high: DetailBakeSurface, low: DetailBakeSurface, groups: DetailBakeGroups,
                                  weld: [Int32], count: Int, limit: Float) -> [Float] {
        var needed = [Float](repeating: 0, count: count)
        for g in groups.parts.indices {
            let lowParts = low.parts.indices.filter { groups.ofLowPart[$0] == g }
            guard !lowParts.isEmpty else { continue }
            let lowNumbers = lowParts.flatMap { low.parts[$0].triangles.map(Int32.init) }
            let lowTree = SurfaceTree(positions: low.positions, triangles: lowNumbers.map { low.triangles[Int($0)] })
            let highVertices = groups.parts[g].flatMap { high.parts[$0].vertices.map(Int32.init) }
            let reached = DetailBakeWork.map(highVertices.count) { i -> (Int32, Float) in
                guard let hit = lowTree.closest(to: high.positions[Int(highVertices[i])], within: limit) else { return (-1, 0) }
                return (lowNumbers[hit.triangle], hit.distance)
            }
            for (t, distance) in reached where t >= 0 {
                let (a, b, c) = low.corners(Int(t))
                for v in [a, b, c] { needed[Int(weld[v])] = max(needed[Int(weld[v])], distance) }
            }
            let lowVertices = lowParts.flatMap { low.parts[$0].vertices.map(Int32.init) }
            let tree = groups.trees[g]
            let back = DetailBakeWork.map(lowVertices.count) { i -> Float in
                tree.closest(to: low.positions[Int(lowVertices[i])], within: limit)?.distance ?? 0
            }
            for (i, distance) in back.enumerated() {
                let w = Int(weld[Int(lowVertices[i])])
                needed[w] = max(needed[w], distance)
            }
        }
        let floor = 1e-4 * max(low.diagonal, 1e-6)
        var offsets = needed.map { $0 * 1.15 + floor }
        var neighbours = [[Int32]](repeating: [], count: count)
        for t in 0..<low.triangles.count {
            let (a, b, c) = low.corners(t)
            for (i, j) in [(a, b), (b, c), (c, a)] where weld[i] != weld[j] {
                neighbours[Int(weld[i])].append(weld[j])
                neighbours[Int(weld[j])].append(weld[i])
            }
        }
        for _ in 0..<3 {
            offsets = offsets.indices.map { i in
                let around = neighbours[i]
                guard !around.isEmpty else { return offsets[i] }
                let mean = around.reduce(Float(0)) { $0 + offsets[Int($1)] } / Float(around.count)
                return max(offsets[i], 0.5 * (offsets[i] + mean))
            }
        }
        return weld.map { offsets[Int($0)] }
    }

    /// The ray of a point on low triangle `t` at barycentric `w`: its start, inward direction and length.
    @inline(__always)
    func ray(_ low: DetailBakeSurface, _ t: Int, _ w: V3, at p: V3, normal n: V3) -> (origin: V3, direction: V3, reach: Float) {
        let (a, b, c) = low.corners(t)
        if let points {
            let cage = points[a] * w.x + points[b] * w.y + points[c] * w.z, span = length(p - cage)
            if span > 1e-7 { return (cage, (p - cage) / span, 2 * span) }
            let small = 1e-4 * max(1, length(p))
            return (p + n * small, -n, 2 * small)
        }
        var d = normalized(directions[a] * w.x + directions[b] * w.y + directions[c] * w.z)
        if d == .zero { d = n }
        let offset = offsets[a] * w.x + offsets[b] * w.y + offsets[c] * w.z
        return (p + d * offset, -d, 2 * offset)
    }

    /// The cage as meshes, one per low part, for drawing its outline.
    func meshes(_ low: DetailBakeSurface) -> [Mesh] {
        low.parts.map { part in
            let vertices = part.vertices.map { v in
                Vertex(position: points?[v] ?? low.positions[v] + directions[v] * offsets[v], normal: directions[v], uv: low.uvs[v])
            }
            let base = Int32(part.vertices.lowerBound)
            var indices: [UInt32] = []
            indices.reserveCapacity(part.triangles.count * 3)
            for t in part.triangles {
                let i = low.triangles[t] &- base
                indices += [UInt32(i.x), UInt32(i.y), UInt32(i.z)]
            }
            return Mesh(vertices: vertices, indices: indices)
        }
    }
}

/// Parallel work over fixed indices. Every index is computed on its own from
/// immutable inputs, so the result does not depend on how many threads ran.
enum DetailBakeWork {
    static func each(_ count: Int, _ body: @escaping @Sendable (Int) -> Void) {
        TextureWork.rows(count, threads: TextureWork.defaultThreads, body)
    }

    static func map<T: Sendable>(_ count: Int, _ body: @escaping @Sendable (Int) -> T) -> [T] {
        guard count > 0 else { return [] }
        return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            nonisolated(unsafe) let base = buffer.baseAddress!
            each(count) { i in (base + i).initialize(to: body(i)) }
            initialized = count
        }
    }
}
