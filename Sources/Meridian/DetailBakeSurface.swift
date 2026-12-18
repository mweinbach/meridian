import Foundation

/// The parts of one side of a bake joined into one list of vertices and
/// triangles, each triangle remembering its part.
struct DetailBakeSurface: Sendable {
    struct Part: Sendable {
        let name: String?
        let material: Material
        let vertices: Range<Int>
        let triangles: Range<Int>
    }

    let positions, normals: [V3]
    let uvs: [V2]
    let triangles: [SIMD3<Int32>]
    let triangleParts: [Int32]
    let parts: [Part]
    let low, high: V3

    var diagonal: Float { length(high - low) }

    init(_ source: [DetailBakePart], side: String) throws {
        guard !source.isEmpty else { throw ModelingError("Give at least one \(side) part") }
        var positions: [V3] = [], normals: [V3] = [], uvs: [V2] = []
        var triangles: [SIMD3<Int32>] = [], triangleParts: [Int32] = [], parts: [Part] = []
        let vertexCount = source.reduce(0) { $0 + $1.mesh.vertices.count }
        let triangleCount = source.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        guard vertexCount < Int(Int32.max), triangleCount <= 16_777_216 else {
            throw ModelingError("The \(side) model has \(triangleCount) triangles; a bake reads at most 16777216")
        }
        positions.reserveCapacity(vertexCount)
        normals.reserveCapacity(vertexCount)
        uvs.reserveCapacity(vertexCount)
        triangles.reserveCapacity(triangleCount)
        triangleParts.reserveCapacity(triangleCount)
        var low = V3(repeating: .infinity), high = -low
        for (p, part) in source.enumerated() {
            let base = positions.count, first = triangles.count
            for v in part.mesh.vertices {
                guard PolyBuilder.valid(v.position), v.normal.x.isFinite, v.normal.y.isFinite, v.normal.z.isFinite,
                      v.uv.x.isFinite, v.uv.y.isFinite else {
                    throw ModelingError("\(side.capitalized) part \(p) has a vertex that is not finite or lies beyond 1000000 m")
                }
                positions.append(v.position)
                normals.append(normalized(v.normal))
                uvs.append(v.uv)
                low = pointwiseMin(low, v.position)
                high = pointwiseMax(high, v.position)
            }
            let index = part.mesh.indices
            for t in stride(from: 0, to: index.count, by: 3) {
                triangles.append(SIMD3(Int32(base + Int(index[t])), Int32(base + Int(index[t + 1])), Int32(base + Int(index[t + 2]))))
                triangleParts.append(Int32(p))
            }
            parts.append(Part(name: part.name, material: part.material, vertices: base..<positions.count,
                              triangles: first..<triangles.count))
        }
        guard !triangles.isEmpty else { throw ModelingError("The \(side) model has no triangles") }
        self.positions = positions
        self.normals = normals
        self.uvs = uvs
        self.triangles = triangles
        self.triangleParts = triangleParts
        self.parts = parts
        self.low = low
        self.high = high
    }

    @inline(__always) func corners(_ t: Int) -> (Int, Int, Int) {
        let i = triangles[t]
        return (Int(i.x), Int(i.y), Int(i.z))
    }

    /// The unit normal interpolated from the vertices, or the face normal where they cancel.
    @inline(__always) func normal(_ t: Int, _ w: V3) -> V3 {
        let (a, b, c) = corners(t)
        let n = normalized(normals[a] * w.x + normals[b] * w.y + normals[c] * w.z)
        if n != .zero { return n }
        return normalized(cross(positions[b] - positions[a], positions[c] - positions[a]))
    }

    /// Vertices that share a position within a part, numbered in vertex order.
    func welded() -> (ids: [Int32], count: Int) {
        var ids = [Int32](repeating: 0, count: positions.count), count = 0
        for part in parts {
            var seen: [SIMD3<UInt32>: Int32] = [:]
            seen.reserveCapacity(part.vertices.count)
            for v in part.vertices {
                let p = positions[v], key = SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern)
                if let id = seen[key] { ids[v] = id; continue }
                ids[v] = Int32(count)
                seen[key] = Int32(count)
                count += 1
            }
        }
        return (ids, count)
    }

    /// Mean curvature per vertex, from how the welded normals turn along each
    /// edge: dot(n_j - n_i, p_j - p_i) / |p_j - p_i|², averaged. A sphere of
    /// radius R reads 1/R everywhere, positive when convex.
    func curvature() -> [Float] {
        let (ids, count) = welded()
        var normal = [V3](repeating: .zero, count: count), point = [V3](repeating: .zero, count: count)
        for t in 0..<triangles.count {
            let (a, b, c) = corners(t)
            let face = cross(positions[b] - positions[a], positions[c] - positions[a])
            for v in [a, b, c] {
                normal[Int(ids[v])] += face
                point[Int(ids[v])] = positions[v]
            }
        }
        for i in 0..<count { normal[i] = normalized(normal[i]) }
        var sum = [Float](repeating: 0, count: count), weight = [Float](repeating: 0, count: count)
        for t in 0..<triangles.count {
            let (a, b, c) = corners(t)
            for (i, j) in [(a, b), (b, c), (c, a)] {
                let u = Int(ids[i]), v = Int(ids[j])
                let d = point[v] - point[u], squared = dot(d, d)
                guard squared > 0 else { continue }
                let k = dot(normal[v] - normal[u], d) / squared
                sum[u] += k
                sum[v] += k
                weight[u] += 1
                weight[v] += 1
            }
        }
        return ids.map { weight[Int($0)] > 0 ? sum[Int($0)] / weight[Int($0)] : 0 }
    }
}

/// Which high triangles each low part reads, with one ray tree per distinct set.
struct DetailBakeGroups: Sendable {
    /// Per group: the high parts it holds, its tree and the global number of each tree triangle (empty when all).
    let parts: [[Int]]
    let trees: [SurfaceTree]
    let global: [[Int32]]
    /// Per low part, its group.
    let ofLowPart: [Int]
    /// Per low part, the tree that blocks hemisphere rays, with its global triangle numbers.
    let occluders: [Int]

    init(high: DetailBakeSurface, low: DetailBakeSurface, match: DetailBakeOptions.Match, matchedOcclusion: Bool) throws {
        var sets: [[Int]] = []
        for (i, part) in low.parts.enumerated() {
            switch match {
            case .all: sets.append(Array(high.parts.indices))
            case .number:
                guard high.parts.indices.contains(i) else {
                    throw ModelingError("Low part \(i) has no high part \(i) to match; the high model has \(high.parts.count) parts")
                }
                sets.append([i])
            case .name:
                guard let name = part.name else { throw ModelingError("Low part \(i) has no name to match by") }
                let found = high.parts.indices.filter { high.parts[$0].name == name }
                guard !found.isEmpty else { throw ModelingError("No high part is named \(name), which low part \(i) needs") }
                sets.append(found)
            }
        }
        let everything = Array(high.parts.indices)
        var parts: [[Int]] = [], index: [[Int]: Int] = [:]
        func group(_ set: [Int]) -> Int {
            if let i = index[set] { return i }
            index[set] = parts.count
            parts.append(set)
            return parts.count - 1
        }
        ofLowPart = sets.map(group)
        occluders = matchedOcclusion ? ofLowPart : sets.map { _ in group(everything) }
        self.parts = parts
        var trees: [SurfaceTree] = [], global: [[Int32]] = []
        for set in parts {
            if set == everything {
                trees.append(SurfaceTree(positions: high.positions, triangles: high.triangles))
                global.append([])
                continue
            }
            var numbers: [Int32] = []
            for p in set { numbers += high.parts[p].triangles.map(Int32.init) }
            trees.append(SurfaceTree(positions: high.positions, triangles: numbers.map { high.triangles[Int($0)] }))
            global.append(numbers)
        }
        self.trees = trees
        self.global = global
    }

    @inline(__always) func triangle(_ group: Int, _ t: Int) -> Int {
        global[group].isEmpty ? t : Int(global[group][t])
    }
}
