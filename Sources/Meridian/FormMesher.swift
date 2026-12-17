import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Hands out job numbers to worker threads, one at a time.
private final class FormCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0
    func take(_ count: Int) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard next < count else { return nil }
        next += 1
        return next - 1
    }
}

/// Run `count` jobs on up to `threads` threads and return their results in
/// job order. Each job depends only on its number, so the answer is the same
/// for any thread count.
func formParallelMap<T>(_ count: Int, threads: Int, _ job: @Sendable (Int) -> T) -> [T] {
    [T](unsafeUninitializedCapacity: count) { buffer, initialized in
        nonisolated(unsafe) let base = buffer.baseAddress
        let counter = FormCounter()
        @Sendable func work(_: Int) {
            while let i = counter.take(count) { base!.advanced(by: i).initialize(to: job(i)) }
        }
        #if canImport(Dispatch)
        let workers = max(1, min(threads, count))
        if workers > 1 { DispatchQueue.concurrentPerform(iterations: workers, execute: work) } else { work(0) }
        #else
        work(0)
        #endif
        initialized = count
    }
}

/// The lattice a form is sampled on: cubic cells of one size, grouped into
/// blocks of 16 cells a side that are meshed independently.
struct FormGrid: Sendable {
    static let block = 16
    static let side = block + 1

    let origin: V3
    let cell: Float
    /// Blocks along each axis.
    let blocks: SIMD3<Int32>

    var cells: SIMD3<Int32> { blocks &* Int32(FormGrid.block) }

    /// Cells to spare below the box when cells will be halved. The usual two and a half put the sides
    /// of the box, where a plate or a wall most often has a face, halfway through a cell, and so exactly
    /// on the walls of every halved cell, where no cell sees both faces of a square edge and it comes out
    /// bevelled. A thirty-second more puts them inside the cells of every level: a sixteenth of the way
    /// through a cell halved once, and halfway through one halved four times.
    static let spareForHalving: Float = 2.5 + 1.0 / 32

    /// Fit a grid around a box with at least two cells to spare on every side.
    /// `shift` sets it that many cells lower on each axis; tests use it to try a form at every place on the grid.
    init?(around box: FormBounds, cell: Float, spare: Float = 2.5, shift: V3 = .zero) {
        guard box.isFinite, cell > 0 else { return nil }
        let low = box.low - (V3(repeating: spare) + shift) * cell
        let count = ((box.high - low) / cell + V3(repeating: 2.5)).rounded(.up) / Float(FormGrid.block)
        let blocks = count.rounded(.up)
        guard blocks.x >= 1, blocks.y >= 1, blocks.z >= 1, max(blocks.x, blocks.y, blocks.z) <= 1024 else { return nil }
        origin = low
        self.cell = cell
        self.blocks = SIMD3(Int32(blocks.x), Int32(blocks.y), Int32(blocks.z))
    }

    /// The same grid cut `level` times finer: each cell halved that many times.
    /// Its lattice points include every point of this one, at the same places bit for bit.
    func refined(_ level: Int) -> FormGrid {
        FormGrid(origin: origin, cell: cell / Float(1 << level), blocks: blocks &* Int32(1 << level))
    }

    private init(origin: V3, cell: Float, blocks: SIMD3<Int32>) {
        self.origin = origin
        self.cell = cell
        self.blocks = blocks
    }

    @inline(__always) func point(_ i: Int32, _ j: Int32, _ k: Int32) -> V3 {
        origin + V3(Float(i), Float(j), Float(k)) * cell
    }

    @inline(__always) func index(_ block: SIMD3<Int32>) -> Int32 {
        block.x + blocks.x * (block.y + blocks.y * block.z)
    }

    func contains(_ block: SIMD3<Int32>) -> Bool {
        block.x >= 0 && block.y >= 0 && block.z >= 0 && block.x < blocks.x && block.y < blocks.y && block.z < blocks.z
    }

    /// The box covering `size` blocks from `block`, grown by `margin` metres.
    func box(_ block: SIMD3<Int32>, size: Int32, margin: Float) -> FormBounds {
        let low = block &* Int32(FormGrid.block), high = (block &+ size) &* Int32(FormGrid.block)
        return FormBounds(low: point(low.x, low.y, low.z), high: point(high.x, high.y, high.z)).expanded(by: margin)
    }
}

/// The cube tables dual contouring needs. Corner `x | y << 1 | z << 2`; edge
/// `axis * 4 + u + 2 * v` runs along `axis` at offsets `u`, `v` on the next
/// two axes in cyclic order; face `axis * 2 + side`.
enum FormCube {
    static let edgeCorners: [(Int, Int)] = (0..<12).map { e in
        let a = e / 4, b = (a + 1) % 3, c = (a + 2) % 3
        let low = (e & 1) << b | (e >> 1 & 1) << c
        return (low, low | 1 << a)
    }

    /// Each face's four corners in order round it; its edge `i` joins corner `i` to the next.
    static let faceCorners: [[Int]] = (0..<6).map { f in
        let n = f / 2, b = (n + 1) % 3, c = (n + 2) % 3, base = (f & 1) << n
        return [base, base | 1 << b, base | 1 << b | 1 << c, base | 1 << c]
    }

    static let faceEdges: [[Int]] = faceCorners.map { corners in
        (0..<4).map { i in
            let a = corners[i], b = corners[(i + 1) % 4]
            return edgeCorners.firstIndex { ($0.0 == a && $0.1 == b) || ($0.0 == b && $0.1 == a) }!
        }
    }

    /// Group a cell's sign-changing edges into the separate sheets of surface
    /// that cross it. `mask` has a bit per inside corner. A face whose corners
    /// alternate is ambiguous: by default the inside corners stay joined
    /// across it, and a bit in `flips` joins the outside ones instead.
    /// Returns two bits of sheet number per edge, the sheet count, and the
    /// ambiguous faces whose four edges all landed in one sheet.
    static func sheets(mask: Int, flips: Int) -> (packed: UInt32, count: Int, joined: Int) {
        var parent = Array(0..<12)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { i = parent[i] }; return i }
        func inside(_ corner: Int) -> Bool { mask >> corner & 1 == 1 }
        var crossing = [Bool](repeating: false, count: 12), ambiguous: [Int] = []
        for e in 0..<12 { crossing[e] = inside(edgeCorners[e].0) != inside(edgeCorners[e].1) }
        for f in 0..<6 {
            let edges = faceEdges[f], corners = faceCorners[f]
            let cut = (0..<4).filter { crossing[edges[$0]] }
            if cut.count == 2 { parent[root(edges[cut[0]])] = root(edges[cut[1]]) }
            guard cut.count == 4 else { continue }
            ambiguous.append(f)
            let aroundOutside = flips >> f & 1 == 0
            for k in 0..<4 where inside(corners[k]) != aroundOutside {
                parent[root(edges[(k + 3) % 4])] = root(edges[k])
            }
        }
        var packed: UInt32 = 0, roots: [Int] = []
        for e in 0..<12 where crossing[e] {
            let r = root(e)
            if !roots.contains(r) { roots.append(r) }
            packed |= UInt32(roots.firstIndex(of: r)!) << UInt32(2 * e)
        }
        var joined = 0
        for f in ambiguous where Set(faceEdges[f].map(root)).count == 1 { joined |= 1 << f }
        return (packed, roots.count, joined)
    }

    /// `sheets` for every corner mask with no faces flipped.
    static let plain: [(packed: UInt32, count: Int, joined: Int)] = (0..<256).map { sheets(mask: $0, flips: 0) }
    /// Bit per edge that crosses the surface, for every corner mask.
    static let crossings: [UInt16] = (0..<256).map { mask in
        var bits: UInt16 = 0
        for e in 0..<12 {
            let (a, b) = edgeCorners[e]
            if (mask >> a) & 1 != (mask >> b) & 1 { bits |= 1 << UInt16(e) }
        }
        return bits
    }
}

/// One block's share of the surface, built without looking at any other block.
struct FormBlock: @unchecked Sendable {
    let index: Int32
    let origin: SIMD3<Int32>
    /// How many times finer than the grid this block is cut, and its place among blocks of that level.
    var level = 0
    var place = SIMD3<Int32>.zero
    /// The field with everything too far from this block removed.
    let field: FormField
    /// Local index of each cell the surface crosses, ascending.
    var cells: [UInt16] = []
    /// First vertex of each such cell, counted within the block.
    var first: [UInt32] = []
    /// Two bits per cube edge: which of the cell's vertices that edge's quad uses.
    var sheets: [UInt32] = []
    var positions: [V3] = []
    var normals: [V3] = []
    /// Sign-changing edges that start in this block: corner << 3 | axis << 1 | lower end inside.
    var edges: [UInt16] = []
    /// Cells beside finer blocks, ascending, whose `sheets` entry is `FormBlock.seam`.
    var seams: [FormSeam] = []
    /// Thin places found while meshing.
    var findings: [FormThinFinding] = []
    /// Two sheets of surface run through one cell of this block and a finer block lies beside it.
    var crowded = false
    /// Two strips of surface may run between the same two vertices somewhere in this block.
    var pinched = false

    /// In `sheets`, marks a cell described by an entry of `seams` instead.
    static let seam = UInt32.max

    /// The seam cell at a local index.
    func seam(of cell: UInt16) -> FormSeam? {
        var low = 0, high = seams.count
        while low < high {
            let mid = (low + high) / 2
            if seams[mid].cell < cell { low = mid + 1 } else { high = mid }
        }
        return low < seams.count && seams[low].cell == cell ? seams[low] : nil
    }

    /// Where a local cell index sits in `cells`, or nil when the surface misses it.
    func slot(of cell: UInt16) -> Int? {
        var low = 0, high = cells.count
        while low < high {
            let mid = (low + high) / 2
            if cells[mid] < cell { low = mid + 1 } else { high = mid }
        }
        return low < cells.count && cells[low] == cell ? low : nil
    }
}
