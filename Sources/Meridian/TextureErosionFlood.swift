import Foundation

/// Fills every hollow of a height image so water can always run off an
/// edge, and lists the texels from the lowest flooded height to the highest.
///
/// The flood grows inward from the edges, always from the lowest texel it
/// has reached, and the flooded surface rises a hair with each step into a
/// hollow. Texels wait in buckets by height, each a chain threaded through
/// `next`; only the bucket being emptied is kept sorted, as a small heap.
/// A bucket holds a narrow band of heights, so no texel in a later bucket
/// can come before one in an earlier, and the order is exactly that of one
/// heap over the whole image, ties by texel index.
struct TextureFlood {
    let width, height: Int
    /// Texels from the lowest flooded height to the highest, after `fill`.
    private(set) var order: [Int32]
    private var seen: [Bool], next: [Int32], head: [Int32], heap: [UInt64] = []

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        let n = width * height
        order = [Int32](repeating: 0, count: n)
        seen = [Bool](repeating: false, count: n)
        next = [Int32](repeating: -1, count: n)
        head = [Int32](repeating: -1, count: max(1 << 10, min(1 << 20, n)))
    }

    /// How much the flooded surface rises with each step into a hollow.
    static let step: Float = 1e-5

    /// `surface` holds the flooded height of texel `i` at `i * stride`.
    mutating func fill(_ ground: UnsafePointer<Float>, into surface: UnsafeMutablePointer<Float>, stride: Int) {
        let w = width, h = height, n = w * h, buckets = head.count
        var low = Float.infinity, high = -Float.infinity
        for i in 0..<n { low = min(low, ground[i]); high = max(high, ground[i]) }
        let scale = high > low ? Float(buckets) / (high - low) : 0, limit = Float(buckets - 1)
        /// The bucket a height waits in: no lower for a greater height.
        @inline(__always) func bucket(_ value: Float) -> Int {
            let f = (value - low) * scale
            return f > 0 ? (f >= limit ? buckets - 1 : Int(f)) : (f == f ? 0 : buckets - 1)
        }
        for i in 0..<n { seen[i] = false }
        for b in 0..<buckets { head[b] = -1 }
        heap.removeAll(keepingCapacity: true)
        for i in 0..<n where i % w == 0 || i % w == w - 1 || i / w == 0 || i / w == h - 1 {
            surface[i * stride] = ground[i]
            seen[i] = true
            let b = bucket(ground[i])
            next[i] = head[b]
            head[b] = Int32(i)
        }
        var current = 0, count = 0
        while true {
            if heap.isEmpty {
                while current < buckets, head[current] < 0 { current += 1 }
                guard current < buckets else { break }
                var i = head[current]
                head[current] = -1
                while i >= 0 {
                    heap.append(TextureFlood.key(surface[Int(i) * stride], Int(i)))
                    TextureFlood.siftUp(&heap)
                    i = next[Int(i)]
                }
            }
            guard let top = TextureFlood.popMin(&heap) else { break }
            let i = Int(top & 0xffff_ffff), x = i % w, y = i / w
            order[count] = Int32(i)
            count += 1
            for dy in -1...1 {
                for dx in -1...1 where dx != 0 || dy != 0 {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    let j = ny * w + nx
                    guard !seen[j] else { continue }
                    seen[j] = true
                    let level = max(ground[j], surface[i * stride] + TextureFlood.step)
                    surface[j * stride] = level
                    let b = bucket(level)
                    if b <= current {
                        heap.append(TextureFlood.key(level, j))
                        TextureFlood.siftUp(&heap)
                    } else {
                        next[j] = head[b]
                        head[b] = Int32(j)
                    }
                }
            }
        }
    }

    /// Sorts lowest first, ties by texel index.
    private static func key(_ height: Float, _ index: Int) -> UInt64 {
        let bits = height.bitPattern
        let ascending = bits & 0x8000_0000 != 0 ? ~bits : bits | 0x8000_0000
        return UInt64(ascending) << 32 | UInt64(index)
    }

    private static func siftUp(_ heap: inout [UInt64]) {
        var c = heap.count - 1
        while c > 0 {
            let p = (c - 1) / 2
            guard heap[c] < heap[p] else { return }
            heap.swapAt(c, p); c = p
        }
    }

    private static func popMin(_ heap: inout [UInt64]) -> UInt64? {
        guard let last = heap.popLast() else { return nil }
        guard !heap.isEmpty else { return last }
        let top = heap[0]
        heap[0] = last
        var p = 0
        while true {
            let l = 2 * p + 1, r = l + 1
            var m = p
            if l < heap.count, heap[l] < heap[m] { m = l }
            if r < heap.count, heap[r] < heap[m] { m = r }
            guard m != p else { return top }
            heap.swapAt(p, m); p = m
        }
    }
}
