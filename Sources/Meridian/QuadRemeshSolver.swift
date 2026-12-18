import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Run `body` for `0..<count` across up to `threads` workers with fixed ranges and no lock per iteration.
/// Each call must be independent of the others so results do not depend on scheduling or thread count.
func quadParallelFor(_ count: Int, threads: Int, _ body: @Sendable (Int) -> Void) {
    guard count > 0 else { return }
    #if canImport(Dispatch)
    let workers = max(1, min(threads, count))
    if workers > 1 {
        if workers == count {
            DispatchQueue.concurrentPerform(iterations: count, execute: body)
        } else {
            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                let start = worker * count / workers
                let end = (worker + 1) * count / workers
                for i in start..<end { body(i) }
            }
        }
        return
    }
    #endif
    for i in 0..<count { body(i) }
}

/// Symmetric entries of a sparse matrix, gathered in any order. Row and
/// column are unknowns; each pair is given once, in either order.
struct QuadEntries {
    var row: [Int32] = [], column: [Int32] = [], value: [Double] = []

    mutating func add(_ i: Int, _ j: Int, _ x: Double) {
        row.append(Int32(truncatingIfNeeded: max(i, j)))
        column.append(Int32(truncatingIfNeeded: min(i, j)))
        value.append(x)
    }
}

/// Direct solver for symmetric positive semidefinite systems on a surface.
/// Unknowns belong to points in space, which are cut in half again and again
/// with a thin separating layer between the halves; each layer becomes one
/// dense front of a multifrontal Cholesky factorization. Trailing unknowns
/// may be left out of the elimination: they stay symbolic, and the factor
/// then holds the dense system they obey once every other unknown has taken
/// its best value for them. Directions the matrix does not see get the value zero.
struct QuadFactor {
    /// Nested dissection of a point set, reusable across systems on the same points (different DOFs or values).
    struct Ordering: Sendable {
        struct Node: Sendable { var own: [Int32], children: [Int] }
        let nodes: [Node]
        let levels: [[Int]]
        let pointCount: Int

        init(active: [Int32], points: [D3], neighbors: (start: [Int32], column: [Int32])) {
            pointCount = points.count
            var tree = Dissection(points: points, neighbors: neighbors)
            if !active.isEmpty { tree.cut(active) }
            nodes = tree.nodes
            levels = tree.levels
        }
    }

    /// Reusable sparsity structure and entry mapping for a fixed `(owner, tail, entries.row/column)`.
    struct Symbolic: Sendable {
        struct FrontShape: Sendable {
            var first = 0, own = 0
            var boundary: [Int32] = []
            var children: [Int] = []
            var childMaps: [[Int]] = []
            /// CSR entry indices into `values` and their target index inside the `size * size` front matrix.
            var entryIndex: [Int32] = []
            var entryOffset: [Int32] = []
        }

        let count: Int, tail: Int
        let place: [Int32]
        let fronts: [FrontShape]
        let levels: [[Int]]
        let tailIndex: [Int32]
        let tailOffset: [Int32]
        let maxBoundary: Int

        init(owner: [Int32], ordering: Ordering, entries: QuadEntries, tail: Int = 0, threads: Int) {
            count = owner.count
            self.tail = tail
            var held = [Int32](repeating: 0, count: ordering.pointCount)
            for p in owner { held[Int(p)] += 1 }
            var firstOf = [Int32](repeating: 0, count: ordering.pointCount), next = 0
            var fronts: [FrontShape] = []
            fronts.reserveCapacity(ordering.nodes.count)
            for node in ordering.nodes {
                var front = FrontShape()
                front.first = next
                front.children = node.children
                for p in node.own {
                    firstOf[Int(p)] = Int32(next)
                    next += Int(held[Int(p)])
                }
                front.own = next - front.first
                fronts.append(front)
            }
            var place = [Int32](repeating: 0, count: count + tail)
            for i in 0..<count {
                place[i] = firstOf[Int(owner[i])]
                firstOf[Int(owner[i])] += 1
            }
            for i in 0..<tail { place[count + i] = Int32(count + i) }
            self.place = place
            levels = ordering.levels

            let total = count + tail
            var start = [Int32](repeating: 0, count: total + 1)
            var rows = [Int32](repeating: 0, count: entries.row.count), columns = rows
            for k in entries.row.indices {
                let i = place[Int(entries.row[k])], j = place[Int(entries.column[k])]
                (rows[k], columns[k]) = (max(i, j), min(i, j))
                start[Int(columns[k]) + 1] += 1
            }
            for i in 0..<total { start[i + 1] += start[i] }
            var fill = start, order = [Int32](repeating: 0, count: rows.count)
            for k in rows.indices {
                order[Int(fill[Int(columns[k])])] = Int32(k)
                fill[Int(columns[k])] += 1
            }
            let begin = start, slots = order, row = rows
            for level in levels.reversed() {
                let known = fronts
                let done = formParallelMap(level.count, threads: level.count > 1 ? threads : 1) { job -> FrontShape in
                    var front = known[level[job]]
                    let first = front.first, last = front.first + front.own
                    var touched: [Int32] = []
                    for j in first..<last {
                        for s in Int(begin[j])..<Int(begin[j + 1]) where Int(row[Int(slots[s])]) >= last {
                            touched.append(row[Int(slots[s])])
                        }
                    }
                    for c in front.children {
                        for x in known[c].boundary where Int(x) >= last { touched.append(x) }
                    }
                    touched.sort()
                    front.boundary.reserveCapacity(touched.count)
                    for x in touched where front.boundary.last != x { front.boundary.append(x) }
                    let size = front.own + front.boundary.count
                    var entryCount = 0
                    for j in first..<last { entryCount += Int(begin[j + 1] - begin[j]) }
                    front.entryIndex.reserveCapacity(entryCount)
                    front.entryOffset.reserveCapacity(entryCount)
                    for j in first..<last {
                        let colOff = (j - first) * size
                        for s in Int(begin[j])..<Int(begin[j + 1]) {
                            let k = slots[s], r = row[Int(k)]
                            let i: Int
                            if Int(r) < last {
                                i = Int(r) - first
                            } else {
                                var low = 0, high = front.boundary.count
                                while low < high {
                                    let middle = (low + high) / 2
                                    if front.boundary[middle] < r { low = middle + 1 } else { high = middle }
                                }
                                i = front.own + low
                            }
                            front.entryIndex.append(k)
                            front.entryOffset.append(Int32(colOff + i))
                        }
                    }
                    front.childMaps = front.children.map { c in
                        var hint = 0
                        return known[c].boundary.map { x -> Int in
                            if Int(x) < last { return Int(x) - first }
                            while front.boundary[hint] != x { hint += 1 }
                            return front.own + hint
                        }
                    }
                    return front
                }
                for (job, index) in level.enumerated() { fronts[index] = done[job] }
            }
            self.fronts = fronts
            maxBoundary = fronts.map { $0.boundary.count }.max() ?? 0
            var tIndex: [Int32] = [], tOffset: [Int32] = []
            if tail > 0 {
                for j in 0..<tail {
                    for s in Int(begin[count + j])..<Int(begin[count + j + 1]) {
                        let k = slots[s]
                        tIndex.append(k)
                        tOffset.append(Int32(j * tail + Int(row[Int(k)]) - count))
                    }
                }
            }
            (tailIndex, tailOffset) = (tIndex, tOffset)
        }
    }

    private struct Front {
        var first = 0, own = 0
        var boundary: [Int32] = []
        /// Column-major lower trapezoid: `own` columns of `own + boundary` rows.
        var factor: [Double] = []
    }

    private let count: Int, tail: Int
    private let maxBoundary: Int
    /// Elimination place of each unknown.
    private let place: [Int32]
    private var fronts: [Front] = []
    /// Dense lower system over the trailing unknowns, column-major, `tail` square.
    private(set) var reduced: [Double] = []

    /// - Parameters:
    ///   - owner: the point each leading unknown sits at.
    ///   - neighbors: row starts and columns of the points' adjacency.
    ///   - tail: number of unknowns after the leading ones that stay symbolic.
    init(owner: [Int32], points: [D3], neighbors: (start: [Int32], column: [Int32]), entries: QuadEntries, tail: Int = 0, threads: Int) {
        var held = [Int32](repeating: 0, count: points.count)
        for p in owner { held[Int(p)] += 1 }
        let active = owner.isEmpty ? [] : (0..<Int32(points.count)).filter { held[Int($0)] > 0 }
        let ordering = Ordering(active: active, points: points, neighbors: neighbors)
        let symbolic = Symbolic(owner: owner, ordering: ordering, entries: entries, tail: tail, threads: threads)
        self.init(symbolic: symbolic, values: entries.value, threads: threads)
    }

    /// Factor a system sharing a previously computed `Symbolic` structure.
    init(symbolic: Symbolic, values: [Double], threads: Int) {
        count = symbolic.count
        tail = symbolic.tail
        place = symbolic.place
        maxBoundary = symbolic.maxBoundary
        fronts = [Front](repeating: Front(), count: symbolic.fronts.count)
        var updates = [[Double]](repeating: [], count: symbolic.fronts.count)
        let shapes = symbolic.fronts
        for level in symbolic.levels.reversed() {
            let pieces = updates
            // On the top levels a handful of huge fronts exist: keep all threads busy inside each front.
            let maxSize = level.reduce(0) { max($0, shapes[$1].own + shapes[$1].boundary.count) }
            let innerParallel = level.count == 1 || (threads > 1 && level.count <= 4 && maxSize >= 256)
            let frontThreads = innerParallel ? threads : 1
            let levelThreads = innerParallel ? 1 : threads
            let done = formParallelMap(level.count, threads: levelThreads) { job -> (Front, [Double]) in
                let shape = shapes[level[job]]
                let size = shape.own + shape.boundary.count
                var matrix = [Double](repeating: 0, count: size * size)
                matrix.withUnsafeMutableBufferPointer { m in
                    for idx in shape.entryIndex.indices {
                        m[Int(shape.entryOffset[idx])] += values[Int(shape.entryIndex[idx])]
                    }
                    for (ci, c) in shape.children.enumerated() {
                        let map = shape.childMaps[ci], n = map.count
                        pieces[c].withUnsafeBufferPointer { source in
                            if frontThreads > 1 && n >= 256 {
                                nonisolated(unsafe) let mp = m.baseAddress!, sp = source.baseAddress!
                                quadParallelFor(n, threads: frontThreads) { q in
                                    let column = map[q] * size, sq = q * n
                                    for p in q..<n { mp[column + map[p]] += sp[sq + p] }
                                }
                            } else {
                                for q in 0..<n {
                                    let column = map[q] * size, sq = q * n
                                    for p in q..<n { m[column + map[p]] += source[sq + p] }
                                }
                            }
                        }
                    }
                }
                let update = QuadDense.eliminate(&matrix, size: size, pivots: shape.own, threads: frontThreads)
                let factor = Array(matrix[0..<size * shape.own])
                return (Front(first: shape.first, own: shape.own, boundary: shape.boundary, factor: factor), update)
            }
            for (job, index) in level.enumerated() {
                fronts[index] = done[job].0
                updates[index] = done[job].1
                for c in shapes[index].children { updates[c] = [] }
            }
        }
        guard tail > 0 else { return }
        reduced = [Double](repeating: 0, count: tail * tail)
        for idx in symbolic.tailIndex.indices {
            reduced[Int(symbolic.tailOffset[idx])] += values[Int(symbolic.tailIndex[idx])]
        }
        if let root = fronts.last, count > 0 {
            let n = root.boundary.count, piece = updates[fronts.count - 1]
            reduced.withUnsafeMutableBufferPointer { r in
                piece.withUnsafeBufferPointer { src in
                    for q in 0..<n {
                        let col = (Int(root.boundary[q]) - count) * tail, sq = q * n
                        for p in q..<n { r[col + Int(root.boundary[p]) - count] += src[sq + p] }
                    }
                }
            }
        }
    }

    private struct Dissection {
        let points: [D3]
        let neighbors: (start: [Int32], column: [Int32])
        var nodes: [Ordering.Node] = [], levels: [[Int]] = []
        private var side: [Int32]
        private var stamp: Int32 = 0

        init(points: [D3], neighbors: (start: [Int32], column: [Int32])) {
            self.points = points
            self.neighbors = neighbors
            side = [Int32](repeating: 0, count: points.count)
        }

        @discardableResult
        mutating func cut(_ list: [Int32], depth: Int = 0) -> Int {
            while levels.count <= depth { levels.append([]) }
            func finish(_ own: [Int32], _ children: [Int]) -> Int {
                nodes.append(Ordering.Node(own: own, children: children))
                levels[depth].append(nodes.count - 1)
                return nodes.count - 1
            }
            guard list.count > 40, depth < 60 else { return finish(list, []) }
            var low = D3(repeating: .infinity), high = -low
            for p in list {
                low = pointwiseMin(low, points[Int(p)])
                high = pointwiseMax(high, points[Int(p)])
            }
            let span = high - low, axis = span.x >= span.y && span.x >= span.z ? 0 : span.y >= span.z ? 1 : 2
            let keyed = list.map { (points[Int($0)][axis], $0) }.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
            let half = keyed.count / 2
            stamp += 2
            let left = stamp, right = stamp + 1
            for (i, item) in keyed.enumerated() { side[Int(item.1)] = i < half ? left : right }
            func touching(_ range: Range<Int>, _ other: Int32) -> [Int32] {
                keyed[range].map(\.1).filter { p in
                    neighbors.column[Int(neighbors.start[Int(p)])..<Int(neighbors.start[Int(p) + 1])].contains { side[Int($0)] == other }
                }
            }
            let a = touching(0..<half, right), b = touching(half..<keyed.count, left)
            let wall = a.count <= b.count ? a : b
            for p in wall { side[Int(p)] = 0 }
            let first = keyed[0..<half].map(\.1).filter { side[Int($0)] == left }
            let second = keyed[half...].map(\.1).filter { side[Int($0)] == right }
            var children: [Int] = []
            if !first.isEmpty { children.append(cut(first, depth: depth + 1)) }
            if !second.isEmpty { children.append(cut(second, depth: depth + 1)) }
            return finish(wall, children)
        }
    }

    // MARK: Solving

    @inline(__always)
    private static func forwardFront(_ front: Front, _ xp: UnsafeMutablePointer<Double>, _ lp: UnsafeMutablePointer<Double>) {
        let own = front.own, first = front.first, bCount = front.boundary.count, size = own + bCount
        guard own > 0 else { return }
        if bCount > 0 { lp.update(repeating: 0, count: bCount) }
        front.factor.withUnsafeBufferPointer { lBuf in
            let l = lBuf.baseAddress!
            for j in 0..<own {
                let col = l + j * size
                let d = col[j]
                let y = d > 0 ? xp[first + j] / d : 0
                xp[first + j] = y
                guard y != 0 else { continue }
                var i = j + 1
                while i + 3 < own {
                    xp[first + i] -= col[i] * y
                    xp[first + i + 1] -= col[i + 1] * y
                    xp[first + i + 2] -= col[i + 2] * y
                    xp[first + i + 3] -= col[i + 3] * y
                    i += 4
                }
                while i < own { xp[first + i] -= col[i] * y; i += 1 }
                let cb = col + own
                var b = 0
                while b + 3 < bCount {
                    lp[b] -= cb[b] * y
                    lp[b + 1] -= cb[b + 1] * y
                    lp[b + 2] -= cb[b + 2] * y
                    lp[b + 3] -= cb[b + 3] * y
                    b += 4
                }
                while b < bCount { lp[b] -= cb[b] * y; b += 1 }
            }
        }
    }

    @inline(__always)
    private static func backwardFront(_ front: Front, _ xp: UnsafeMutablePointer<Double>, _ lp: UnsafeMutablePointer<Double>) {
        let own = front.own, first = front.first, bCount = front.boundary.count, size = own + bCount
        guard own > 0 else { return }
        if bCount > 0 {
            front.boundary.withUnsafeBufferPointer { bnd in
                for b in 0..<bCount { lp[b] = xp[Int(bnd[b])] }
            }
        }
        front.factor.withUnsafeBufferPointer { lBuf in
            let l = lBuf.baseAddress!
            for j in stride(from: own - 1, through: 0, by: -1) {
                let col = l + j * size
                var s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0
                var i = j + 1
                while i + 3 < own {
                    s0 += col[i] * xp[first + i]
                    s1 += col[i + 1] * xp[first + i + 1]
                    s2 += col[i + 2] * xp[first + i + 2]
                    s3 += col[i + 3] * xp[first + i + 3]
                    i += 4
                }
                while i < own { s0 += col[i] * xp[first + i]; i += 1 }
                let cb = col + own
                var b = 0
                while b + 3 < bCount {
                    s0 += cb[b] * lp[b]
                    s1 += cb[b + 1] * lp[b + 1]
                    s2 += cb[b + 2] * lp[b + 2]
                    s3 += cb[b + 3] * lp[b + 3]
                    b += 4
                }
                while b < bCount { s0 += cb[b] * lp[b]; b += 1 }
                let sum = xp[first + j] - ((s0 + s1) + (s2 + s3))
                let d = col[j]
                xp[first + j] = d > 0 ? sum / d : 0
            }
        }
    }

    /// Carry a right side over all unknowns through the elimination. The
    /// last `tail` values become the right side of the reduced system.
    func forward(_ right: [Double]) -> [Double] {
        guard count + tail > 0 else { return [] }
        var x = [Double](repeating: 0, count: count + tail)
        for i in x.indices { x[Int(place[i])] = right[i] }
        var local = [Double](repeating: 0, count: max(1, maxBoundary))
        x.withUnsafeMutableBufferPointer { xBuf in
            local.withUnsafeMutableBufferPointer { loc in
                let xp = xBuf.baseAddress!, lp = loc.baseAddress!
                for front in fronts where front.own > 0 {
                    Self.forwardFront(front, xp, lp)
                    let bCount = front.boundary.count
                    if bCount > 0 {
                        front.boundary.withUnsafeBufferPointer { bnd in
                            for b in 0..<bCount { xp[Int(bnd[b])] += lp[b] }
                        }
                    }
                }
            }
        }
        return x
    }

    /// Finish a solve begun by `forward`, with the trailing unknowns set to `values`.
    func backward(_ carried: [Double], tail values: [Double] = []) -> [Double] {
        guard !carried.isEmpty else { return [] }
        var x = carried
        for i in 0..<tail { x[count + i] = values[i] }
        var local = [Double](repeating: 0, count: max(1, maxBoundary))
        x.withUnsafeMutableBufferPointer { xBuf in
            local.withUnsafeMutableBufferPointer { loc in
                let xp = xBuf.baseAddress!, lp = loc.baseAddress!
                for front in fronts.reversed() where front.own > 0 {
                    Self.backwardFront(front, xp, lp)
                }
            }
        }
        return (0..<count + tail).map { x[Int(place[$0])] }
    }

    func solve(_ right: [Double]) -> [Double] { backward(forward(right)) }
}

/// Dense symmetric elimination on column-major lower triangles.
enum QuadDense {
    /// Cholesky on the first `pivots` columns of a `size` square matrix.
    /// Returns the updated remainder, packed as a square lower triangle.
    /// A pivot lost to rounding leaves a zero column: that unknown is free.
    static func eliminate(_ matrix: inout [Double], size: Int, pivots: Int, threads: Int) -> [Double] {
        let rest = size - pivots
        var remainder = [Double](repeating: 0, count: rest * rest)
        let scale = (0..<pivots).map { matrix[$0 * size + $0] }
        matrix.withUnsafeMutableBufferPointer { buffer in
            let m = buffer.baseAddress!
            let block = 48
            var start = 0
            while start < pivots {
                let end = min(pivots, start + block)
                for j in start..<end {
                    let column = m + j * size
                    var k = start
                    while k + 1 < j {
                        let a = m + k * size, b = a + size, x = a[j], y = b[j]
                        for i in j..<size { column[i] = column[i] - a[i] * x - b[i] * y }
                        k += 2
                    }
                    if k < j {
                        let a = m + k * size, x = a[j]
                        for i in j..<size { column[i] -= a[i] * x }
                    }
                    let d = column[j]
                    if d > 1e-11 * scale[j] && d > 1e-300 {
                        let root = d.squareRoot(), inverse = 1 / root
                        column[j] = root
                        for i in (j + 1)..<max(j + 1, size) { column[i] *= inverse }
                    } else {
                        for i in j..<size { column[i] = 0 }
                    }
                }
                nonisolated(unsafe) let base = m
                let remaining = size - end, from = start
                if threads > 1 && remaining >= 128 {
                    let width = max(16, min(64, (remaining + threads * 2 - 1) / (threads * 2)))
                    let jobs = (remaining + width - 1) / width
                    quadParallelFor(jobs, threads: threads) { job in
                        for j in (end + job * width)..<min(size, end + (job + 1) * width) { subtract(base, size, j, from, end) }
                    }
                } else {
                    for j in end..<size { subtract(base, size, j, from, end) }
                }
                start = end
            }
        }
        for j in 0..<rest {
            for i in j..<rest { remainder[j * rest + i] = matrix[(pivots + j) * size + pivots + i] }
        }
        return remainder
    }

    /// Column j minus the product of columns `from..<to` with their entries in row j.
    @inline(__always) private static func subtract(_ m: UnsafeMutablePointer<Double>, _ size: Int, _ j: Int, _ from: Int, _ to: Int) {
        let column = m + j * size
        var k = from
        while k + 3 < to {
            let a = m + k * size, b = a + size, c = b + size, d = c + size
            let x = a[j], y = b[j], z = c[j], w = d[j]
            if x != 0 || y != 0 || z != 0 || w != 0 {
                for i in j..<size { column[i] = column[i] - a[i] * x - b[i] * y - c[i] * z - d[i] * w }
            }
            k += 4
        }
        while k < to {
            let a = m + k * size, x = a[j]
            if x != 0 { for i in j..<size { column[i] -= a[i] * x } }
            k += 1
        }
    }
}
