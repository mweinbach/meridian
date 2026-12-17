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
/// same for every thread count. `TextureFlood` fills the hollows and gives
/// that order.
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
    /// How strongly water gathers into the steepest way down. At 1 each
    /// lower neighbour takes water in proportion to its slope; higher, the
    /// steepest take more than their share and the water cuts gullies.
    var focus: Float = 1

    /// A colour plane: r the eroded height, g flow, b deposition.
    func run(_ input: TexturePlane, threads: Int) -> TexturePlane {
        let w = input.width, h = input.height, n = w * h
        var ground = TexturePlane(width: w, height: h, channels: 1), spare = TexturePlane(width: w, height: h, channels: 1)
        ground.channels[0].baseAddress!.update(from: input.channels[0].baseAddress!, count: n)
        // The water pass visits texels by height, not by place, so what it
        // reads of a texel is kept together: four numbers a texel, in turn
        // the flooded surface, the water, the sediment and what was laid down.
        let cells = UnsafeMutablePointer<Float>.allocate(capacity: 4 * n)
        cells.initialize(repeating: 0, count: 4 * n)
        defer { cells.deallocate() }
        let surface = 0, water = 1, sediment = 2, laid = 3
        var flood = TextureFlood(width: w, height: h)
        // A height step of 1 between neighbours one texel apart is this slope.
        let rise = relief * Float(w)
        let neighbours: [(dx: Int, dy: Int, distance: Float)] = [
            (-1, -1, 1.4142135), (0, -1, 1), (1, -1, 1.4142135), (-1, 0, 1), (1, 0, 1), (-1, 1, 1.4142135), (0, 1, 1), (1, 1, 1.4142135)]
        let offsets = neighbours.map { $0.dy * w + $0.dx }, distances = neighbours.map(\.distance)
        // Capacity grows with the square root of the water, counted against a
        // 256-texel image so a recipe carves alike at other sizes.
        let carve = strength * 2.5e-4 * 256 / Float(max(w, h))
        let areaScale = Float(256 * 256) / Float(n)
        let gathers = focus != 1
        withUnsafeTemporaryAllocation(of: Float.self, capacity: 8) { weights in
            for _ in 0..<max(1, iterations) {
                let height = ground.channels[0]
                flood.fill(height.baseAddress!, into: cells, stride: 4)
                for i in 0..<n { cells[4 * i + water] = 1; cells[4 * i + sediment] = 0 }
                // Highest first on the flooded surface, so every texel has
                // received all its water before it passes it on.
                for k in stride(from: n - 1, through: 0, by: -1) {
                    let i = Int(flood.order[k]), x = i % w, y = i / w
                    guard x > 0, y > 0, x < w - 1, y < h - 1 else { continue } // water and sediment leave here
                    let cell = cells + 4 * i, here = cell[surface]
                    var total: Float = 0, steepest: Float = 0, lowest = Float.infinity
                    for m in 0..<8 {
                        let there = cells[4 * (i + offsets[m]) + surface]
                        lowest = min(lowest, there)
                        let slope = (here - there) * rise / distances[m]
                        weights[m] = slope > 0 ? slope : 0
                        total += weights[m]
                        steepest = max(steepest, slope)
                    }
                    if gathers, total > 0 {
                        // The steeper ways down take more than their share, so water gathers into channels.
                        total = 0
                        for m in 0..<8 where weights[m] > 0 {
                            weights[m] = powf(weights[m] / steepest, focus)
                            total += weights[m]
                        }
                    }
                    var carried = cell[sediment]
                    if height[i] < here {
                        // Under a pond: sediment settles until the pond is full.
                        let fill = min(carried, here - height[i])
                        height[i] += fill
                        cell[laid] += fill
                        carried -= fill
                    } else {
                        let capacity = carve * (cell[water] * areaScale).squareRoot() * steepest
                        if carried < capacity {
                            let cut = min(capacity - carried, 0.5 * (here - lowest))
                            height[i] -= cut
                            carried += cut
                        } else {
                            let drop = deposition * (carried - capacity)
                            height[i] += drop
                            cell[laid] += drop
                            carried -= drop
                        }
                    }
                    guard total > 0 else { continue }
                    let share = 1 / total
                    for m in 0..<8 where weights[m] > 0 {
                        let other = cells + 4 * (i + offsets[m]), part = weights[m] * share
                        other[water] += cell[water] * part
                        other[sediment] += carried * part
                    }
                }
                guard thermal > 0 else { continue }
                slump(from: ground, into: spare, rise: rise, neighbours: neighbours, threads: threads)
                swap(&ground, &spare)
            }
        }
        let out = TexturePlane(width: w, height: h, channels: 3)
        out.channels[0].baseAddress!.update(from: ground.channels[0].baseAddress!, count: n)
        // Deposition is 1 from the heaviest hundredth of texels up, so a few
        // full ponds do not leave the rest of the map dark.
        let settled = (0..<n).map { cells[4 * $0 + laid] }
        let heavy = settled.sorted()[min(n - 1, n * 99 / 100)], most = heavy > 0 ? heavy : (settled.max() ?? 0)
        let wettest = logf(Float(n))
        for i in 0..<n {
            out.channels[1][i] = saturate(logf(max(1, cells[4 * i + water])) / wettest)
            out.channels[2][i] = most > 0 ? saturate(settled[i] / most) : 0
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
}
