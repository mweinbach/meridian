import Foundation

typealias D2 = SIMD2<Double>

/// A symmetric positive definite system over the vertices of a triangle
/// mesh, with two unknowns per vertex. Entries are 2x2 blocks stored in
/// compressed rows that follow mesh adjacency, so assembly needs no hashing
/// and the solver is the same on every platform: conjugate gradients
/// preconditioned by one symmetric block Gauss-Seidel sweep.
struct MeshUnwrapSystem {
    let count: Int
    private(set) var start: [Int32]
    private(set) var column: [Int32]
    /// Row-major blocks: (uu, uv, vu, vv).
    private(set) var block: [SIMD4<Double>]
    private var diagonal: [Int32]
    /// Vertices held at a fixed value are left out of the system.
    var pinned: [Bool]
    var right: [D2]

    /// One row per vertex with a slot for itself and each neighbor.
    init(count: Int, triangles: [Int32]) {
        self.count = count
        var pairs: [UInt64] = []
        pairs.reserveCapacity(triangles.count * 2 + count)
        for i in 0..<count { pairs.append(UInt64(i) << 32 | UInt64(i)) }
        for t in stride(from: 0, to: triangles.count, by: 3) {
            for i in 0..<3 {
                let a = UInt64(triangles[t + i]), b = UInt64(triangles[t + (i + 1) % 3])
                pairs.append(a << 32 | b)
                pairs.append(b << 32 | a)
            }
        }
        pairs.sort()
        start = [Int32](repeating: 0, count: count + 1)
        column = []
        column.reserveCapacity(pairs.count / 2 + count)
        diagonal = [Int32](repeating: 0, count: count)
        var previous = UInt64.max
        for pair in pairs where pair != previous {
            previous = pair
            let row = Int(pair >> 32), other = Int32(truncatingIfNeeded: pair)
            if Int(other) == row { diagonal[row] = Int32(column.count) }
            column.append(other)
            start[row + 1] = Int32(column.count)
        }
        block = [SIMD4<Double>](repeating: .zero, count: column.count)
        pinned = [Bool](repeating: false, count: count)
        right = [D2](repeating: .zero, count: count)
    }

    mutating func clear() {
        for i in block.indices { block[i] = .zero }
        for i in right.indices { right[i] = .zero }
    }

    mutating func add(_ row: Int32, _ other: Int32, _ value: SIMD4<Double>) {
        var low = Int(start[Int(row)]), high = Int(start[Int(row) + 1]) - 1
        while low < high {
            let middle = (low + high) / 2
            if column[middle] < other { low = middle + 1 } else { high = middle }
        }
        block[low] += value
    }

    @inline(__always) private static func apply(_ m: SIMD4<Double>, _ v: D2) -> D2 {
        D2(m.x * v.x + m.y * v.y, m.z * v.x + m.w * v.y)
    }

    /// Solve the 2x2 diagonal block. A vanishing block belongs to an isolated vertex.
    @inline(__always) private func divide(_ row: Int, _ v: D2) -> D2 {
        let m = block[Int(diagonal[row])], determinant = m.x * m.w - m.y * m.z
        guard abs(determinant) > 1e-300 else { return .zero }
        return D2(m.w * v.x - m.y * v.y, m.x * v.y - m.z * v.x) / determinant
    }

    /// A x over the free vertices, with pinned ones read as zero.
    private func multiply(_ x: [D2], into result: inout [D2]) {
        for row in 0..<count {
            guard !pinned[row] else {
                result[row] = .zero
                continue
            }
            var sum = D2.zero
            for k in Int(start[row])..<Int(start[row + 1]) where !pinned[Int(column[k])] { sum += Self.apply(block[k], x[Int(column[k])]) }
            result[row] = sum
        }
    }

    private func precondition(_ r: [D2], into z: inout [D2]) {
        for row in 0..<count {
            guard !pinned[row] else {
                z[row] = .zero
                continue
            }
            var sum = r[row]
            for k in Int(start[row])..<Int(diagonal[row]) where !pinned[Int(column[k])] { sum -= Self.apply(block[k], z[Int(column[k])]) }
            z[row] = divide(row, sum)
        }
        for row in stride(from: count - 1, through: 0, by: -1) where !pinned[row] {
            var sum = D2.zero
            for k in Int(diagonal[row]) + 1..<Int(start[row + 1]) where !pinned[Int(column[k])] { sum += Self.apply(block[k], z[Int(column[k])]) }
            z[row] -= divide(row, sum)
        }
    }

    /// Move the pinned vertices' known values to the right-hand side and
    /// solve for the rest, starting from `x`. Returns the iterations used.
    @discardableResult
    func solve(_ x: inout [D2], tolerance: Double = 1e-9, maximumIterations: Int? = nil) -> Int {
        var b = right
        for row in 0..<count where !pinned[row] {
            for k in Int(start[row])..<Int(start[row + 1]) where pinned[Int(column[k])] { b[row] -= Self.apply(block[k], x[Int(column[k])]) }
        }
        var free = x
        for row in 0..<count where pinned[row] {
            free[row] = .zero
            b[row] = .zero
        }
        var r = b, product = b, z = b
        multiply(free, into: &product)
        var norm = 0.0
        for i in 0..<count {
            r[i] = b[i] - product[i]
            norm += (b[i] * b[i]).sum()
        }
        let limit = tolerance * tolerance * norm
        precondition(r, into: &z)
        var p = z, rz = 0.0, residual = 0.0
        for i in 0..<count {
            rz += (r[i] * z[i]).sum()
            residual += (r[i] * r[i]).sum()
        }
        var iterations = 0
        let most = maximumIterations ?? min(20_000, 10 * count + 100)
        while iterations < most && residual > limit && rz > 0 {
            multiply(p, into: &product)
            var curvature = 0.0
            for i in 0..<count { curvature += (p[i] * product[i]).sum() }
            guard curvature > 0 else { break }
            let step = rz / curvature
            residual = 0
            for i in 0..<count {
                free[i] += p[i] * step
                r[i] -= product[i] * step
                residual += (r[i] * r[i]).sum()
            }
            precondition(r, into: &z)
            var next = 0.0
            for i in 0..<count { next += (r[i] * z[i]).sum() }
            let ratio = next / rz
            rz = next
            for i in 0..<count { p[i] = z[i] + p[i] * ratio }
            iterations += 1
        }
        for row in 0..<count where !pinned[row] { x[row] = free[row] }
        return iterations
    }
}

/// Binary min-heap of (cost, face, owner), ordered totally so region growth
/// never depends on insertion order.
struct MeshUnwrapHeap {
    struct Entry {
        var cost: Double
        var face, owner: Int32
        @inline(__always) func precedes(_ o: Entry) -> Bool {
            cost != o.cost ? cost < o.cost : face != o.face ? face < o.face : owner < o.owner
        }
    }

    private var entries: [Entry] = []

    mutating func push(_ cost: Double, _ face: Int32, _ owner: Int32) {
        entries.append(Entry(cost: cost, face: face, owner: owner))
        var i = entries.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            guard entries[i].precedes(entries[parent]) else { break }
            entries.swapAt(i, parent)
            i = parent
        }
    }

    mutating func pop() -> Entry? {
        guard let first = entries.first else { return nil }
        let last = entries.removeLast()
        if !entries.isEmpty {
            entries[0] = last
            var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1
                var least = i
                if l < entries.count && entries[l].precedes(entries[least]) { least = l }
                if r < entries.count && entries[r].precedes(entries[least]) { least = r }
                guard least != i else { break }
                entries.swapAt(i, least)
                i = least
            }
        }
        return first
    }
}
