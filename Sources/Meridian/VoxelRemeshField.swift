import Foundation

/// The lattice a remesh samples: points `h` apart, grouped into blocks of
/// eight points a side. Blocks near the surface keep a value per point; every
/// other block is wholly inside or outside. With a symmetry axis the lattice
/// is laid out mirror-symmetric about that plane through the origin, and each
/// point on the negative side is evaluated at its mirror image, so the field
/// is mirror-symmetric bit for bit.
struct VoxelLattice: Sendable {
    static let side: Int32 = 8
    static let volume = 512

    let origin: V3
    let cell: Float
    let blocks: SIMD3<Int32>
    let symmetry: Int?

    var points: SIMD3<Int32> { blocks &* Self.side }
    var blockCount: Int { Int(blocks.x) * Int(blocks.y) * Int(blocks.z) }

    /// Fit a lattice around a box with `margin` metres and one spare block on every side.
    init(low: V3, high: V3, cell: Float, margin: Float, symmetry: Int?) throws {
        var low = low, high = high
        if let a = symmetry {
            let reach = max(abs(low[a]), abs(high[a]))
            (low[a], high[a]) = (-reach, reach)
        }
        let span = (high - low) + V3(repeating: 2 * margin)
        var blocks = SIMD3<Int32>.zero, origin = V3.zero
        for a in 0..<3 {
            let needed = Double(span[a]) / Double(cell) + 1
            guard needed < Double(VoxelRemeshOptions.maximumResolution + 64) else {
                throw ModelingError("The voxels are too small: the lattice would exceed \(VoxelRemeshOptions.maximumResolution) voxels along a side. Use a larger size or a lower resolution")
            }
            blocks[a] = Int32((needed / Double(Self.side)).rounded(.up)) + 2
            let count = Float(blocks[a] * Self.side)
            let middle = a == symmetry ? 0 : (low[a] + high[a]) * 0.5
            origin[a] = middle - (count - 1) * 0.5 * cell
        }
        guard Int(blocks.x) * Int(blocks.y) * Int(blocks.z) <= VoxelRemeshOptions.maximumBlocks else {
            throw ModelingError("The voxels are too small for the size of the input. Use a larger size or a lower resolution")
        }
        self.origin = origin
        self.cell = cell
        self.blocks = blocks
        self.symmetry = symmetry
    }

    /// The point where a lattice position is evaluated: its mirror image on the negative side of a symmetry plane.
    @inline(__always) func canonical(_ l: V3) -> V3 {
        guard let a = symmetry else { return l }
        var l = l
        let last = Float(points[a] - 1)
        if l[a] * 2 < last { l[a] = last - l[a] }
        return l
    }

    @inline(__always) func world(_ l: V3) -> V3 { origin + l * cell }
    @inline(__always) func world(_ p: SIMD3<Int32>) -> V3 { origin + V3(Float(p.x), Float(p.y), Float(p.z)) * cell }

    @inline(__always) func blockIndex(_ b: SIMD3<Int32>) -> Int { Int(b.x) + Int(blocks.x) * (Int(b.y) + Int(blocks.y) * Int(b.z)) }
    @inline(__always) func block(_ index: Int) -> SIMD3<Int32> {
        let x = index % Int(blocks.x), rest = index / Int(blocks.x)
        return SIMD3(Int32(x), Int32(rest % Int(blocks.y)), Int32(rest / Int(blocks.y)))
    }
    @inline(__always) func contains(_ b: SIMD3<Int32>) -> Bool {
        b.x >= 0 && b.y >= 0 && b.z >= 0 && b.x < blocks.x && b.y < blocks.y && b.z < blocks.z
    }
    @inline(__always) static func local(_ p: SIMD3<Int32>) -> Int { Int(p.x & 7) | Int(p.y & 7) << 3 | Int(p.z & 7) << 6 }
}

/// Inside or outside at every lattice point, with the distance to the surface
/// where it matters. Inside means a generalised winding number of the skins
/// around volumes above one half in size, or lying within half the shell of
/// an open sheet.
struct VoxelField: Sendable {
    let lattice: VoxelLattice
    /// Per block: the index of its points in `inside` and `distance`, or
    /// `outside` or `filled` for a block that is the same throughout.
    var table: [Int32]
    /// Block of each near block, ascending by block index.
    var near: [Int32]
    var inside: [UInt8]
    var distance: [Float]
    /// Distance used where the surface is beyond reach.
    let reach: Float
    /// Points that lie in an open sheet's shell.
    var shelled = 0

    static let outside: Int32 = -1
    static let filled: Int32 = -2

    @inline(__always) func isInside(_ p: SIMD3<Int32>) -> Bool {
        let b = p &>> 3
        guard lattice.contains(b) else { return false }
        let t = table[lattice.blockIndex(b)]
        return t >= 0 ? inside[Int(t) * VoxelLattice.volume + VoxelLattice.local(p)] != 0 : t == Self.filled
    }

    @inline(__always) func magnitude(_ p: SIMD3<Int32>) -> Float {
        let b = p &>> 3
        guard lattice.contains(b) else { return reach }
        let t = table[lattice.blockIndex(b)]
        return t >= 0 ? distance[Int(t) * VoxelLattice.volume + VoxelLattice.local(p)] : reach
    }

    /// Give a uniform block its own per-point values so single points of it can change.
    mutating func materialize(_ block: Int) -> Int {
        let t = table[block]
        if t >= 0 { return Int(t) }
        let index = near.count
        near.append(Int32(block))
        inside += [UInt8](repeating: t == Self.filled ? 1 : 0, count: VoxelLattice.volume)
        distance += [Float](repeating: reach, count: VoxelLattice.volume)
        table[block] = Int32(index)
        return index
    }
}

/// Samples the input onto a lattice.
struct VoxelSampler: Sendable {
    let tree: SurfaceTree
    /// Winding number of the skins around volumes, nil when there are none.
    let winding: SurfaceWinding?
    /// The skins alone, when some pieces are sheets.
    let skins: SurfaceTree?
    /// The open sheets, which get a shell.
    let sheets: SurfaceTree?
    let lattice: VoxelLattice
    /// Half the thickness open sheets get, or 0 when they get none.
    let shellHalf: Float
    let reach: Float
    let threads: Int
    /// See `VoxelRemesher.level`.
    var level: Float? = nil

    /// Blocks whose points may come within `reach` of a triangle, or of its
    /// mirror image under symmetry, ascending.
    func nearBlocks() -> [Int] {
        let h = lattice.cell, side = Float(VoxelLattice.side)
        let margin = reach + 0.25 * h, halfDiagonal = 0.5 * (side - 1) * h * 3.0.squareRoot().float
        let count = tree.triangles.count, chunk = 4096, jobs = (count + chunk - 1) / chunk
        let mirrors = lattice.symmetry == nil ? [false] : [false, true]
        let found = formParallelMap(jobs, threads: threads) { job -> [Int] in
            var marks: [Int] = []
            for t in job * chunk..<min(count, (job + 1) * chunk) {
                let i = tree.triangles[t]
                for mirrored in mirrors {
                    var a = tree.positions[Int(i.x)], b = tree.positions[Int(i.y)], c = tree.positions[Int(i.z)]
                    if mirrored, let axis = lattice.symmetry { (a[axis], b[axis], c[axis]) = (-a[axis], -b[axis], -c[axis]) }
                    let low = (pointwiseMin(a, pointwiseMin(b, c)) - lattice.origin - V3(repeating: margin)) / h
                    let high = (pointwiseMax(a, pointwiseMax(b, c)) - lattice.origin + V3(repeating: margin)) / h
                    var from = SIMD3<Int32>.zero, to = SIMD3<Int32>.zero
                    for k in 0..<3 {
                        from[k] = max(0, Int32((low[k] / side).rounded(.down)))
                        to[k] = min(lattice.blocks[k] - 1, Int32((high[k] / side).rounded(.down)))
                    }
                    guard from.x <= to.x, from.y <= to.y, from.z <= to.z else { continue }
                    let single = from == to
                    for z in from.z...to.z { for y in from.y...to.y { for x in from.x...to.x {
                        let block = SIMD3(x, y, z)
                        if !single {
                            let centre = lattice.world(V3(Float(x), Float(y), Float(z)) * side + V3(repeating: 0.5 * (side - 1)))
                            if TriangleGrid.closest(centre, a, b, c).distance > halfDiagonal + margin { continue }
                        }
                        marks.append(lattice.blockIndex(block))
                    } } }
                }
            }
            marks.sort()
            return marks
        }
        var all = found.flatMap { $0 }.map { (UInt64($0), UInt32(0)) }
        radixSort(&all)
        var result: [Int] = []
        result.reserveCapacity(all.count / 4)
        for (key, _) in all where result.last != Int(key) { result.append(Int(key)) }
        return result
    }

    @inline(__always) func inside(atLattice l: V3) -> Bool {
        inside(lattice.world(lattice.canonical(l)))
    }

    /// Inside or outside for a point farther than `reach` from every triangle,
    /// so beyond any sheet's shell.
    @inline(__always) func inside(_ point: V3) -> Bool {
        guard let winding else { return false }
        if let level { return winding.number(at: point) > level }
        return abs(winding.number(at: point)) > 0.5
    }

    /// Inside or outside for every block away from the surface, from the
    /// winding number at its centre. Groups of four blocks a side that agree
    /// at their centre and corners take one answer. Blocks whose neighbours
    /// disagree with them are returned, to be sampled point by point.
    func classify(_ table: inout [Int32]) -> [Int] {
        let group: Int32 = 4, blocks = lattice.blocks, side = Float(VoxelLattice.side)
        let groups = (blocks &+ (group - 1)) / group
        let total = Int(groups.x) * Int(groups.y) * Int(groups.z)
        let snapshot = table
        @Sendable func centre(_ b: SIMD3<Int32>) -> V3 { V3(Float(b.x), Float(b.y), Float(b.z)) * side + V3(repeating: 0.5 * (side - 1)) }
        let answers = formParallelMap((total + 15) / 16, threads: threads) { job -> [(Int, Bool)] in
            var out: [(Int, Bool)] = []
            for g in job * 16..<min(total, (job + 1) * 16) {
                let gx = Int32(g % Int(groups.x)), gy = Int32(g / Int(groups.x) % Int(groups.y)), gz = Int32(g / (Int(groups.x) * Int(groups.y)))
                let low = SIMD3(gx, gy, gz) &* group, high = pointwiseMin(low &+ group, blocks) &- 1
                var members: [Int] = [], plain = true
                for z in low.z...high.z { for y in low.y...high.y { for x in low.x...high.x {
                    let b = lattice.blockIndex(SIMD3(x, y, z))
                    if snapshot[b] >= 0 { plain = false } else { members.append(b) }
                } } }
                if plain {
                    let answer = inside(atLattice: (centre(low) + centre(high)) * 0.5)
                    var agree = true
                    for corner in 0..<8 where agree {
                        let pick = SIMD3(corner & 1 == 0 ? low.x : high.x, corner & 2 == 0 ? low.y : high.y, corner & 4 == 0 ? low.z : high.z)
                        agree = inside(atLattice: centre(pick)) == answer
                    }
                    if agree {
                        out += members.map { ($0, answer) }
                        continue
                    }
                }
                out += members.map { ($0, inside(atLattice: centre(lattice.block($0)))) }
            }
            return out
        }
        for job in answers { for (b, answer) in job { table[b] = answer ? VoxelField.filled : VoxelField.outside } }
        // Far blocks that touch a far block of the other kind are sampled point by point.
        let classified = table
        let slabs = Int(blocks.z)
        let marked = formParallelMap(slabs, threads: threads) { z -> [Int] in
            var out: [Int] = []
            for y in 0..<blocks.y { for x in 0..<blocks.x {
                let b = SIMD3(x, y, Int32(z)), here = classified[lattice.blockIndex(b)]
                guard here < 0 else { continue }
                var differs = false
                for dz in Int32(-1)...1 where !differs { for dy in Int32(-1)...1 where !differs { for dx in Int32(-1)...1 {
                    let n = b &+ SIMD3(dx, dy, dz)
                    guard lattice.contains(n) else { continue }
                    let there = classified[lattice.blockIndex(n)]
                    if there < 0 && there != here { differs = true; break }
                } } }
                if differs { out.append(lattice.blockIndex(b)) }
            } }
            return out
        }
        return marked.flatMap { $0 }
    }

    /// Per-point values of the given blocks, in their order. Winding numbers
    /// are found only within `reach` of the surface. No triangle lies between a
    /// point beyond it and a lattice neighbour, so such points take the answer
    /// of the known points their group touches within the block; a group that
    /// touches none asks at its first point, and a group whose neighbours
    /// disagree, as across a large hole, asks at every point.
    func sample(_ blocks: [Int]) -> (inside: [UInt8], distance: [Float], shelled: Int) {
        let portion = 8, jobs = (blocks.count + portion - 1) / portion
        let parts = formParallelMap(jobs, threads: threads) { job -> ([UInt8], [Float], Int) in
            var inside: [UInt8] = [], distance: [Float] = [], shelled = 0
            let range = job * portion..<min(blocks.count, (job + 1) * portion)
            inside.reserveCapacity(range.count * VoxelLattice.volume)
            distance.reserveCapacity(range.count * VoxelLattice.volume)
            var state = [Int8](repeating: 0, count: VoxelLattice.volume), group = [Int32](repeating: -1, count: VoxelLattice.volume)
            var points = [V3](repeating: .zero, count: VoxelLattice.volume), stack: [Int] = [], members: [Int] = []
            for b in range {
                let base = lattice.block(blocks[b]) &* VoxelLattice.side
                // 1 inside, -1 outside, 0 not yet known.
                for local in 0..<VoxelLattice.volume {
                    let p = base &+ SIMD3(Int32(local & 7), Int32(local >> 3 & 7), Int32(local >> 6))
                    let point = lattice.world(lattice.canonical(V3(Float(p.x), Float(p.y), Float(p.z))))
                    points[local] = point
                    group[local] = -1
                    if let hit = tree.closest(to: point, within: reach) {
                        let (isInside, magnitude, sheet) = value(at: point, hit)
                        state[local] = isInside ? 1 : -1
                        distance.append(magnitude)
                        if sheet && isInside { shelled += 1 }
                    } else {
                        state[local] = 0
                        distance.append(reach)
                    }
                }
                for seed in 0..<VoxelLattice.volume where state[seed] == 0 && group[seed] < 0 {
                    group[seed] = Int32(seed)
                    stack = [seed]
                    members = []
                    var vote: Int8 = 0, split = false
                    func visit(_ n: Int) {
                        if state[n] != 0 {
                            if vote == 0 { vote = state[n] } else if vote != state[n] { split = true }
                        } else if group[n] < 0 {
                            group[n] = Int32(seed)
                            stack.append(n)
                        }
                    }
                    while let k = stack.popLast() {
                        members.append(k)
                        if k & 7 != 0 { visit(k - 1) }
                        if k & 7 != 7 { visit(k + 1) }
                        if k >> 3 & 7 != 0 { visit(k - 8) }
                        if k >> 3 & 7 != 7 { visit(k + 8) }
                        if k >> 6 != 0 { visit(k - 64) }
                        if k >> 6 != 7 { visit(k + 64) }
                    }
                    if split {
                        for k in members { state[k] = self.inside(points[k]) ? 2 : -2 }
                    } else {
                        if vote == 0 { vote = self.inside(points[seed]) ? 1 : -1 }
                        for k in members { state[k] = vote * 2 }
                    }
                }
                for local in 0..<VoxelLattice.volume { inside.append(state[local] > 0 ? 1 : 0) }
            }
            return (inside, distance, shelled)
        }
        return (parts.flatMap(\.0), parts.flatMap(\.1), parts.reduce(0) { $0 + $1.2 })
    }

    /// Inside, distance to the nearest surface of the result, and whether only a sheet's shell holds the point.
    @inline(__always) func value(at point: V3, _ hit: SurfaceTree.Hit) -> (Bool, Float, Bool) {
        guard let sheets else { return (inside(point), hit.distance, false) }
        // A skin's side: signed distance, negative inside. A sheet's shell: distance less half the shell.
        var solid = reach
        if winding != nil {
            let near = skins.flatMap { $0.closest(to: point, within: reach) }?.distance ?? reach
            solid = inside(point) ? -near : near
        }
        let shell = (skins == nil ? hit : sheets.closest(to: point, within: reach)).map { $0.distance - shellHalf } ?? reach
        let signed = min(solid, shell)
        return (signed < 0, min(abs(signed), reach), shell < 0 && solid >= 0)
    }
}

private extension Double {
    var float: Float { Float(self) }
}
