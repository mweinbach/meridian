import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Fixed-size pages of plain values, shared between copies until written.
/// A copy of the whole store costs one reference per page, so a saved state
/// holds only the pages that a later edit replaced.
struct SculptPages<Element: BitwiseCopyable & Sendable>: @unchecked Sendable {
    static var shift: Int { 8 }
    static var size: Int { 256 }

    /// Written only while one store owns it.
    final class Page: @unchecked Sendable {
        let base: UnsafeMutablePointer<Element>
        init(_ value: Element) {
            base = .allocate(capacity: SculptPages.size)
            base.initialize(repeating: value, count: SculptPages.size)
        }
        init(copying other: Page) {
            base = .allocate(capacity: SculptPages.size)
            base.initialize(from: other.base, count: SculptPages.size)
        }
        deinit { base.deallocate() }
    }

    private(set) var count: Int
    private(set) var pages: [Page]
    /// The address of every page, so hot loops read elements without touching a reference count.
    private(set) var table: [UnsafeMutablePointer<Element>]

    init(count: Int, repeating value: Element) {
        self.count = count
        pages = (0..<Self.pageCount(count)).map { _ in Page(value) }
        table = pages.map(\.base)
    }

    /// Filled with one shared page until an entry is written, for sparse layers.
    init(count: Int, shared page: Page) {
        self.count = count
        let total = Self.pageCount(count)
        pages = [Page](repeating: page, count: total)
        table = [UnsafeMutablePointer<Element>](repeating: page.base, count: total)
    }

    /// Filled in parallel from the index of each element. Slots past `count` keep `padding`.
    init(count: Int, padding: Element, _ value: @Sendable (Int) -> Element) {
        self.init(count: count, repeating: padding)
        nonisolated(unsafe) let table = table
        sculptParallel(table.count, grain: 16) { p in
            for i in (p << Self.shift)..<min(count, (p + 1) << Self.shift) { table[p][i & 255] = value(i) }
        }
    }

    static func pageCount(_ count: Int) -> Int { (count + size - 1) >> shift }

    subscript(i: Int) -> Element {
        get { table[i >> Self.shift][i & 255] }
        set {
            own(i >> Self.shift)
            table[i >> Self.shift][i & 255] = newValue
        }
    }

    /// The elements page `p` holds.
    func range(_ p: Int) -> Range<Int> { (p << Self.shift)..<min(count, (p + 1) << Self.shift) }

    /// Make page `p` this store's alone, copying it when another store shares it.
    mutating func own(_ p: Int) {
        guard !isKnownUniquelyReferenced(&pages[p]) else { return }
        pages[p] = Page(copying: pages[p])
        table[p] = pages[p].base
    }

    mutating func own(_ list: [Int]) { for p in list { own(p) } }

    mutating func replace(_ p: Int, with page: Page) {
        pages[p] = page
        table[p] = page.base
    }

    /// Append one element directly into the trailing page when space remains, otherwise allocate a new page.
    /// When `count & 255 != 0`, the caller must have already called `own(count >> Self.shift)`.
    @inline(__always) mutating func appendOwned(_ value: Element, padding: Element) -> Int {
        let index = count
        let slot = index & 255
        if slot != 0 {
            table[index >> Self.shift][slot] = value
            count = index + 1
            return index
        }
        let page = Page(padding)
        page.base[0] = value
        pages.append(page)
        table.append(page.base)
        count = index + 1
        return index
    }

    /// Grow or shrink to `newCount` elements, initializing any newly exposed slots to `value`.
    mutating func resize(to newCount: Int, repeating value: Element) {
        guard newCount != count else { return }
        let wanted = Self.pageCount(newCount)
        if newCount < count {
            if pages.count > wanted {
                pages.removeLast(pages.count - wanted)
                table.removeLast(table.count - wanted)
            }
            if wanted > 0 {
                let tail = newCount & 255
                if tail > 0 {
                    own(wanted - 1)
                    let base = table[wanted - 1]
                    for i in tail..<Self.size { base[i] = value }
                }
            }
        } else {
            let oldLast = pages.count - 1
            if oldLast >= 0 {
                let tail = count & 255
                if tail > 0 {
                    let end = oldLast == wanted - 1 ? ((newCount - 1) & 255) + 1 : Self.size
                    if end > tail {
                        own(oldLast)
                        let base = table[oldLast]
                        for i in tail..<end { base[i] = value }
                    }
                }
            }
            while pages.count < wanted {
                let page = Page(value)
                pages.append(page)
                table.append(page.base)
            }
        }
        count = newCount
    }

    /// Pages whose storage is not the same object in both stores (including pages added since `other`).
    func replaced(since other: SculptPages) -> [Int] {
        var result: [Int] = []
        let shared = min(pages.count, other.pages.count)
        for p in 0..<shared where pages[p] !== other.pages[p] { result.append(p) }
        if pages.count > shared { result.append(contentsOf: shared..<pages.count) }
        return result
    }

    func elements() -> [Element] {
        [Element](unsafeUninitializedCapacity: count) { buffer, done in
            for p in table.indices {
                let r = range(p)
                (buffer.baseAddress! + r.lowerBound).initialize(from: table[p], count: r.count)
            }
            done = count
        }
    }

    /// Raw bytes of the elements a page holds, for hashing and saving.
    func bytes(_ p: Int) -> UnsafeRawBufferPointer {
        UnsafeRawBufferPointer(start: table[p], count: range(p).count * MemoryLayout<Element>.stride)
    }
}

/// A fixed block of plain values that never changes after it is built.
final class SculptArray<Element: BitwiseCopyable & Sendable>: @unchecked Sendable {
    let base: UnsafeMutablePointer<Element>
    let count: Int

    init(count: Int, _ value: Element) {
        self.count = count
        base = .allocate(capacity: max(1, count))
        base.initialize(repeating: value, count: count)
    }

    convenience init(_ values: [Element]) {
        guard let first = values.first else { self.init(count: 0, unsafe: ()); return }
        self.init(count: values.count, first)
        values.withUnsafeBufferPointer { base.update(from: $0.baseAddress!, count: values.count) }
    }

    private init(count: Int, unsafe: Void) {
        self.count = count
        base = .allocate(capacity: 1)
    }

    deinit { base.deallocate() }

    @inline(__always) subscript(i: Int) -> Element { base[i] }
    var array: [Element] { Array(UnsafeBufferPointer(start: base, count: count)) }
    var bytes: UnsafeRawBufferPointer { UnsafeRawBufferPointer(start: base, count: count * MemoryLayout<Element>.stride) }
}

/// Run `count` independent jobs, on all cores when there are more than
/// `grain` of them. Jobs write only what is theirs, so the order never shows.
func sculptParallel(_ count: Int, grain: Int, _ job: @Sendable (Int) -> Void) {
    #if canImport(Dispatch)
    if count > grain, SculptThreads.limit != 1 {
        // Whole grains per call: handing out single pages would cost more than the pages do.
        let step = max(1, min(grain, count / (4 * ProcessInfo.processInfo.activeProcessorCount)))
        let chunks = (count + step - 1) / step
        DispatchQueue.concurrentPerform(iterations: chunks) { c in
            for i in (c * step)..<min(count, (c + 1) * step) { job(i) }
        }
        return
    }
    #endif
    for i in 0..<count { job(i) }
}

/// Lets a test run the same work on one thread. Nil uses every core.
enum SculptThreads {
    @TaskLocal static var limit: Int?
}

/// Sums whose result does not depend on the order of the terms. Each term is
/// first rounded to a multiple of `unit`, which makes the additions exact, so
/// a surface and its mirror image, whose vertices list their neighbors in
/// opposite orders, get mirrored answers to the last bit.
struct SculptSum {
    private(set) var total = D3.zero
    private let snap: Double

    @inline(__always) init(snap: Double) { self.snap = snap }
    /// The constant that rounds to multiples of `unit` when added and taken away.
    static func snap(unit: Double) -> Double { unit * 6_755_399_441_055_744 }

    @inline(__always) mutating func add(_ v: V3) { total += (D3(v) + snap) - snap }
}

/// The few transcendental functions sculpting needs, made of basic arithmetic
/// so that every platform's answer has the same bits.
enum SculptMath {
    static func exp(_ x: Double) -> Double {
        // Halve the argument until the series is short, then square back.
        guard x > -700 else { return 0 }
        let halvings = max(0, 10)
        let y = x / Double(1 << halvings)
        var term = 1.0, sum = 1.0
        for k in 1...12 {
            term *= y / Double(k)
            sum += term
        }
        for _ in 0..<halvings { sum *= sum }
        return sum
    }

    static func log(_ x: Double) -> Double {
        guard x > 0 else { return -.infinity }
        let m = x.significand, e = Double(x.exponent)
        let z = (m - 1) / (m + 1), z2 = z * z
        var term = z, sum = 0.0
        for k in stride(from: 1, through: 41, by: 2) {
            sum += term / Double(k)
            term *= z2
        }
        return 2 * sum + e * 0.693147180559945309417232
    }

    static func pow(_ x: Double, _ y: Double) -> Double { x <= 0 ? (y == 0 ? 1 : 0) : exp(y * log(x)) }

    static func sincos(_ angle: Double) -> (sin: Double, cos: Double) {
        let quarter = (angle / (.pi / 2)).rounded()
        let x = angle - quarter * (.pi / 2), x2 = x * x
        var s = 0.0, c = 0.0, term = 1.0
        for k in 0..<12 {
            c += term
            let odd = term * x / Double(2 * k + 1)
            s += odd
            term *= -x2 / Double((2 * k + 1) * (2 * k + 2))
        }
        switch Int(quarter.truncatingRemainder(dividingBy: 4) + 4) % 4 {
        case 0: return (s, c)
        case 1: return (c, -s)
        case 2: return (-s, -c)
        default: return (-c, s)
        }
    }

    /// `v` turned by `angle` radians about the unit vector `axis`.
    static func turn(_ v: V3, about axis: V3, by angle: Double) -> V3 {
        let (s, c) = sincos(angle), a = D3(axis), p = D3(v)
        let crossed = D3(a.y * p.z - a.z * p.y, a.z * p.x - a.x * p.z, a.x * p.y - a.y * p.x)
        return V3(p * c + crossed * s + a * ((a * p).sum() * (1 - c)))
    }
}
