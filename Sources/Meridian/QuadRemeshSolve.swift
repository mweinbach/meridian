import Foundation

/// Finds grid coordinates for a chart: the pair of functions whose gradients
/// come nearest the cross field at the wanted quad size, among those that
/// meet every whole-number condition exactly.
struct QuadSolve {
    let chart: QuadChart
    let symbolic: QuadFactor.Symbolic
    private let factor: QuadFactor
    /// Right side of the system at a scale of one quad per wanted size.
    private let carried: [Double]
    /// Free whole numbers, and each raw unknown in terms of them.
    let free: [Int32]
    private let expressed: [QuadForm]
    /// Inverse of the dense system the free whole numbers obey, its right side, and the relaxed solution at scale 1.
    private let inverse: [Double]
    private let pull: [Double]
    private let unitRelaxed: [Double]
    private let threads: Int

    /// `stiff` weighs each triangle: raising it where a layout folded over irons the fold out.
    /// Pass `symbolic` from an earlier solve on the same chart to skip dissection and symbolic analysis.
    init(_ chart: QuadChart, stiff: [Double], threads: Int, symbolic existing: QuadFactor.Symbolic? = nil) {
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
        if let existing {
            symbolic = existing
        } else {
            // Points carry the real unknowns; the adjacency is the mesh's own.
            var start = [Int32](repeating: 0, count: mesh.vertexCount + 1), column: [Int32] = [], owner = [Int32](repeating: 0, count: n)
            var active: [Int32] = []
            for v in 0..<mesh.vertexCount {
                mesh.forEachNeighbor(v) { other, _ in column.append(Int32(other)) }
                start[v + 1] = Int32(column.count)
                var has = false
                for slot in 2 * v...2 * v + 1 where chart.real[slot] >= 0 {
                    owner[Int(chart.real[slot])] = Int32(v)
                    has = true
                }
                if has { active.append(Int32(v)) }
            }
            let ordering = QuadFactor.Ordering(active: active, points: mesh.position, neighbors: (start, column))
            symbolic = QuadFactor.Symbolic(owner: owner, ordering: ordering, entries: entries, tail: raw, threads: threads)
        }
        factor = QuadFactor(symbolic: symbolic, values: entries.value, threads: threads)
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
            var row = [Double](repeating: 0, count: k)
            for j in 0..<raw {
                let s = i >= j ? dense[j * raw + i] : dense[i * raw + j]
                guard s != 0 else { continue }
                for term in expressed[j].terms { row[Int(term.unknown)] += s * Double(term.factor) }
            }
            return row
        }
        var uses = [[(Int, Double)]](repeating: [], count: k)
        for i in 0..<raw {
            for term in expressed[i].terms { uses[Int(term.unknown)].append((i, Double(term.factor))) }
        }
        let fixedUses = uses
        let reduced = formParallelMap(k, threads: threads) { f -> ([Double], Double) in
            var sysRow = [Double](repeating: 0, count: k), p = 0.0
            for (i, x) in fixedUses[f] {
                let r = rows[i]
                for j in 0..<k { sysRow[j] += x * r[j] }
                p += x * carried[n + i]
            }
            return (sysRow, p)
        }
        var system = [Double](repeating: 0, count: k * k), pull = [Double](repeating: 0, count: k)
        for f in 0..<k {
            pull[f] = reduced[f].1
            let r = reduced[f].0
            for j in 0..<k { system[f * k + j] = r[j] }
        }
        self.pull = pull
        let inv = QuadDense.inverse(system, size: k, threads: threads)
        inverse = inv
        unitRelaxed = (0..<k).map { i in
            var sum = 0.0
            for j in 0..<k { sum += inv[i * k + j] * pull[j] }
            return sum
        }
    }

    /// Best values of the free unknowns when they need not be whole, at a given number of quads per wanted size.
    func relaxed(scale: Double) -> [Double] { unitRelaxed.map { $0 * scale } }

    /// Covariance and mean after a prefix of linear demands has been enforced, so adding more demands
    /// during separation tightening does not repeat the earlier updates.
    struct RoundingState {
        let k: Int
        let threads: Int
        var x: [Double]
        /// Row-major `k x k` matrix; only the upper triangle `j >= i` is read or updated.
        var c: [Double]
        private var row: [Double]

        init(x: [Double], inverse: [Double], threads: Int) {
            self.k = x.count
            self.threads = threads
            self.x = x
            self.c = inverse
            self.row = [Double](repeating: 0, count: k)
        }

        @inline(__always)
        private static func updateRow(_ i: Int, _ b: UnsafeMutablePointer<Double>, _ r: UnsafePointer<Double>,
                                      stride k: Int, size m: Int, spread: Double) {
            let s = r[i] / spread
            guard s != 0 else { return }
            let dst = b + i * k
            var j = i
            while j + 3 < m {
                dst[j] -= s * r[j]
                dst[j + 1] -= s * r[j + 1]
                dst[j + 2] -= s * r[j + 2]
                dst[j + 3] -= s * r[j + 3]
                j += 4
            }
            while j < m { dst[j] -= s * r[j]; j += 1 }
        }

        @inline(__always)
        private static func rankOneUpdate(_ base: UnsafeMutablePointer<Double>, stride k: Int, size m: Int,
                                          row: UnsafePointer<Double>, spread: Double, threads: Int) {
            if threads > 1 && m >= 768 {
                nonisolated(unsafe) let b = base, r = row
                let pairs = (m + 1) / 2
                quadParallelFor(pairs, threads: threads) { p in
                    updateRow(p, b, r, stride: k, size: m, spread: spread)
                    let other = m - 1 - p
                    if other != p { updateRow(other, b, r, stride: k, size: m, spread: spread) }
                }
            } else {
                for i in 0..<m { updateRow(i, base, row, stride: k, size: m, spread: spread) }
            }
        }

        /// Enforce `sum_i a_i x_i = value` on the active variables.
        mutating func apply(_ demand: (form: QuadForm, value: Int)) {
            guard k > 0 else { return }
            let target = Double(demand.value - demand.form.constant)
            let k = self.k, threads = self.threads
            for j in 0..<k { row[j] = 0 }
            c.withUnsafeMutableBufferPointer { cBuf in
                row.withUnsafeMutableBufferPointer { rBuf in
                    let base = cBuf.baseAddress!, rp = rBuf.baseAddress!
                    for term in demand.form.terms {
                        let i = Int(term.unknown), f = Double(term.factor)
                        for j in 0..<i { rp[j] += f * base[j * k + i] }
                        let src = base + i * k
                        for j in i..<k { rp[j] += f * src[j] }
                    }
                    var spread = 0.0, now = 0.0
                    for term in demand.form.terms {
                        let i = Int(term.unknown), f = Double(term.factor)
                        spread += f * rp[i]
                        now += f * x[i]
                    }
                    guard spread > 1e-12 else { return }
                    let step = (target - now) / spread
                    for j in 0..<k { x[j] += step * rp[j] }
                    Self.rankOneUpdate(base, stride: k, size: k, row: rp, spread: spread, threads: threads)
                }
            }
        }

        /// Greedily round the remaining unknowns, nearest to an integer first, leaving `self` unchanged.
        func finish() throws -> [Int] {
            guard k > 0 else { return [] }
            let k = self.k, threads = self.threads
            var x = self.x, c = self.c, row = [Double](repeating: 0, count: k)
            var id = Array(0..<k), result = [Int](repeating: 0, count: k), m = k
            try c.withUnsafeMutableBufferPointer { cBuf in
                try row.withUnsafeMutableBufferPointer { rBuf in
                    let base = cBuf.baseAddress!, rp = rBuf.baseAddress!
                    while m > 0 {
                        var minGap = Double.infinity
                        for r in 0..<m {
                            let d = abs(x[r] - x[r].rounded())
                            if d < minGap { minGap = d }
                        }
                        var best = -1, bestId = Int.max
                        for r in 0..<m {
                            let d = abs(x[r] - x[r].rounded())
                            if d <= minGap + 1e-12 && id[r] < bestId {
                                best = r
                                bestId = id[r]
                            }
                        }
                        guard best >= 0, abs(x[best]) < 1e9 else {
                            throw ModelingError("The quad layout of this surface did not settle")
                        }
                        let now = x[best], rounded = now.rounded()
                        result[bestId] = Int(rounded)
                        for j in 0..<best { rp[j] = base[j * k + best] }
                        let bestRow = base + best * k
                        for j in best..<m { rp[j] = bestRow[j] }
                        let spread = rp[best]
                        let last = m - 1
                        if best != last {
                            for i in 0..<best {
                                let tmp = base[i * k + best]
                                base[i * k + best] = base[i * k + last]
                                base[i * k + last] = tmp
                            }
                            for i in (best + 1)..<last {
                                let tmp = base[best * k + i]
                                base[best * k + i] = base[i * k + last]
                                base[i * k + last] = tmp
                            }
                            base[best * k + best] = base[last * k + last]
                            x[best] = x[last]
                            rp[best] = rp[last]
                            id[best] = id[last]
                        }
                        m = last
                        guard spread > 1e-12, m > 0 else { continue }
                        let step = (rounded - now) / spread
                        for j in 0..<m { x[j] += step * rp[j] }
                        Self.rankOneUpdate(base, stride: k, size: m, row: rp, spread: spread, threads: threads)
                    }
                }
            }
            return result
        }
    }

    func roundingState(scale: Double) -> RoundingState { RoundingState(x: relaxed(scale: scale), inverse: inverse, threads: threads) }

    /// Settle whole values one at a time, nearest first, letting the rest
    /// adjust after each. `demands` are forms over the free unknowns and the
    /// value each must take; they are settled first, in order.
    func rounded(scale: Double, demands: [(form: QuadForm, value: Int)] = []) throws -> [Int] {
        var state = roundingState(scale: scale)
        for demand in demands { state.apply(demand) }
        return try state.finish()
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
