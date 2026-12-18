import Foundation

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
    private struct Front {
        var first = 0, own = 0
        /// Later unknowns this front touches, ascending, in elimination order.
        var boundary: [Int32] = []
        var children: [Int] = []
        /// Column-major lower trapezoid: `own` columns of `own + boundary` rows.
        var factor: [Double] = []
    }

    private let count: Int, tail: Int
    /// Elimination place of each unknown.
    private let place: [Int32]
    private var fronts: [Front] = []
    private var levels: [[Int]] = []
    /// Dense lower system over the trailing unknowns, column-major, `tail` square.
    private(set) var reduced: [Double] = []

    /// - Parameters:
    ///   - owner: the point each leading unknown sits at.
    ///   - neighbors: row starts and columns of the points' adjacency.
    ///   - tail: number of unknowns after the leading ones that stay symbolic.
    init(owner: [Int32], points: [D3], neighbors: (start: [Int32], column: [Int32]), entries: QuadEntries, tail: Int = 0, threads: Int) {
        count = owner.count
        self.tail = tail
        // Nested dissection of the points that carry unknowns.
        var held = [Int32](repeating: 0, count: points.count)
        for p in owner { held[Int(p)] += 1 }
        var tree = Dissection(points: points, neighbors: neighbors)
        if count > 0 { tree.cut((0..<Int32(points.count)).filter { held[Int($0)] > 0 }) }
        var firstOf = [Int32](repeating: 0, count: points.count), next = 0
        for node in tree.nodes {
            var front = Front()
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
        levels = tree.levels
        factor(entries, threads: threads)
    }

    private struct Dissection {
        struct Node { var own: [Int32], children: [Int] }
        let points: [D3]
        let neighbors: (start: [Int32], column: [Int32])
        var nodes: [Node] = [], levels: [[Int]] = []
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
                nodes.append(Node(own: own, children: children))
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

    // MARK: Factorization

    private mutating func factor(_ entries: QuadEntries, threads: Int) {
        // Entries by column of elimination.
        let total = count + tail
        var start = [Int32](repeating: 0, count: total + 1)
        var rows = [Int32](repeating: 0, count: entries.row.count), columns = rows
        for k in entries.row.indices {
            let i = place[Int(entries.row[k])], j = place[Int(entries.column[k])]
            (rows[k], columns[k]) = (max(i, j), min(i, j))
            start[Int(columns[k]) + 1] += 1
        }
        for i in 0..<total { start[i + 1] += start[i] }
        var fill = start, order = rows
        for k in rows.indices {
            order[Int(fill[Int(columns[k])])] = Int32(k)
            fill[Int(columns[k])] += 1
        }
        let begin = start, slots = order, row = rows, value = entries.value
        var updates = [[Double]](repeating: [], count: fronts.count)
        for level in levels.reversed() {
            let known = fronts, pieces = updates
            let wide = level.count == 1
            let done = formParallelMap(level.count, threads: wide ? 1 : threads) { job -> (Front, [Double]) in
                var front = known[level[job]]
                let first = front.first, last = front.first + front.own
                var touched: [Int32] = []
                for j in first..<last {
                    for s in Int(begin[j])..<Int(begin[j + 1]) where Int(row[Int(slots[s])]) >= last { touched.append(row[Int(slots[s])]) }
                }
                for c in front.children { touched.append(contentsOf: known[c].boundary.filter { Int($0) >= last }) }
                touched.sort()
                front.boundary.reserveCapacity(touched.count)
                for x in touched where front.boundary.last != x { front.boundary.append(x) }
                let size = front.own + front.boundary.count
                var matrix = [Double](repeating: 0, count: size * size)
                func local(_ x: Int32, _ hint: inout Int) -> Int {
                    if Int(x) < last { return Int(x) - first }
                    while front.boundary[hint] != x { hint += 1 }
                    return front.own + hint
                }
                for j in first..<last {
                    for s in Int(begin[j])..<Int(begin[j + 1]) {
                        let k = Int(slots[s])
                        var low = 0, high = front.boundary.count
                        let i: Int
                        if Int(row[k]) < last { i = Int(row[k]) - first } else {
                            while low < high {
                                let middle = (low + high) / 2
                                if front.boundary[middle] < row[k] { low = middle + 1 } else { high = middle }
                            }
                            i = front.own + low
                        }
                        matrix[(j - first) * size + i] += value[k]
                    }
                }
                for c in front.children {
                    let from = known[c].boundary, n = from.count
                    var hint = 0
                    let map = from.map { local($0, &hint) }
                    pieces[c].withUnsafeBufferPointer { source in
                        matrix.withUnsafeMutableBufferPointer { m in
                            for q in 0..<n {
                                let column = map[q] * size
                                for p in q..<n { m[column + map[p]] += source[q * n + p] }
                            }
                        }
                    }
                }
                let update = QuadDense.eliminate(&matrix, size: size, pivots: front.own, threads: wide ? threads : 1)
                front.factor = Array(matrix[0..<size * front.own])
                return (front, update)
            }
            for (job, index) in level.enumerated() {
                fronts[index] = done[job].0
                updates[index] = done[job].1
                for c in fronts[index].children { updates[c] = [] }
            }
        }
        guard tail > 0 else { return }
        reduced = [Double](repeating: 0, count: tail * tail)
        for j in 0..<tail {
            for s in Int(begin[count + j])..<Int(begin[count + j + 1]) { reduced[j * tail + Int(row[Int(slots[s])]) - count] += value[Int(slots[s])] }
        }
        if let root = fronts.last, count > 0 {
            let n = root.boundary.count, piece = updates[fronts.count - 1]
            for q in 0..<n {
                for p in q..<n { reduced[(Int(root.boundary[q]) - count) * tail + Int(root.boundary[p]) - count] += piece[q * n + p] }
            }
        }
    }

    // MARK: Solving

    /// Carry a right side over all unknowns through the elimination. The
    /// last `tail` values become the right side of the reduced system.
    func forward(_ right: [Double]) -> [Double] {
        var x = [Double](repeating: 0, count: count + tail)
        for i in x.indices { x[Int(place[i])] = right[i] }
        x.withUnsafeMutableBufferPointer { x in
            for front in fronts {
                let size = front.own + front.boundary.count
                front.factor.withUnsafeBufferPointer { l in
                    for j in 0..<front.own {
                        let d = l[j * size + j]
                        let y = d > 0 ? x[front.first + j] / d : 0
                        x[front.first + j] = y
                        guard y != 0 else { continue }
                        for i in (j + 1)..<max(j + 1, front.own) { x[front.first + i] -= l[j * size + i] * y }
                        for i in front.boundary.indices { x[Int(front.boundary[i])] -= l[j * size + front.own + i] * y }
                    }
                }
            }
        }
        return x
    }

    /// Finish a solve begun by `forward`, with the trailing unknowns set to `values`.
    func backward(_ carried: [Double], tail values: [Double] = []) -> [Double] {
        var x = carried
        for i in 0..<tail { x[count + i] = values[i] }
        x.withUnsafeMutableBufferPointer { x in
            for front in fronts.reversed() {
                let size = front.own + front.boundary.count
                front.factor.withUnsafeBufferPointer { l in
                    for j in stride(from: front.own - 1, through: 0, by: -1) {
                        var sum = x[front.first + j]
                        for i in (j + 1)..<max(j + 1, front.own) { sum -= l[j * size + i] * x[front.first + i] }
                        for i in front.boundary.indices { sum -= l[j * size + front.own + i] * x[Int(front.boundary[i])] }
                        let d = l[j * size + j]
                        x[front.first + j] = d > 0 ? sum / d : 0
                    }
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
                let width = 64, jobs = (size - end + width - 1) / width, from = start
                let body: @Sendable (Int) -> Void = { job in
                    for j in (end + job * width)..<min(size, end + (job + 1) * width) { subtract(base, size, j, from, end) }
                }
                if threads > 1 && jobs > 4 { _ = formParallelMap(jobs, threads: threads, body) } else { for job in 0..<jobs { body(job) } }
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
