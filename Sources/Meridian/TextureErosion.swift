import Foundation

/// Hydraulic and thermal erosion of a height image, for the texture graph's
/// `erode` node. Each round, rain falls on every texel and runs downhill
/// from the highest texel to the lowest, split between the lower neighbours
/// by steepness; it carves where it can carry more sediment than it holds and
/// lays sediment down where it holds too much. Hollows fill like ponds, so
/// water always finds its way to an edge and sediment settles in them. Then slopes steeper than the
/// talus angle slump onto their neighbours. Water and sediment leave at the
/// image edges, so the result does not tile.
///
/// The water pass visits texels in one fixed order on one thread, and the
/// slump pass reads the old heights and writes new ones, so the result is the
/// same for every thread count.
struct TextureErosion {
    var iterations: Int
    /// How fast water carves.
    var strength: Float
    /// Share of the sediment above capacity laid down at each texel.
    var deposition: Float
    /// Angle in degrees above which slopes slump.
    var talus: Float
    /// How fast steep slopes slump.
    var thermal: Float
    /// The height of 1 in tile widths, which turns height steps into slopes.
    var relief: Float

    /// A colour plane: r the eroded height, g flow, b deposition.
    func run(_ input: TexturePlane, threads: Int) -> TexturePlane {
        let w = input.width, h = input.height, n = w * h
        var ground = TexturePlane(width: w, height: h, channels: 1), spare = TexturePlane(width: w, height: h, channels: 1)
        ground.channels[0].baseAddress!.update(from: input.channels[0].baseAddress!, count: n)
        var water = [Float](repeating: 0, count: n), sediment = [Float](repeating: 0, count: n), laid = [Float](repeating: 0, count: n)
        var surface = [Float](repeating: 0, count: n), order = [Int32](repeating: 0, count: n)
        // A height step of 1 between neighbours one texel apart is this slope.
        let rise = relief * Float(w)
        let neighbours: [(dx: Int, dy: Int, distance: Float)] = [
            (-1, -1, 1.4142135), (0, -1, 1), (1, -1, 1.4142135), (-1, 0, 1), (1, 0, 1), (-1, 1, 1.4142135), (0, 1, 1), (1, 1, 1.4142135)]
        // Capacity grows with the square root of the water, counted against a
        // 256-texel image so a recipe carves alike at other sizes.
        let carve = strength * 2.5e-4 * 256 / Float(max(w, h))
        let areaScale = Float(256 * 256) / Float(n)
        var weights = [Float](repeating: 0, count: 8)
        for _ in 0..<max(1, iterations) {
            let height = ground.channels[0]
            Self.flood(height, width: w, height: h, into: &surface, order: &order)
            for i in 0..<n { water[i] = 1; sediment[i] = 0 }
            // Highest first on the flooded surface, so every texel has
            // received all its water before it passes it on.
            for k in order.reversed() {
                let i = Int(k), x = i % w, y = i / w
                guard x > 0, y > 0, x < w - 1, y < h - 1 else { continue } // water and sediment leave here
                let here = surface[i]
                var total: Float = 0, steepest: Float = 0, lowest = Float.infinity
                for (m, o) in neighbours.enumerated() {
                    let there = surface[i + o.dy * w + o.dx]
                    lowest = min(lowest, there)
                    let slope = (here - there) * rise / o.distance
                    weights[m] = slope > 0 ? slope : 0
                    total += weights[m]
                    steepest = max(steepest, slope)
                }
                var carried = sediment[i]
                if height[i] < here {
                    // Under a pond: sediment settles until the pond is full.
                    let fill = min(carried, here - height[i])
                    height[i] += fill
                    laid[i] += fill
                    carried -= fill
                } else {
                    let capacity = carve * (water[i] * areaScale).squareRoot() * steepest
                    if carried < capacity {
                        let cut = min(capacity - carried, 0.5 * (here - lowest))
                        height[i] -= cut
                        carried += cut
                    } else {
                        let drop = deposition * (carried - capacity)
                        height[i] += drop
                        laid[i] += drop
                        carried -= drop
                    }
                }
                guard total > 0 else { continue }
                let share = 1 / total
                for (m, o) in neighbours.enumerated() where weights[m] > 0 {
                    let j = i + o.dy * w + o.dx, part = weights[m] * share
                    water[j] += water[i] * part
                    sediment[j] += carried * part
                }
            }
            guard thermal > 0 else { continue }
            slump(from: ground, into: spare, rise: rise, neighbours: neighbours, threads: threads)
            swap(&ground, &spare)
        }
        let out = TexturePlane(width: w, height: h, channels: 3)
        out.channels[0].baseAddress!.update(from: ground.channels[0].baseAddress!, count: n)
        // Deposition is 1 from the heaviest hundredth of texels up, so a few
        // full ponds do not leave the rest of the map dark.
        let heavy = laid.sorted()[min(n - 1, n * 99 / 100)], most = heavy > 0 ? heavy : (laid.max() ?? 0)
        let wettest = logf(Float(n))
        for i in 0..<n {
            out.channels[1][i] = saturate(logf(max(1, water[i])) / wettest)
            out.channels[2][i] = most > 0 ? saturate(laid[i] / most) : 0
        }
        return out
    }

    /// One slump pass: each texel gives a share of its height above the talus
    /// slope to every lower neighbour, read from `source`, written to `target`.
    private func slump(from source: TexturePlane, into target: TexturePlane, rise: Float,
                       neighbours: [(dx: Int, dy: Int, distance: Float)], threads: Int) {
        let w = source.width, h = source.height, rate = thermal * 0.1
        let tangent = tanf(talus * .pi / 180)
        let limits = neighbours.map { tangent * $0.distance / rise }
        TextureWork.rows(h, threads: threads) { y in
            for x in 0..<w {
                let old = source.channels[0], i = y * w + x, here = old[i]
                var change: Float = 0
                for (m, o) in neighbours.enumerated() {
                    let nx = x + o.dx, ny = y + o.dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    let step = here - old[ny * w + nx]
                    if step > limits[m] { change -= rate * (step - limits[m]) } else if -step > limits[m] { change += rate * (-step - limits[m]) }
                }
                target.channels[0][i] = here + change
            }
        }
    }

    /// Fill every hollow so water can always run off an edge: the flooded
    /// surface rises a hair with each step inland. `order` lists texels from
    /// the lowest flooded height to the highest, ties by texel index.
    private static func flood(_ height: UnsafeMutableBufferPointer<Float>, width w: Int, height h: Int,
                              into surface: inout [Float], order: inout [Int32]) {
        let n = w * h, step: Float = 1e-5
        var seen = [Bool](repeating: false, count: n), heap = [UInt64](), count = 0
        heap.reserveCapacity(4 * (w + h))
        func push(_ i: Int) { heap.append(key(surface[i], i)); siftUp(&heap) }
        for i in 0..<n where i % w == 0 || i % w == w - 1 || i / w == 0 || i / w == h - 1 {
            surface[i] = height[i]; seen[i] = true; push(i)
        }
        while let top = popMin(&heap) {
            let i = Int(top & 0xffff_ffff), x = i % w, y = i / w
            order[count] = Int32(i); count += 1
            for dy in -1...1 {
                for dx in -1...1 where dx != 0 || dy != 0 {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    let j = ny * w + nx
                    guard !seen[j] else { continue }
                    seen[j] = true
                    surface[j] = max(height[j], surface[i] + step)
                    push(j)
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
