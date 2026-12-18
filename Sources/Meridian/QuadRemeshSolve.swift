import Foundation

/// Finds grid coordinates for a chart: the pair of functions whose gradients
/// come nearest the cross field at the wanted quad size, among those that
/// meet every whole-number condition exactly.
struct QuadSolve {
    let chart: QuadChart
    private let factor: QuadFactor
    /// Right side of the system at a scale of one quad per wanted size.
    private let carried: [Double]
    /// Free whole numbers, and each raw unknown in terms of them.
    let free: [Int32]
    private let expressed: [QuadForm]
    /// Inverse of the dense system the free whole numbers obey, and its right side.
    private let inverse: [Double]
    private let pull: [Double]
    private let threads: Int

    /// `stiff` weighs each triangle: raising it where a layout folded over irons the fold out.
    init(_ chart: QuadChart, stiff: [Double], threads: Int) {
        self.chart = chart
        self.threads = max(1, threads)
        let mesh = chart.mesh, frames = chart.frames, n = chart.realCount, raw = chart.unknowns
        var entries = QuadEntries(), right = [Double](repeating: 0, count: n + raw)
        var terms: [(Int, Double)] = []
        for t in 0..<mesh.triangleCount {
            let size = (0..<3).reduce(0) { $0 + mesh.size[Int(mesh.corner[3 * t + $1])] } / 3
            let axes = [frames.direction(t, chart.heading[t]) / size, frames.direction(t, chart.heading[t] + .pi / 2) / size]
            // Beside a singular vertex the grid fans out wider or narrower than the surface; the
            // goal there is the surface's own shape opened or closed about that vertex by as much.
            var bisector = D3.zero, along = 1.0, across = 1.0
            for h in 3 * t..<3 * t + 3 where chart.opening[Int(mesh.corner[h])] != 1 {
                let p = mesh.position[Int(mesh.corner[h])]
                let a = QuadMath.unit(mesh.position[mesh.target(h)] - p), b = QuadMath.unit(mesh.position[Int(mesh.corner[QuadSurface.prev(h)])] - p)
                let half = QuadField.cornerAngle(mesh, h) / 2, wide = min(half * chart.opening[Int(mesh.corner[h])], 1.4)
                bisector = QuadMath.unit(a + b)
                along = cos(wide) / max(cos(half), 1e-9)
                across = sin(wide) / max(sin(half), 1e-9)
                break
            }
            let sideways = QuadMath.cross(frames.normal[t], bisector)
            func opened(_ e: D3) -> D3 {
                bisector == .zero ? e : bisector * (along * QuadMath.dot(e, bisector)) + sideways * (across * QuadMath.dot(e, sideways))
            }
            for h in 3 * t..<3 * t + 3 {
                let o = mesh.position[Int(mesh.corner[QuadSurface.prev(h)])], a = mesh.position[Int(mesh.corner[h])], b = mesh.position[mesh.target(h)]
                let weight = stiff[t] * 0.5 * QuadMath.dot(a - o, b - o) / max(2 * frames.area[t], 1e-300)
                for c in 0..<2 {
                    let from = chart.component(h, c), to = chart.component(QuadSurface.next(h), c)
                    terms.removeAll(keepingCapacity: true)
                    func gather(_ x: (slot: Int, sign: Int, shift: QuadForm), _ sign: Double) {
                        let r = Int(chart.real[x.slot])
                        if r >= 0 { terms.append((r, sign * Double(x.sign))) } else {
                            for term in chart.whole[x.slot].terms { terms.append((n + Int(term.unknown), sign * Double(x.sign * term.factor))) }
                        }
                    }
                    gather(to, 1)
                    gather(from, -1)
                    for term in (to.shift - from.shift).terms { terms.append((n + Int(term.unknown), Double(term.factor))) }
                    let goal = QuadMath.dot(opened(b - a), axes[c])
                    for (i, x) in terms.enumerated() {
                        right[x.0] += weight * goal * x.1
                        entries.add(x.0, x.0, weight * x.1 * x.1)
                        for y in terms[(i + 1)...] {
                            if y.0 == x.0 { entries.add(x.0, x.0, 2 * weight * x.1 * y.1) } else { entries.add(x.0, y.0, weight * x.1 * y.1) }
                        }
                    }
                }
            }
        }
        // Points carry the real unknowns; the adjacency is the mesh's own.
        var start = [Int32](repeating: 0, count: mesh.vertexCount + 1), column: [Int32] = [], owner = [Int32](repeating: 0, count: n)
        for v in 0..<mesh.vertexCount {
            mesh.forEachNeighbor(v) { other, _ in column.append(Int32(other)) }
            start[v + 1] = Int32(column.count)
            for slot in 2 * v...2 * v + 1 where chart.real[slot] >= 0 { owner[Int(chart.real[slot])] = Int32(v) }
        }
        factor = QuadFactor(owner: owner, points: mesh.position, neighbors: (start, column), entries: entries, tail: raw, threads: threads)
        carried = factor.forward(right)

        // Express the raw unknowns by the free ones and reduce the dense system to those.
        let integers = chart.integers
        var free: [Int32] = [], placed = [Int32](repeating: -1, count: integers.count)
        for i in 0..<integers.count where integers.known[i] == nil {
            placed[i] = Int32(free.count)
            free.append(Int32(i))
        }
        self.free = free
        let k = free.count
        let expressed = (0..<raw).map { i -> QuadForm in
            var form = integers.known[i] ?? QuadForm(unknown: i)
            for j in form.terms.indices { form.terms[j].unknown = placed[Int(form.terms[j].unknown)] }
            return form
        }
        self.expressed = expressed
        let dense = factor.reduced, carried = carried
        // rows[i] is row i of S N.
        let rows = formParallelMap(raw, threads: threads) { i -> [Double] in
            var row = [Double](repeating: 0, count: k + 1)
            for j in 0..<raw {
                let s = i >= j ? dense[j * raw + i] : dense[i * raw + j]
                guard s != 0 else { continue }
                for term in expressed[j].terms { row[Int(term.unknown)] += s * Double(term.factor) }
                row[k] += s * Double(expressed[j].constant)
            }
            return row
        }
        var system = [Double](repeating: 0, count: k * k), pull = [Double](repeating: 0, count: k)
        for i in 0..<raw {
            for term in expressed[i].terms {
                let f = Int(term.unknown), x = Double(term.factor)
                for j in 0..<k { system[f * k + j] += x * rows[i][j] }
                pull[f] += x * carried[n + i]
            }
        }
        self.pull = pull
        inverse = QuadDense.inverse(system, size: k, threads: threads)
    }

    /// Best values of the free unknowns when they need not be whole, at a given number of quads per wanted size.
    func relaxed(scale: Double) -> [Double] {
        let k = free.count
        return (0..<k).map { i in
            var sum = 0.0
            for j in 0..<k { sum += inverse[i * k + j] * pull[j] }
            return sum * scale
        }
    }

    /// Settle whole values one at a time, nearest first, letting the rest
    /// adjust after each. `demands` are forms over the free unknowns and the
    /// value each must take; they are settled first, in order.
    func rounded(scale: Double, demands: [(form: QuadForm, value: Int)] = []) throws -> [Int] {
        let k = free.count
        var x = relaxed(scale: scale), c = inverse, result = [Int](repeating: 0, count: k)
        // Rows and columns of settled unknowns fall to zero, so only the open ones are carried on.
        var live = Array(0..<k)
        let workers = self.threads
        func settle(_ a: [(Int, Double)], to value: Double) {
            var row = [Double](repeating: 0, count: k)
            for (i, f) in a { for j in live { row[j] += f * c[i * k + j] } }
            var spread = 0.0, now = 0.0
            for (i, f) in a {
                spread += f * row[i]
                now += f * x[i]
            }
            guard spread > 1e-12 else { return }
            let step = (value - now) / spread
            for i in live { x[i] += step * row[i] }
            let rows = live.filter { row[$0] != 0 }, columns = live, shared = row, divide = spread
            c.withUnsafeMutableBufferPointer { buffer in
                nonisolated(unsafe) let base = buffer.baseAddress!
                let width = 32, jobs = (rows.count + width - 1) / width
                let body: @Sendable (Int) -> Void = { job in
                    for r in (job * width)..<min(rows.count, (job + 1) * width) {
                        let i = rows[r], s = shared[i] / divide
                        for j in columns { base[i * k + j] -= s * shared[j] }
                    }
                }
                // Each row is updated by one job alone, so the result does not depend on the thread count.
                if workers > 1 && jobs > 4 && columns.count >= 192 { _ = formParallelMap(jobs, threads: workers, body) } else { for job in 0..<jobs { body(job) } }
            }
        }
        for demand in demands {
            settle(demand.form.terms.map { (Int($0.unknown), Double($0.factor)) }, to: Double(demand.value - demand.form.constant))
        }
        for _ in 0..<k {
            var best = -1, gap = Double.infinity
            for i in live {
                let d = abs(x[i] - x[i].rounded())
                if d < gap - 1e-12 { (best, gap) = (i, d) }
            }
            guard best >= 0, abs(x[best]) < 1e9 else { throw ModelingError("The quad layout of this surface did not settle") }
            result[best] = Int(x[best].rounded())
            settle([(best, 1)], to: Double(result[best]))
            live.removeAll { $0 == best }
        }
        return result
    }

    /// Values of the raw unknowns, then of every vertex coordinate, for chosen free values.
    func coordinates(_ values: [Double], scale: Double) -> (raw: [Double], real: [Double]) {
        let raw = expressed.map { $0.value(values) }
        let x = factor.backward(carried.map { $0 * scale }, tail: raw)
        return (raw, Array(x[0..<chart.realCount]))
    }

    func raw(_ values: [Int]) -> [Int] { expressed.map { $0.value(values) } }
    /// A form over raw unknowns, restated over the free ones.
    func restated(_ form: QuadForm) -> QuadForm {
        form.terms.reduce(QuadForm(constant: form.constant)) { $0.adding(expressed[Int($1.unknown)], times: $1.factor) }
    }
}

extension QuadDense {
    /// Inverse of a symmetric semidefinite matrix. Directions it does not see get zero rows.
    static func inverse(_ matrix: [Double], size n: Int, threads: Int) -> [Double] {
        guard n > 0 else { return [] }
        // Column-major lower triangle equals row-major upper, so symmetric input needs no transpose.
        var l = matrix
        _ = eliminate(&l, size: n, pivots: n, threads: threads)
        // Columns of the inverse of L, then their products.
        let factor = l
        let columns = formParallelMap(n, threads: threads) { j -> [Double] in
            var x = [Double](repeating: 0, count: n)
            guard factor[j * n + j] > 0 else { return x }
            x[j] = 1
            for i in j..<n {
                let d = factor[i * n + i]
                x[i] = d > 0 ? x[i] / d : 0
                let y = x[i]
                guard y != 0 else { continue }
                for r in (i + 1)..<max(i + 1, n) { x[r] -= factor[i * n + r] * y }
            }
            return x
        }
        return formParallelMap(n, threads: threads) { i -> [Double] in
            (0..<n).map { j in
                var sum = 0.0
                for r in max(i, j)..<n { sum += columns[i][r] * columns[j][r] }
                return sum
            }
        }.flatMap { $0 }
    }
}
