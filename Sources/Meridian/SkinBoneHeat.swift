import Foundation

/// Bone-heat weights (Baran and Popović 2007). A vertex is heated by its
/// nearest bone with strength 1/d² when the straight path to that bone stays
/// inside the surface; heat then spreads over the cage until
/// (−Δ + H) w = H p holds for every joint. Weights therefore follow the
/// surface, not straight-line distance, so a limb does not pull on the one
/// beside it. All arithmetic is sequential and in Double, so the result is
/// the same on every run.
struct BoneHeat {
    let cage: PolyMesh
    let bones: [[Skeleton.Bone]]
    let active: [Int]

    /// Bones this close to the nearest count as equally near.
    private static let tie: Float = 1.0001

    func solve(into table: inout WeightTable, report: inout AutoWeights.Report) throws {
        let grid = TriangleGrid(cage), n = cage.vertexCount
        var stiffness = Stiffness(cage)

        // Heat each vertex by its nearest visible bones.
        var heat = [Double](repeating: 0, count: n), sources = [[Int]](repeating: [], count: n)
        var nearest = [[Int]](repeating: [], count: n), reach = [Float](repeating: 0, count: n)
        for (v, p) in cage.positions.enumerated() {
            let distances = active.map { Skeleton.distance(p, to: bones[$0]) }
            let least = distances.min()!
            reach[v] = max(least, 1e-6)
            nearest[v] = active.indices.filter { distances[$0] <= least * Self.tie }.map { active[$0] }
            sources[v] = nearest[v].filter { j in
                bones[j].contains { bone in
                    let q = Skeleton.closest(p, on: bone)
                    return length(p - q) <= least * Self.tie && !grid.crosses(from: p, to: q, ignoring: v)
                }
            }
            if sources[v].isEmpty { report.hidden += 1 } else { heat[v] = 1 / Double(reach[v] * reach[v]) }
        }
        // A shell in which nothing sees a bone has no heat to diffuse.
        let shells = stiffness.shells()
        var lit = [Bool](repeating: false, count: n)
        for v in 0..<n where heat[v] > 0 { lit[shells[v]] = true }
        for v in 0..<n where !lit[shells[v]] {
            sources[v] = nearest[v]
            heat[v] = 1 / Double(reach[v] * reach[v])
            report.fallback += 1
        }
        report.hidden -= report.fallback

        for v in 0..<n { stiffness.diagonal[v] += stiffness.area[v] * heat[v] }
        for j in active {
            var b = [Double](repeating: 0, count: n), any = false
            for v in 0..<n where sources[v].contains(j) {
                b[v] = stiffness.area[v] * heat[v] / Double(sources[v].count)
                any = true
            }
            guard any else { continue }
            let (x, iterations) = stiffness.solve(b)
            report.iterations = max(report.iterations, iterations)
            for v in 0..<n { table[v, j] = Float(min(1, max(0, x[v]))) }
        }
    }
}

/// The cage's cotangent stiffness matrix in compressed rows, with lumped
/// vertex areas. Off-diagonal entries are kept negative so solutions stay
/// within 0...1 on meshes with obtuse triangles.
struct Stiffness {
    let count: Int
    var diagonal: [Double]
    private(set) var area: [Double]
    private var start: [Int] = [], column: [Int] = [], value: [Double] = []

    /// A quad is split both ways at half weight, so the operator does not
    /// depend on which diagonal a triangulation happens to pick and mirrored
    /// cages get mirrored weights. Other faces use the mesh's triangulation.
    init(_ cage: PolyMesh) {
        count = cage.vertexCount
        var entries: [[Int: Double]] = Array(repeating: [:], count: count)
        var area = [Double](repeating: 0, count: count)
        let positions = cage.positions.map { SIMD3<Double>($0) }
        func add(_ ids: [Int], _ share: Double) {
            let p = ids.map { positions[$0] }
            let n = Self.cross(p[1] - p[0], p[2] - p[0]), doubled = (n * n).sum().squareRoot()
            guard doubled > 1e-20 else { return }
            for k in 0..<3 {
                let a = ids[(k + 1) % 3], b = ids[(k + 2) % 3]
                let u = p[(k + 1) % 3] - p[k], v = p[(k + 2) % 3] - p[k]
                let cotangent = share * (u * v).sum() / doubled
                entries[a][b, default: 0] += 0.5 * cotangent
                entries[b][a, default: 0] += 0.5 * cotangent
                area[ids[k]] += share * doubled / 6
            }
        }
        for f in 0..<cage.faceCount {
            let q = cage.corners[cage.faceStart[f]..<cage.faceStart[f + 1]].map { $0 }
            if q.count == 4 {
                for split in [[0, 1, 2], [0, 2, 3], [0, 1, 3], [1, 2, 3]] { add(split.map { q[$0] }, 0.5) }
            } else {
                var fan: [Int] = []
                cage.triangulate(f, normal: cage.faceNormal(f)) { fan.append(cage.corners[$0]) }
                for t in stride(from: 0, to: fan.count, by: 3) { add(Array(fan[t..<t + 3]), 1) }
            }
        }
        self.area = area
        diagonal = [Double](repeating: 0, count: count)
        for a in 0..<count {
            start.append(column.count)
            for b in entries[a].keys.sorted() {
                let w = max(entries[a][b]!, 1e-3)
                column.append(b)
                value.append(w)
                diagonal[a] += w
            }
        }
        start.append(column.count)
    }

    private static func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }

    /// Connected shell of each vertex, as the lowest vertex index in it.
    func shells() -> [Int] {
        var shell = [Int](repeating: -1, count: count)
        for seed in 0..<count where shell[seed] < 0 {
            shell[seed] = seed
            var stack = [seed]
            while let v = stack.popLast() {
                for k in start[v]..<start[v + 1] where shell[column[k]] < 0 {
                    shell[column[k]] = seed
                    stack.append(column[k])
                }
            }
        }
        return shell
    }

    /// Solve (L + D) x = b by conjugate gradients with a diagonal
    /// preconditioner, until no vertex's own correction exceeds 1e-10. The
    /// test is per row because a vertex lying on a bone carries a heat term
    /// many orders larger than its neighbours', and a residual measured
    /// against the whole right-hand side would pass before anything diffused.
    func solve(_ b: [Double]) -> (x: [Double], iterations: Int) {
        func apply(_ x: [Double]) -> [Double] {
            (0..<count).map { a in
                var sum = diagonal[a] * x[a]
                for k in start[a]..<start[a + 1] { sum -= value[k] * x[column[k]] }
                return sum
            }
        }
        func dot(_ a: [Double], _ b: [Double]) -> Double {
            var sum = 0.0
            for i in 0..<count { sum += a[i] * b[i] }
            return sum
        }
        let inverse = diagonal.map { $0 > 0 ? 1 / $0 : 0 }
        var x = [Double](repeating: 0, count: count), r = b
        var z = (0..<count).map { inverse[$0] * r[$0] }, p = z
        var rz = dot(r, z)
        var iterations = 0
        while iterations < 20 * count + 100, z.contains(where: { abs($0) > 1e-10 }) {
            let q = apply(p), pq = dot(p, q)
            guard pq > 0 else { break }
            let alpha = rz / pq
            for i in 0..<count {
                x[i] += alpha * p[i]
                r[i] -= alpha * q[i]
                z[i] = inverse[i] * r[i]
            }
            let next = dot(r, z)
            for i in 0..<count { p[i] = z[i] + next / rz * p[i] }
            rz = next
            iterations += 1
        }
        return (x, iterations)
    }
}
