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

        init(active: [Int32], points: [D3], neighbors: (start: [Int32], column: [Int32]), threads: Int = 1) {
            pointCount = points.count
            guard !active.isEmpty else { nodes = []; levels = []; return }
            if threads > 1 && active.count >= 8192 {
                // Split the top 3 levels flat (no nested concurrentPerform) into up to 8 independent
                // subtrees, run each subtree's serial dissection in parallel, then stitch nodes in
                // exact post-order so the resulting ordering matches serial execution bit for bit.
                struct Split { var wall: [Int32]; var left: [Int32]; var right: [Int32] }
                let maxDepth = (active.count >= 16384 && threads >= 8) ? 4 : 3
                var walls = [[Int32]](repeating: [], count: 1 << maxDepth) // 1-indexed binary heap for depths 0..<maxDepth
                var frontier: [(slot: Int, list: [Int32])] = [(1, active)]
                var leaves: [(slot: Int, depth: Int, list: [Int32])] = []
                for depth in 0..<maxDepth {
                    guard !frontier.isEmpty else { break }
                    let cur = frontier
                    let splits = formParallelMap(cur.count, threads: min(threads, cur.count)) { i -> Split? in
                        let list = cur[i].list
                        guard list.count > 40 else { return nil }
                        var side = [Int32](repeating: 0, count: points.count)
                        var stamp: Int32 = 0
                        let (wall, first, second) = Dissection.partition(list, points: points, neighbors: neighbors, side: &side, stamp: &stamp)
                        return Split(wall: wall, left: first, right: second)
                    }
                    frontier.removeAll(keepingCapacity: true)
                    for (i, item) in cur.enumerated() {
                        if let sp = splits[i] {
                            walls[item.slot] = sp.wall
                            if !sp.left.isEmpty { frontier.append((item.slot * 2, sp.left)) }
                            if !sp.right.isEmpty { frontier.append((item.slot * 2 + 1, sp.right)) }
                        } else {
                            leaves.append((item.slot, depth, item.list))
                        }
                    }
                }
                for item in frontier { leaves.append((item.slot, maxDepth, item.list)) }
                let allLeaves = leaves
                let leafTrees = formParallelMap(allLeaves.count, threads: min(threads, allLeaves.count)) { i -> ([Node], [Int]) in
                    var tree = Dissection(points: points, neighbors: neighbors)
                    tree.cut(allLeaves[i].list, depth: allLeaves[i].depth)
                    var depths = [Int](repeating: 0, count: tree.nodes.count)
                    for (d, idxs) in tree.levels.enumerated() {
                        for idx in idxs { depths[idx] = d }
                    }
                    return (tree.nodes, depths)
                }
                var leafBySlot = [Int: Int]()
                for (i, lf) in leaves.enumerated() { leafBySlot[lf.slot] = i }
                var outNodes: [Node] = []
                var outLevels: [[Int]] = []
                func appendNode(_ node: Node, depth: Int) -> Int {
                    while outLevels.count <= depth { outLevels.append([]) }
                    let id = outNodes.count
                    outNodes.append(node)
                    outLevels[depth].append(id)
                    return id
                }
                func emit(slot: Int, depth: Int) -> Int? {
                    if let li = leafBySlot[slot] {
                        let (sn, sd) = leafTrees[li]
                        guard !sn.isEmpty else { return nil }
                        let off = outNodes.count
                        for k in sn.indices {
                            var nd = sn[k]
                            for ci in nd.children.indices { nd.children[ci] += off }
                            _ = appendNode(nd, depth: sd[k])
                        }
                        return outNodes.count - 1
                    }
                    guard depth < maxDepth else { return nil }
                    let w = walls[slot]
                    var children: [Int] = []
                    if let lc = emit(slot: slot * 2, depth: depth + 1) { children.append(lc) }
                    if let rc = emit(slot: slot * 2 + 1, depth: depth + 1) { children.append(rc) }
                    return appendNode(Node(own: w, children: children), depth: depth)
                }
                _ = emit(slot: 1, depth: 0)
                nodes = outNodes
                levels = outLevels
                return
            }
            var tree = Dissection(points: points, neighbors: neighbors)
            tree.cut(active)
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

    struct Front: Sendable {
        var first = 0, own = 0
        var boundary: [Int32] = []
        /// Column-major lower trapezoid: `own` columns of `own + boundary` rows.
        var factor: [Double] = []
    }

    /// Reusable buffers for repeated `solve` calls against factors of comparable size.
    struct SolveWorkspace {
        var x: [Double] = []
        var local: [Double] = []
        init() {}
    }

    private let count: Int, tail: Int
    private let maxBoundary: Int
    private let maxLevelBoundary: Int
    private let threads: Int
    private let levels: [[Int]]
    private let levelOffsets: [[Int]]
    private let levelOwn: [Int]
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
        let ordering = Ordering(active: active, points: points, neighbors: neighbors, threads: threads)
        let symbolic = Symbolic(owner: owner, ordering: ordering, entries: entries, tail: tail, threads: threads)
        self.init(symbolic: symbolic, values: entries.value, threads: threads)
    }

    /// Factor a system sharing a previously computed `Symbolic` structure.
    init(symbolic: Symbolic, values: [Double], threads: Int) {
        count = symbolic.count
        tail = symbolic.tail
        place = symbolic.place
        maxBoundary = symbolic.maxBoundary
        self.threads = max(1, threads)
        self.levels = symbolic.levels
        var maxLev = 0
        var levOffsets: [[Int]] = [], levOwn: [Int] = []
        levOffsets.reserveCapacity(symbolic.levels.count)
        levOwn.reserveCapacity(symbolic.levels.count)
        for level in symbolic.levels {
            var offsets = [Int](repeating: 0, count: level.count)
            var sum = 0, own = 0
            for (j, index) in level.enumerated() {
                offsets[j] = sum
                sum += symbolic.fronts[index].boundary.count
                own += symbolic.fronts[index].own
            }
            levOffsets.append(offsets)
            levOwn.append(own)
            if sum > maxLev { maxLev = sum }
        }
        maxLevelBoundary = maxLev
        levelOffsets = levOffsets
        levelOwn = levOwn
        fronts = [Front](repeating: Front(), count: symbolic.fronts.count)
        var updates = [[Double]](repeating: [], count: symbolic.fronts.count)
        let shapes = symbolic.fronts
        var sharedMatrix: [Double] = []
        @Sendable func factorFront(_ shape: Symbolic.FrontShape, _ pieces: [[Double]], _ values: [Double],
                                   _ frontThreads: Int, matrix: inout [Double]) -> (Front, [Double]) {
            let size = shape.own + shape.boundary.count, needed = size * size
            if matrix.count < needed {
                matrix = [Double](repeating: 0, count: needed)
            } else {
                matrix.withUnsafeMutableBufferPointer { m in
                    guard let base = m.baseAddress else { return }
                    if frontThreads > 1 && size >= 512 {
                        nonisolated(unsafe) let mp = base
                        let pairs = (size + 1) / 2
                        quadParallelFor(pairs, threads: frontThreads) { p in
                            (mp + p * size + p).update(repeating: 0, count: size - p)
                            let other = size - 1 - p
                            if other != p { (mp + other * size + other).update(repeating: 0, count: size - other) }
                        }
                    } else {
                        for j in 0..<size { (base + j * size + j).update(repeating: 0, count: size - j) }
                    }
                }
            }
            matrix.withUnsafeMutableBufferPointer { m in
                for idx in shape.entryIndex.indices {
                    m[Int(shape.entryOffset[idx])] += values[Int(shape.entryIndex[idx])]
                }
                for (ci, c) in shape.children.enumerated() {
                    let map = shape.childMaps[ci], n = map.count
                    pieces[c].withUnsafeBufferPointer { source in
                        if frontThreads > 1 && n >= 256 {
                            nonisolated(unsafe) let mp = m.baseAddress!, sp = source.baseAddress!
                            let pairs = (n + 1) / 2
                            quadParallelFor(pairs, threads: frontThreads) { p in
                                let col0 = map[p] * size, sq0 = p * n
                                for r in p..<n { mp[col0 + map[r]] += sp[sq0 + r] }
                                let other = n - 1 - p
                                if other != p {
                                    let col1 = map[other] * size, sq1 = other * n
                                    for r in other..<n { mp[col1 + map[r]] += sp[sq1 + r] }
                                }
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
        var workerMatrices = [[Double]](repeating: [], count: self.threads)
        for level in symbolic.levels.reversed() {
            guard !level.isEmpty else { continue }
            let pieces = updates
            // On the top levels a handful of huge fronts exist: keep all threads busy inside each front.
            let maxSize = level.reduce(0) { max($0, shapes[$1].own + shapes[$1].boundary.count) }
            let innerParallel = level.count == 1 || (threads > 1 && level.count <= 4 && maxSize >= 256)
            if innerParallel {
                for index in level {
                    let (f, u) = factorFront(shapes[index], pieces, values, threads, matrix: &sharedMatrix)
                    fronts[index] = f
                    updates[index] = u
                }
            } else {
                let jobCount = level.count
                let done = [(Front, [Double])](unsafeUninitializedCapacity: jobCount) { buf, initialized in
                    nonisolated(unsafe) let dst = buf.baseAddress!
                    #if canImport(Dispatch)
                    let workers = max(1, min(self.threads, jobCount))
                    if workers > 1 {
                        workerMatrices.withUnsafeMutableBufferPointer { wmBuf in
                            nonisolated(unsafe) let wm = wmBuf.baseAddress!
                            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                                // Stride by worker so large and small fronts spread evenly without a shared lock.
                                var job = worker
                                while job < jobCount {
                                    let index = level[job]
                                    dst.advanced(by: job).initialize(to: factorFront(shapes[index], pieces, values, 1, matrix: &wm[worker]))
                                    job += workers
                                }
                            }
                        }
                    } else {
                        for job in 0..<jobCount {
                            dst.advanced(by: job).initialize(to: factorFront(shapes[level[job]], pieces, values, 1, matrix: &workerMatrices[0]))
                        }
                    }
                    #else
                    for job in 0..<jobCount {
                        dst.advanced(by: job).initialize(to: factorFront(shapes[level[job]], pieces, values, 1, matrix: &workerMatrices[0]))
                    }
                    #endif
                    initialized = jobCount
                }
                for (job, index) in level.enumerated() {
                    fronts[index] = done[job].0
                    updates[index] = done[job].1
                }
            }
            for index in level {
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

        static func partition(
            _ list: [Int32], points: [D3], neighbors: (start: [Int32], column: [Int32]),
            side: inout [Int32], stamp: inout Int32
        ) -> (wall: [Int32], first: [Int32], second: [Int32]) {
            var low = D3(repeating: .infinity), high = -low
            for p in list {
                low = pointwiseMin(low, points[Int(p)])
                high = pointwiseMax(high, points[Int(p)])
            }
            let span = high - low, maxSpan = max(span.x, span.y, span.z), tol = maxSpan * 1e-5
            let axis = span.x >= maxSpan - tol ? 0 : span.y >= maxSpan - tol ? 1 : 2
            let keyed = list.map { (points[Int($0)][axis], $0) }.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
            let half = keyed.count / 2
            stamp += 2
            let left = stamp, right = stamp + 1
            for i in 0..<half { side[Int(keyed[i].1)] = left }
            for i in half..<keyed.count { side[Int(keyed[i].1)] = right }
            var a: [Int32] = [], b: [Int32] = []
            let nStart = neighbors.start, nCol = neighbors.column
            for i in 0..<half {
                let p = keyed[i].1, s = Int(nStart[Int(p)]), e = Int(nStart[Int(p) + 1])
                for q in s..<e where side[Int(nCol[q])] == right { a.append(p); break }
            }
            for i in half..<keyed.count {
                let p = keyed[i].1, s = Int(nStart[Int(p)]), e = Int(nStart[Int(p) + 1])
                for q in s..<e where side[Int(nCol[q])] == left { b.append(p); break }
            }
            let wall = a.count <= b.count ? a : b
            for p in wall { side[Int(p)] = 0 }
            var first: [Int32] = [], second: [Int32] = []
            first.reserveCapacity(half)
            second.reserveCapacity(keyed.count - half)
            for i in 0..<half { let p = keyed[i].1; if side[Int(p)] == left { first.append(p) } }
            for i in half..<keyed.count { let p = keyed[i].1; if side[Int(p)] == right { second.append(p) } }
            return (wall, first, second)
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
            let (wall, first, second) = Self.partition(list, points: points, neighbors: neighbors, side: &side, stamp: &stamp)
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

    private func forwardInPlace(_ x: inout [Double], local: inout [Double]) {
        let useParallel = threads > 1
        let neededLocal = max(1, useParallel ? max(maxBoundary, maxLevelBoundary) : maxBoundary)
        if local.count < neededLocal { local = [Double](repeating: 0, count: neededLocal) }
        let fronts = self.fronts, threads = self.threads
        x.withUnsafeMutableBufferPointer { xBuf in
            local.withUnsafeMutableBufferPointer { loc in
                nonisolated(unsafe) let xp = xBuf.baseAddress!
                nonisolated(unsafe) let lp = loc.baseAddress!
                for li in stride(from: levels.count - 1, through: 0, by: -1) {
                    let level = levels[li]
                    if useParallel && level.count >= 4 && levelOwn[li] >= 1024 {
                        let offs = levelOffsets[li]
                        quadParallelFor(level.count, threads: threads) { j in
                            let front = fronts[level[j]]
                            if front.own > 0 { Self.forwardFront(front, xp, lp + offs[j]) }
                        }
                        // Scatter boundary contributions in deterministic front order.
                        for (j, idx) in level.enumerated() {
                            let front = fronts[idx]
                            guard front.own > 0, !front.boundary.isEmpty else { continue }
                            let src = lp + offs[j]
                            front.boundary.withUnsafeBufferPointer { bnd in
                                for b in 0..<bnd.count { xp[Int(bnd[b])] += src[b] }
                            }
                        }
                        continue
                    }
                    for idx in level {
                        let front = fronts[idx]
                        guard front.own > 0 else { continue }
                        Self.forwardFront(front, xp, lp)
                        if !front.boundary.isEmpty {
                            front.boundary.withUnsafeBufferPointer { bnd in
                                for b in 0..<bnd.count { xp[Int(bnd[b])] += lp[b] }
                            }
                        }
                    }
                }
            }
        }
    }

    private func backwardInPlace(_ x: inout [Double], local: inout [Double]) {
        let useParallel = threads > 1
        let neededLocal = max(1, useParallel ? max(maxBoundary, maxLevelBoundary) : maxBoundary)
        if local.count < neededLocal { local = [Double](repeating: 0, count: neededLocal) }
        let fronts = self.fronts, threads = self.threads
        x.withUnsafeMutableBufferPointer { xBuf in
            local.withUnsafeMutableBufferPointer { loc in
                nonisolated(unsafe) let xp = xBuf.baseAddress!
                nonisolated(unsafe) let lp = loc.baseAddress!
                for li in levels.indices {
                    let level = levels[li]
                    if useParallel && level.count >= 4 && levelOwn[li] >= 1024 {
                        let offs = levelOffsets[li]
                        quadParallelFor(level.count, threads: threads) { j in
                            let front = fronts[level[j]]
                            if front.own > 0 { Self.backwardFront(front, xp, lp + offs[j]) }
                        }
                        continue
                    }
                    for idx in level.reversed() {
                        let front = fronts[idx]
                        if front.own > 0 { Self.backwardFront(front, xp, lp) }
                    }
                }
            }
        }
    }

    /// Carry a right side over all unknowns through the elimination. The
    /// last `tail` values become the right side of the reduced system.
    func forward(_ right: [Double]) -> [Double] {
        guard count + tail > 0 else { return [] }
        var x = [Double](repeating: 0, count: count + tail)
        for i in x.indices { x[Int(place[i])] = right[i] }
        var local: [Double] = []
        forwardInPlace(&x, local: &local)
        return x
    }

    /// Finish a solve begun by `forward`, with the trailing unknowns set to `values`.
    func backward(_ carried: [Double], tail values: [Double] = []) -> [Double] {
        guard !carried.isEmpty else { return [] }
        var x = carried
        for i in 0..<tail { x[count + i] = values[i] }
        var local: [Double] = []
        backwardInPlace(&x, local: &local)
        return (0..<count + tail).map { x[Int(place[$0])] }
    }

    func solve(_ right: [Double]) -> [Double] {
        var workspace = SolveWorkspace()
        var out = [Double](repeating: 0, count: count + tail)
        solve(right, into: &out, workspace: &workspace)
        return out
    }

    /// Solve into caller-owned storage, reusing `workspace` across repeated right-hand sides.
    func solve(_ right: [Double], into out: inout [Double], workspace: inout SolveWorkspace) {
        let total = count + tail
        if out.count != total { out = [Double](repeating: 0, count: total) }
        guard total > 0 else { return }
        if workspace.x.count < total { workspace.x = [Double](repeating: 0, count: total) }
        for i in 0..<total { workspace.x[Int(place[i])] = right[i] }
        forwardInPlace(&workspace.x, local: &workspace.local)
        backwardInPlace(&workspace.x, local: &workspace.local)
        for i in 0..<total { out[i] = workspace.x[Int(place[i])] }
    }
}

/// Dense symmetric elimination on column-major lower triangles.
enum QuadDense {
    /// Cholesky on the first `pivots` columns of a `size` square matrix.
    /// Returns the updated remainder, packed as a square lower triangle.
    /// A pivot lost to rounding leaves a zero column: that unknown is free.
    static func eliminate(_ matrix: inout [Double], size: Int, pivots: Int, threads: Int) -> [Double] {
        let rest = size - pivots
        let scale = (0..<pivots).map { matrix[$0 * size + $0] }
        matrix.withUnsafeMutableBufferPointer { buffer in
            let m = buffer.baseAddress!
            let block = size >= 1024 ? 96 : 48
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
                let strips = remaining / 4
                if threads > 1 && remaining >= 192 {
                    let tailCols = end + strips * 4
                    let tasks = (strips + 1) / 2
                    quadParallelFor(tasks, threads: threads) { t in
                        subtract4(base, size, end + t * 4, from, end)
                        let other = strips - 1 - t
                        if other != t { subtract4(base, size, end + other * 4, from, end) }
                    }
                    for j in tailCols..<size { subtract(base, size, j, from, end) }
                } else {
                    for s in 0..<strips { subtract4(base, size, end + s * 4, from, end) }
                    for j in (end + strips * 4)..<size { subtract(base, size, j, from, end) }
                }
                start = end
            }
        }
        guard rest > 0 else { return [] }
        return [Double](unsafeUninitializedCapacity: rest * rest) { out, initialized in
            matrix.withUnsafeBufferPointer { src in
                guard let dst = out.baseAddress, let sp = src.baseAddress else { return }
                if threads > 1 && rest >= 256 {
                    nonisolated(unsafe) let d = dst, s = sp
                    let pairs = (rest + 1) / 2
                    quadParallelFor(pairs, threads: threads) { p in
                        let c0 = rest - p
                        UnsafeMutableRawPointer(d + p * rest + p).copyMemory(from: s + (pivots + p) * size + pivots + p, byteCount: c0 * 8)
                        let other = rest - 1 - p
                        if other != p {
                            let c1 = rest - other
                            UnsafeMutableRawPointer(d + other * rest + other).copyMemory(from: s + (pivots + other) * size + pivots + other, byteCount: c1 * 8)
                        }
                    }
                } else {
                    for j in 0..<rest {
                        UnsafeMutableRawPointer(dst + j * rest + j).copyMemory(from: sp + (pivots + j) * size + pivots + j, byteCount: (rest - j) * 8)
                    }
                }
            }
            initialized = rest * rest
        }
    }

    /// Four adjacent columns `j...j+3` minus columns `from..<to` times their entries in rows `j...j+3`,
    /// tiling rows by 256 so the four destination columns stay in L1 across all `k` while sharing panel loads.
    @inline(__always) private static func subtract4(_ m: UnsafeMutablePointer<Double>, _ size: Int, _ j: Int, _ from: Int, _ to: Int) {
        let mid = j + 3
        let c0 = m + j * size, c1 = c0 + size, c2 = c1 + size, c3 = c2 + size
        // Upper 3x3 lower-triangular corner of the 4-column block.
        for k in from..<to {
            let a = m + k * size, x0 = a[j], x1 = a[j + 1], x2 = a[j + 2]
            if x0 != 0 {
                c0[j] -= x0 * x0
                c0[j + 1] -= x1 * x0
                c0[j + 2] -= x2 * x0
            }
            if x1 != 0 {
                c1[j + 1] -= x1 * x1
                c1[j + 2] -= x2 * x1
            }
            if x2 != 0 { c2[j + 2] -= x2 * x2 }
        }
        var i0 = mid
        while i0 < size {
            let i1 = min(size, i0 + 256)
            var k = from
            while k + 3 < to {
                let a = m + k * size, b = a + size, c = b + size, d = c + size
                let ax0 = a[j], ax1 = a[j + 1], ax2 = a[j + 2], ax3 = a[j + 3]
                let bx0 = b[j], bx1 = b[j + 1], bx2 = b[j + 2], bx3 = b[j + 3]
                let cx0 = c[j], cx1 = c[j + 1], cx2 = c[j + 2], cx3 = c[j + 3]
                let dx0 = d[j], dx1 = d[j + 1], dx2 = d[j + 2], dx3 = d[j + 3]
                if ax0 != 0 || ax1 != 0 || ax2 != 0 || ax3 != 0
                    || bx0 != 0 || bx1 != 0 || bx2 != 0 || bx3 != 0
                    || cx0 != 0 || cx1 != 0 || cx2 != 0 || cx3 != 0
                    || dx0 != 0 || dx1 != 0 || dx2 != 0 || dx3 != 0 {
                    for i in i0..<i1 {
                        let ai = a[i], bi = b[i], ci = c[i], di = d[i]
                        c0[i] = c0[i] - ai * ax0 - bi * bx0 - ci * cx0 - di * dx0
                        c1[i] = c1[i] - ai * ax1 - bi * bx1 - ci * cx1 - di * dx1
                        c2[i] = c2[i] - ai * ax2 - bi * bx2 - ci * cx2 - di * dx2
                        c3[i] = c3[i] - ai * ax3 - bi * bx3 - ci * cx3 - di * dx3
                    }
                }
                k += 4
            }
            while k < to {
                let a = m + k * size, x0 = a[j], x1 = a[j + 1], x2 = a[j + 2], x3 = a[j + 3]
                if x0 != 0 || x1 != 0 || x2 != 0 || x3 != 0 {
                    for i in i0..<i1 {
                        let ai = a[i]
                        c0[i] -= ai * x0
                        c1[i] -= ai * x1
                        c2[i] -= ai * x2
                        c3[i] -= ai * x3
                    }
                }
                k += 1
            }
            i0 = i1
        }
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
