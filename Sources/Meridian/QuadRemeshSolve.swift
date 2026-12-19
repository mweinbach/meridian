import Foundation

/// Finds grid coordinates for a chart: the pair of functions whose gradients
/// come nearest the cross field at the wanted quad size, among those that
/// meet every whole-number condition exactly.
struct QuadSolve {
    /// Reusable chart assembly and symbolic structure across stiffening passes on the same chart.
    struct Cache {
        let symbolic: QuadFactor.Symbolic
        let entryStart: [Int32]
        let baseValues: [Double]
        let rightStart: [Int32]
        let rightIndex: [Int32]
        let rightValue: [Double]
        let baseRight: [Double]
        let free: [Int32]
        let expressed: [QuadForm]
        let uses: [[(Int, Double)]]
    }

    let chart: QuadChart
    let cache: Cache
    var symbolic: QuadFactor.Symbolic { cache.symbolic }
    private let factor: QuadFactor
    /// Right side of the system at a scale of one quad per wanted size.
    private let carried: [Double]
    /// Free whole numbers, and each raw unknown in terms of them.
    var free: [Int32] { cache.free }
    private var expressed: [QuadForm] { cache.expressed }
    /// Inverse of the dense system the free whole numbers obey, its right side, and the relaxed solution at scale 1.
    private let inverse: [Double]
    private let pull: [Double]
    private let unitRelaxed: [Double]
    private let threads: Int
    private let blocked: Bool

    /// `stiff` weighs each triangle: raising it where a layout folded over irons the fold out.
    /// Pass `cache` from an earlier solve on the same chart to skip assembly, dissection and symbolic analysis.
    init(_ chart: QuadChart, stiff: [Double], threads: Int, cache existing: Cache? = nil, blocked: Bool = false) {
        self.chart = chart
        self.threads = max(1, threads)
        self.blocked = blocked
        let mesh = chart.mesh, frames = chart.frames, n = chart.realCount, raw = chart.unknowns

        let cache: Cache
        let values: [Double]
        var right: [Double]
        if let existing {
            cache = existing
            var scaled = existing.baseValues
            right = existing.baseRight
            let eStart = existing.entryStart, rStart = existing.rightStart
            let rIdx = existing.rightIndex, rVal = existing.rightValue
            for t in 0..<mesh.triangleCount {
                let s = stiff[t]
                guard s != 1 else { continue }
                for idx in Int(eStart[t])..<Int(eStart[t + 1]) { scaled[idx] *= s }
                let delta = s - 1
                for idx in Int(rStart[t])..<Int(rStart[t + 1]) { right[Int(rIdx[idx])] += delta * rVal[idx] }
            }
            values = scaled
        } else {
            // Express the raw unknowns by the free ones.
            let integers = chart.integers
            var free: [Int32] = [], placed = [Int32](repeating: -1, count: integers.count)
            for i in 0..<integers.count where integers.known[i] == nil {
                placed[i] = Int32(free.count)
                free.append(Int32(i))
            }
            let k = free.count
            let expressed = (0..<raw).map { i -> QuadForm in
                var form = integers.known[i] ?? QuadForm(unknown: i)
                for j in form.terms.indices { form.terms[j].unknown = placed[Int(form.terms[j].unknown)] }
                return form
            }

            var entries = QuadEntries()
            var entryStart = [Int32](repeating: 0, count: mesh.triangleCount + 1)
            var rightStart = [Int32](repeating: 0, count: mesh.triangleCount + 1)
            var rightIndex: [Int32] = [], rightValue: [Double] = []
            var baseRight = [Double](repeating: 0, count: n + raw)
            entries.row.reserveCapacity(mesh.triangleCount * 22)
            entries.column.reserveCapacity(mesh.triangleCount * 22)
            entries.value.reserveCapacity(mesh.triangleCount * 22)
            var terms: [(Int, Double)] = []
            terms.reserveCapacity(16)
            for t in 0..<mesh.triangleCount {
                let c0 = Int(mesh.corner[3 * t]), c1 = Int(mesh.corner[3 * t + 1]), c2 = Int(mesh.corner[3 * t + 2])
                let size = (mesh.size[c0] + mesh.size[c1] + mesh.size[c2]) / 3
                let axis0 = frames.direction(t, chart.heading[t]) / size
                let axis1 = frames.direction(t, chart.heading[t] + .pi / 2) / size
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
                let hasBisector = bisector != .zero
                let sideways = hasBisector ? QuadMath.cross(frames.normal[t], bisector) : .zero
                for h in 3 * t..<3 * t + 3 {
                    let o = mesh.position[Int(mesh.corner[QuadSurface.prev(h)])]
                    let a = mesh.position[Int(mesh.corner[h])], b = mesh.position[mesh.target(h)]
                    let weight = 0.5 * QuadMath.dot(a - o, b - o) / max(2 * frames.area[t], 1e-300)
                    let edge = b - a
                    let openedEdge = hasBisector
                        ? bisector * (along * QuadMath.dot(edge, bisector)) + sideways * (across * QuadMath.dot(edge, sideways))
                        : edge
                    for c in 0..<2 {
                        let from = chart.component(h, c), to = chart.component(QuadSurface.next(h), c)
                        terms.removeAll(keepingCapacity: true)
                        let rTo = Int(chart.real[to.slot])
                        if rTo >= 0 { terms.append((rTo, Double(to.sign))) } else {
                            let s = Double(to.sign)
                            for term in chart.whole[to.slot].terms { terms.append((n + Int(term.unknown), s * Double(term.factor))) }
                        }
                        let rFrom = Int(chart.real[from.slot])
                        if rFrom >= 0 { terms.append((rFrom, -Double(from.sign))) } else {
                            let s = -Double(from.sign)
                            for term in chart.whole[from.slot].terms { terms.append((n + Int(term.unknown), s * Double(term.factor))) }
                        }
                        if to.shift != from.shift {
                            for term in (to.shift - from.shift).terms { terms.append((n + Int(term.unknown), Double(term.factor))) }
                        }
                        let goal = QuadMath.dot(openedEdge, c == 0 ? axis0 : axis1)
                        let wg = weight * goal
                        for i in 0..<terms.count {
                            let x = terms[i]
                            let rv = wg * x.1
                            baseRight[x.0] += rv
                            rightIndex.append(Int32(x.0))
                            rightValue.append(rv)
                            entries.add(x.0, x.0, weight * x.1 * x.1)
                            for j in (i + 1)..<terms.count {
                                let y = terms[j]
                                if y.0 == x.0 { entries.add(x.0, x.0, 2 * weight * x.1 * y.1) } else { entries.add(x.0, y.0, weight * x.1 * y.1) }
                            }
                        }
                    }
                }
                entryStart[t + 1] = Int32(entries.value.count)
                rightStart[t + 1] = Int32(rightIndex.count)
            }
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
            let ordering = QuadFactor.Ordering(active: active, points: mesh.position, neighbors: (start, column), threads: self.threads)
            let symbolic = QuadFactor.Symbolic(owner: owner, ordering: ordering, entries: entries, tail: raw, threads: threads)
            var uses = [[(Int, Double)]](repeating: [], count: k)
            for i in 0..<raw {
                for term in expressed[i].terms { uses[Int(term.unknown)].append((i, Double(term.factor))) }
            }
            let baseValues = entries.value
            cache = Cache(symbolic: symbolic, entryStart: entryStart, baseValues: baseValues,
                          rightStart: rightStart, rightIndex: rightIndex, rightValue: rightValue, baseRight: baseRight,
                          free: free, expressed: expressed, uses: uses)
            var scaled = baseValues
            right = baseRight
            for t in 0..<mesh.triangleCount {
                let s = stiff[t]
                guard s != 1 else { continue }
                for idx in Int(entryStart[t])..<Int(entryStart[t + 1]) { scaled[idx] *= s }
                let delta = s - 1
                for idx in Int(rightStart[t])..<Int(rightStart[t + 1]) { right[Int(rightIndex[idx])] += delta * rightValue[idx] }
            }
            values = scaled
        }
        self.cache = cache
        let k = cache.free.count
        factor = QuadFactor(symbolic: cache.symbolic, values: values, threads: self.threads)
        carried = factor.forward(right)

        // Reduce the dense raw system S to N^T S N over the k free unknowns.
        let dense = factor.reduced, carried = carried, expressed = cache.expressed, fixedUses = cache.uses
        var rows = [Double](repeating: 0, count: raw * k)
        if raw > 0 && k > 0 {
            rows.withUnsafeMutableBufferPointer { rBuf in
                dense.withUnsafeBufferPointer { dBuf in
                    nonisolated(unsafe) let rp = rBuf.baseAddress!, dp = dBuf.baseAddress!
                    quadParallelFor(raw, threads: threads) { i in
                        let row = rp + i * k
                        for j in 0..<i {
                            let s = dp[j * raw + i]
                            guard s != 0 else { continue }
                            for term in expressed[j].terms { row[Int(term.unknown)] += s * Double(term.factor) }
                        }
                        let col = dp + i * raw
                        for j in i..<raw {
                            let s = col[j]
                            guard s != 0 else { continue }
                            for term in expressed[j].terms { row[Int(term.unknown)] += s * Double(term.factor) }
                        }
                    }
                }
            }
        }
        var system = [Double](repeating: 0, count: k * k), pull = [Double](repeating: 0, count: k)
        if k > 0 {
            system.withUnsafeMutableBufferPointer { sBuf in
                pull.withUnsafeMutableBufferPointer { pBuf in
                    rows.withUnsafeBufferPointer { rBuf in
                        nonisolated(unsafe) let sp = sBuf.baseAddress!, pp = pBuf.baseAddress!, rp = rBuf.baseAddress!
                        quadParallelFor(k, threads: threads) { f in
                            let sysRow = sp + f * k
                            var p = 0.0
                            for (i, x) in fixedUses[f] {
                                let r = rp + i * k
                                for j in 0..<k { sysRow[j] += x * r[j] }
                                p += x * carried[n + i]
                            }
                            pp[f] = p
                        }
                    }
                }
            }
        }
        self.pull = pull
        let inv = QuadDense.inverse(system, size: k, threads: threads, blocked: blocked)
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
        // Use blocked rank-16 updates on large structured free-unknown systems (at or above `rankOneUpdate`'s
        // parallel dispatch threshold); smaller and smooth-surface systems flush every step to preserve exact
        // sequential summation order.
        private static let flushBlock = 16
        private static let blockThreshold = 256
        let k: Int
        let threads: Int
        let blocked: Bool
        let minSpread: Double
        var x: [Double]
        /// Row-major `k x k` matrix; only the upper triangle `j >= i` is read or updated.
        var c: [Double]
        private var row: [Double]
        private var scratchC: [Double] = []
        private var scratchU: [Double] = []
        private var scratchScale = [Double](repeating: 0, count: flushBlock)

        init(x: [Double], inverse: [Double], threads: Int, blocked: Bool = false) {
            self.k = x.count
            self.threads = threads
            self.blocked = blocked
            var maxDiag = 1.0
            for i in 0..<x.count { maxDiag = max(maxDiag, inverse[i * x.count + i]) }
            self.minSpread = 1e-12 * maxDiag
            self.x = x
            self.c = inverse
            self.row = [Double](repeating: 0, count: x.count)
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
            if threads > 1 && m >= 256 {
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

        @inline(__always)
        private static func flushRow(_ i: Int, _ base: UnsafeMutablePointer<Double>, stride k: Int, size m: Int,
                                     vectors up: UnsafePointer<Double>, scales sp: UnsafePointer<Double>, count: Int) {
            let dst = base + i * k
            var b = 0
            while b + 3 < count {
                let u0 = up + b * k, u1 = u0 + k, u2 = u1 + k, u3 = u2 + k
                let a0 = u0[i] * sp[b], a1 = u1[i] * sp[b + 1], a2 = u2[i] * sp[b + 2], a3 = u3[i] * sp[b + 3]
                if a0 != 0 || a1 != 0 || a2 != 0 || a3 != 0 {
                    for j in i..<m {
                        dst[j] = dst[j] + a0 * u0[j] + a1 * u1[j] + a2 * u2[j] + a3 * u3[j]
                    }
                }
                b += 4
            }
            while b < count {
                let u0 = up + b * k, a0 = u0[i] * sp[b]
                if a0 != 0 { for j in i..<m { dst[j] += a0 * u0[j] } }
                b += 1
            }
        }

        private static func flushUpdates(_ base: UnsafeMutablePointer<Double>, stride k: Int, size m: Int,
                                         vectors up: UnsafePointer<Double>, scales sp: UnsafePointer<Double>, count: Int, threads: Int) {
            if threads > 1 && m >= 192 {
                nonisolated(unsafe) let b = base, u = up, s = sp
                let pairs = (m + 1) / 2
                quadParallelFor(pairs, threads: threads) { p in
                    flushRow(p, b, stride: k, size: m, vectors: u, scales: s, count: count)
                    let other = m - 1 - p
                    if other != p { flushRow(other, b, stride: k, size: m, vectors: u, scales: s, count: count) }
                }
            } else {
                for i in 0..<m { flushRow(i, base, stride: k, size: m, vectors: up, scales: sp, count: count) }
            }
        }

        /// Enforce `sum_i a_i x_i = value` on the active variables.
        mutating func apply(_ demand: (form: QuadForm, value: Int)) {
            guard k > 0 else { return }
            let target = Double(demand.value - demand.form.constant)
            let k = self.k, threads = self.threads, minSpread = self.minSpread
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
                    guard spread > minSpread else { return }
                    let step = (target - now) / spread
                    for j in 0..<k { x[j] += step * rp[j] }
                    Self.rankOneUpdate(base, stride: k, size: k, row: rp, spread: spread, threads: threads)
                }
            }
        }

        /// Greedily round the remaining unknowns, nearest to an integer first, leaving `x` and `c` unchanged.
        mutating func finish() throws -> [Int] {
            guard k > 0 else { return [] }
            let k = self.k, threads = self.threads, minSpread = self.minSpread
            let blockSize = (blocked && k >= Self.blockThreshold) ? Self.flushBlock : 1
            var x = self.x
            if scratchC.count != c.count {
                scratchC = c
            } else {
                scratchC.withUnsafeMutableBufferPointer { dst in
                    c.withUnsafeBufferPointer { src in
                        for i in 0..<k {
                            UnsafeMutableRawPointer(dst.baseAddress! + i * k + i)
                                .copyMemory(from: src.baseAddress! + i * k + i, byteCount: (k - i) * 8)
                        }
                    }
                }
            }
            if scratchU.count != blockSize * k { scratchU = [Double](repeating: 0, count: blockSize * k) }
            var id = Array(0..<k), result = [Int](repeating: 0, count: k), m = k, bufCount = 0
            try scratchC.withUnsafeMutableBufferPointer { cBuf in
                try row.withUnsafeMutableBufferPointer { rBuf in
                    try scratchU.withUnsafeMutableBufferPointer { uBuf in
                        try scratchScale.withUnsafeMutableBufferPointer { sBuf in
                            let base = cBuf.baseAddress!, rp = rBuf.baseAddress!, up = uBuf.baseAddress!, sp = sBuf.baseAddress!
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
                                for b in 0..<bufCount {
                                    let u = up + b * k, a = u[best] * sp[b]
                                    guard a != 0 else { continue }
                                    var j = 0
                                    while j + 3 < m {
                                        rp[j] += a * u[j]
                                        rp[j + 1] += a * u[j + 1]
                                        rp[j + 2] += a * u[j + 2]
                                        rp[j + 3] += a * u[j + 3]
                                        j += 4
                                    }
                                    while j < m { rp[j] += a * u[j]; j += 1 }
                                }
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
                                    for b in 0..<bufCount { (up + b * k)[best] = (up + b * k)[last] }
                                    x[best] = x[last]
                                    rp[best] = rp[last]
                                    id[best] = id[last]
                                }
                                m = last
                                guard spread > minSpread, m > 0 else { continue }
                                let step = (rounded - now) / spread
                                for j in 0..<m { x[j] += step * rp[j] }
                                UnsafeMutableRawPointer(up + bufCount * k).copyMemory(from: rp, byteCount: m * 8)
                                sp[bufCount] = -1.0 / spread
                                bufCount += 1
                                if bufCount == blockSize {
                                    Self.flushUpdates(base, stride: k, size: m, vectors: up, scales: sp, count: bufCount, threads: threads)
                                    bufCount = 0
                                }
                            }
                        }
                    }
                }
            }
            return result
        }
    }

    func roundingState(scale: Double) -> RoundingState { RoundingState(x: relaxed(scale: scale), inverse: inverse, threads: threads, blocked: blocked) }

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
    static func inverse(_ matrix: [Double], size n: Int, threads: Int, blocked: Bool = false) -> [Double] {
        guard n > 0 else { return [] }
        // Column-major lower triangle equals row-major upper, so symmetric input needs no transpose.
        var l = matrix
        _ = eliminate(&l, size: n, pivots: n, threads: threads)
        // Columns of the inverse of L in a single flat array (column j stored at j * n), then their symmetric products.
        var columns = [Double](repeating: 0, count: n * n)
        columns.withUnsafeMutableBufferPointer { cBuf in
            l.withUnsafeBufferPointer { fBuf in
                nonisolated(unsafe) let cp = cBuf.baseAddress!, fp = fBuf.baseAddress!
                @Sendable func solveCol(_ j: Int) {
                    let x = cp + j * n
                    guard fp[j * n + j] > 0 else { return }
                    x[j] = 1
                    for i in j..<n {
                        let col = fp + i * n, d = col[i]
                        let y = d > 0 ? x[i] / d : 0
                        x[i] = y
                        guard y != 0 else { continue }
                        for r in (i + 1)..<max(i + 1, n) { x[r] -= col[r] * y }
                    }
                }
                let pairs = (n + 1) / 2
                quadParallelFor(pairs, threads: threads) { p in
                    solveCol(p)
                    let other = n - 1 - p
                    if other != p { solveCol(other) }
                }
            }
        }
        var result = [Double](repeating: 0, count: n * n)
        result.withUnsafeMutableBufferPointer { rBuf in
            columns.withUnsafeBufferPointer { cBuf in
                nonisolated(unsafe) let rp = rBuf.baseAddress!, cp = cBuf.baseAddress!
                @Sendable func dotRow(_ i: Int) {
                    let ci = cp + i * n
                    for j in i..<n {
                        let cj = cp + j * n
                        let sum: Double
                        if blocked && n >= 256 {
                            var s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0
                            var r = j
                            while r + 3 < n {
                                s0 += ci[r] * cj[r]
                                s1 += ci[r + 1] * cj[r + 1]
                                s2 += ci[r + 2] * cj[r + 2]
                                s3 += ci[r + 3] * cj[r + 3]
                                r += 4
                            }
                            while r < n { s0 += ci[r] * cj[r]; r += 1 }
                            sum = (s0 + s1) + (s2 + s3)
                        } else {
                            var s = 0.0
                            for r in j..<n { s += ci[r] * cj[r] }
                            sum = s
                        }
                        rp[i * n + j] = sum
                        rp[j * n + i] = sum
                    }
                }
                let pairs = (n + 1) / 2
                quadParallelFor(pairs, threads: threads) { p in
                    dotRow(p)
                    let other = n - 1 - p
                    if other != p { dotRow(other) }
                }
            }
        }
        return result
    }
}
