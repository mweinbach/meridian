import Foundation

/// The vertices joined to each skin vertex by a quad edge, ascending.
struct VoxelNeighbours: Sendable {
    let start: [Int]
    let list: [Int32]

    init(_ skin: VoxelSkin) {
        let count = skin.positions.count
        var degree = [Int](repeating: 0, count: count + 1)
        for q in skin.quads { for i in 0..<4 { degree[Int(q[i]) + 1] += 2 } }
        for v in 0..<count { degree[v + 1] += degree[v] }
        var fill = degree, raw = [Int32](repeating: 0, count: degree[count])
        for q in skin.quads {
            for i in 0..<4 {
                let v = Int(q[i])
                raw[fill[v]] = q[(i + 1) % 4]
                raw[fill[v] + 1] = q[(i + 3) % 4]
                fill[v] += 2
            }
        }
        var start = [0], list: [Int32] = []
        list.reserveCapacity(raw.count / 2)
        for v in 0..<count {
            let around = raw[degree[v]..<degree[v + 1]].sorted()
            for n in around where list.count == start[v] || list.last != n { list.append(n) }
            start.append(list.count)
        }
        self.start = start
        self.list = list
    }

    func of(_ v: Int) -> ArraySlice<Int32> { list[start[v]..<start[v + 1]] }
}

/// Smoothing, projection, the fold guard and the polygon build, shared by every remesh.
struct VoxelFinish: Sendable {
    let tree: SurfaceTree
    let cell: Float
    let axis: Int?
    let lattice: VoxelLattice
    let threads: Int
    /// The input's skins face inward as a whole, so its normals are read reversed.
    let flipped: Bool

    /// Copy every vertex on the negative side of the symmetry plane from its mirror image, and put those on it on it.
    func symmetrize(_ positions: inout [V3], _ skin: VoxelSkin) {
        guard let a = axis else { return }
        let middle = lattice.points[a] / 2 - 1
        for v in positions.indices {
            let c = skin.cells[v][a]
            if c == middle { positions[v][a] = 0 }
            else if c < middle {
                var p = positions[Int(skin.mirror[v])]
                p[a] = -p[a]
                positions[v] = p
            }
        }
    }

    /// Run a job per vertex in fixed portions and keep the results in order.
    func perVertex<T: Sendable>(_ count: Int, _ job: @Sendable (Int) -> T) -> [T] {
        let portion = 4096, jobs = (count + portion - 1) / portion
        return formParallelMap(jobs, threads: threads) { j -> [T] in
            (j * portion..<min(count, (j + 1) * portion)).map(job)
        }.flatMap { $0 }
    }

    /// One round of Taubin smoothing: a step toward the neighbours' middle and
    /// a slightly larger step back, which evens the skin without shrinking it.
    /// Vertices fitted to creases stay where they are.
    func smooth(_ skin: inout VoxelSkin, _ neighbours: VoxelNeighbours) {
        for factor: Float in [0.5, -0.53] {
            let positions = skin.positions, feature = skin.feature
            skin.positions = perVertex(positions.count) { v in
                guard !feature[v] else { return positions[v] }
                var sum = V3.zero
                let around = neighbours.of(v)
                for n in around { sum += positions[Int(n)] }
                return positions[v] + (sum / Float(around.count) - positions[v]) * factor
            }
            symmetrize(&skin.positions, skin)
        }
    }

    /// Area-weighted normal at every vertex.
    func normals(_ skin: VoxelSkin) -> [V3] {
        var sum = [V3](repeating: .zero, count: skin.positions.count)
        for q in skin.quads {
            let n = Self.area(skin.positions, q)
            for i in 0..<4 { sum[Int(q[i])] += n }
        }
        return sum.map(normalized)
    }

    static func area(_ p: [V3], _ q: SIMD4<Int32>) -> V3 {
        cross(p[Int(q.z)] - p[Int(q.x)], p[Int(q.w)] - p[Int(q.y)]) * 0.5
    }

    /// Pull vertices toward the nearest point of the input that faces the same
    /// way, so detail finer than a voxel comes back. A point on the far side of
    /// a thin part faces the other way and is passed over.
    func project(_ skin: inout VoxelSkin, _ neighbours: VoxelNeighbours, amount: Float) {
        let positions = skin.positions, feature = skin.feature, normal = normals(skin), reach = 2 * cell, sign: Float = flipped ? -1 : 1
        skin.positions = perVertex(positions.count) { v in
            let p = positions[v]
            guard !feature[v], let target = facing(p, normal[v], reach: reach, sign: sign) else { return p }
            return p + (target - p) * amount
        }
        symmetrize(&skin.positions, skin)
    }

    /// The nearest point within reach whose face agrees with a normal.
    func facing(_ p: V3, _ normal: V3, reach: Float, sign: Float) -> V3? {
        guard let hit = tree.closest(to: p, within: reach) else { return nil }
        if dot(hit.normal, normal) * sign > 0.3 { return hit.position }
        var best: (Float, V3)?
        for t in tree.triangles(within: reach, of: p) {
            let i = tree.triangles[t]
            let a = tree.positions[Int(i.x)], b = tree.positions[Int(i.y)], c = tree.positions[Int(i.z)]
            guard dot(normalized(cross(b - a, c - a)), normal) * sign > 0.3 else { continue }
            let (w, distance) = TriangleGrid.closest(p, a, b, c)
            if best == nil || distance < best!.0 { best = (distance, a * w.x + b * w.y + c * w.z) }
        }
        return best?.1
    }

    /// A quad folds when a corner turns the wrong way, when the two triangles
    /// of either diagonal face apart, or when it faces away from the outward
    /// direction of the lattice edge it crosses.
    static func folded(_ p: [V3], _ q: SIMD4<Int32>, axis: UInt8) -> Bool {
        let v0 = p[Int(q.x)], v1 = p[Int(q.y)], v2 = p[Int(q.z)], v3 = p[Int(q.w)]
        let n = cross(v2 - v0, v3 - v1)
        guard (axis < 3 ? n[Int(axis % 3)] : -n[Int(axis % 3)]) > 0 else { return true }
        let c0 = cross(v1 - v0, v3 - v0), c1 = cross(v2 - v1, v0 - v1), c2 = cross(v3 - v2, v1 - v2), c3 = cross(v0 - v3, v2 - v3)
        guard dot(c0, n) > 0, dot(c1, n) > 0, dot(c2, n) > 0, dot(c3, n) > 0 else { return true }
        // Corner triangles 1 and 3 split the quad along 0-2, corners 0 and 2 along 1-3.
        return !(dot(c1, c3) > 0) || !(dot(c0, c2) > 0)
    }

    /// Step vertices of folded quads back toward where they were fitted, and
    /// from there toward the middle of their cells, until nothing folds. In
    /// the middle of their cells the quads are the lattice's own squares, so
    /// this always ends. Returns how many vertices moved back.
    func unfold(_ skin: inout VoxelSkin) -> Int {
        let target = skin.positions, steps = 8
        var level = [UInt8](repeating: 0, count: target.count)
        var check = Array(skin.quads.indices)
        var around = [Int](repeating: 0, count: target.count + 1)
        for q in skin.quads { for i in 0..<4 { around[Int(q[i]) + 1] += 1 } }
        for v in 0..<target.count { around[v + 1] += around[v] }
        var fill = around, faces = [Int32](repeating: 0, count: around[target.count])
        for (f, q) in skin.quads.enumerated() { for i in 0..<4 { faces[fill[Int(q[i])]] = Int32(f); fill[Int(q[i])] += 1 } }
        while !check.isEmpty {
            let positions = skin.positions, quads = skin.quads, axes = skin.axes, list = check
            let bad = formParallelMap((list.count + 4095) / 4096, threads: threads) { j -> [Int] in
                list[j * 4096..<min(list.count, (j + 1) * 4096)].filter { Self.folded(positions, quads[$0], axis: axes[$0]) }
            }.flatMap { $0 }
            guard !bad.isEmpty else { break }
            var moved: [Int32] = []
            for f in bad {
                for i in 0..<4 {
                    let v = Int(quads[f][i])
                    if level[v] < 2 * steps { level[v] += 1; moved.append(Int32(v)) }
                }
            }
            if axis != nil {
                for v in moved {
                    let m = Int(skin.mirror[Int(v)])
                    let top = max(level[Int(v)], level[m])
                    level[Int(v)] = top
                    level[m] = top
                    moved.append(Int32(m))
                }
            }
            guard !moved.isEmpty else { break }
            for v in moved {
                let l = Float(level[Int(v)]), i = Int(v)
                skin.positions[i] = l <= Float(steps) ? mix(target[i], skin.fitted[i], l / Float(steps))
                    : mix(skin.fitted[i], skin.centres[i], (l - Float(steps)) / Float(steps))
            }
            symmetrize(&skin.positions, skin)
            // Only quads round a moved vertex can change.
            var next: [Int] = []
            for v in moved { for k in around[Int(v)]..<around[Int(v) + 1] { next.append(Int(faces[k])) } }
            next.sort()
            check = []
            for f in next where check.last != f { check.append(f) }
        }
        return level.reduce(0) { $0 + ($1 > 0 ? 1 : 0) }
    }

    /// The finished polygon mesh. With a sharp angle, edges bent more than it are marked sharp.
    func polygons(_ skin: VoxelSkin, sharpAngle: Float?) throws -> PolyMesh {
        var builder = PolyBuilder(positions: skin.positions)
        builder.corners.reserveCapacity(4 * skin.quads.count)
        builder.faceStart.reserveCapacity(skin.quads.count + 1)
        for q in skin.quads {
            builder.corners += [Int(q.x), Int(q.y), Int(q.z), Int(q.w)]
            builder.faceStart.append(builder.corners.count)
        }
        builder.uvs = [V2](repeating: .zero, count: builder.corners.count)
        builder.parts = [Int](repeating: 0, count: skin.quads.count)
        let mesh = try builder.build(keepingUnused: true)
        guard let sharpAngle else { return mesh }
        let sharp = (0..<mesh.edgeCount).map { (mesh.dihedral($0) ?? 0) > sharpAngle }
        return PolyMesh(positions: mesh.positions, faceStart: mesh.faceStart, corners: mesh.corners, uvs: mesh.uvs, parts: mesh.parts,
                        creases: mesh.creases, sharp: sharp, twins: mesh.twins, cornerFaces: mesh.cornerFaces, edges: mesh.edges,
                        edgeCorners: mesh.edgeCorners, vertexCorners: mesh.vertexCorners)
    }
}
