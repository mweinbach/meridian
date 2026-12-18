import Foundation

/// One island as the packer sees it: its outline on a grid of cells, grown by the margin.
struct UVPackShape {
    /// Cells per row, row-major, top row first.
    var cells: [Bool]
    var width = 0, height = 0
    /// Per column, the first and last filled row; top > bottom marks an empty column.
    var top: [Int] = [], bottom: [Int] = []
    /// Per column, the runs of filled rows of the grown outline and of the outline
    /// before it grew, both in the grown outline's cells.
    var runs: [[SIMD2<Int>]] = [], coreRuns: [[SIMD2<Int>]] = []

    /// Conservatively rasterize triangles given in cell units, every cell a triangle
    /// touches, then grow by `margin` cells on every side. Cell (0, 0) of the grown
    /// outline is the whole cell at `origin(of:)` less the margin.
    init(triangles: [D2], margin: Int) {
        let low = Self.origin(of: triangles)
        var high = low
        for p in triangles { high = pointwiseMax(high, p) }
        let w = max(1, Int((high.x - low.x).rounded(.up))), h = max(1, Int((high.y - low.y).rounded(.up)))
        var raw = [Bool](repeating: false, count: w * h)
        for t in stride(from: 0, to: triangles.count, by: 3) {
            let a = triangles[t] - low, b = triangles[t + 1] - low, c = triangles[t + 2] - low
            let y0 = max(0, Int(min(a.y, b.y, c.y).rounded(.down))), y1 = min(h - 1, Int(max(a.y, b.y, c.y).rounded(.down)))
            guard y0 <= y1 else { continue }
            for y in y0...y1 {
                // The triangle's reach across the band of rows y...y+1: its corners inside
                // the band and where its sides cross the band's two edges.
                let top = Double(y), bottom = Double(y + 1)
                var left = Double.infinity, right = -Double.infinity
                for p in [a, b, c] where p.y >= top && p.y <= bottom { left = min(left, p.x); right = max(right, p.x) }
                for (p, q) in [(a, b), (b, c), (c, a)] where p.y != q.y {
                    for line in [top, bottom] where (p.y - line) * (q.y - line) < 0 {
                        let x = p.x + (q.x - p.x) * (line - p.y) / (q.y - p.y)
                        left = min(left, x)
                        right = max(right, x)
                    }
                }
                guard left <= right else { continue }
                let x0 = max(0, Int(left.rounded(.down))), x1 = min(w - 1, Int(right.rounded(.down)))
                if x0 <= x1 { for x in x0...x1 { raw[y * w + x] = true } }
            }
        }
        width = w + 2 * margin
        height = h + 2 * margin
        // Grow by the margin: rows, then columns, as a square brush.
        var wide = [Bool](repeating: false, count: width * h)
        for y in 0..<h {
            for x in 0..<w where raw[y * w + x] { for k in 0...(2 * margin) { wide[y * width + x + k] = true } }
        }
        cells = [Bool](repeating: false, count: width * height)
        for y in 0..<h {
            for x in 0..<width where wide[y * width + x] { for k in 0...(2 * margin) { cells[(y + k) * width + x] = true } }
        }
        top = [Int](repeating: height, count: width)
        bottom = [Int](repeating: -1, count: width)
        runs = [[SIMD2<Int>]](repeating: [], count: width)
        coreRuns = runs
        for x in 0..<width {
            for y in 0..<height where cells[y * width + x] {
                top[x] = min(top[x], y)
                bottom[x] = max(bottom[x], y)
                if let last = runs[x].last, last.y == y - 1 { runs[x][runs[x].count - 1].y = y } else { runs[x].append(SIMD2(y, y)) }
            }
        }
        for x in 0..<w {
            for y in 0..<h where raw[y * w + x] {
                let gx = x + margin, gy = y + margin
                if let last = coreRuns[gx].last, last.y == gy - 1 { coreRuns[gx][coreRuns[gx].count - 1].y = gy }
                else { coreRuns[gx].append(SIMD2(gy, gy)) }
            }
        }
    }

    /// The whole cell below and left of every point.
    static func origin(of points: [D2]) -> D2 {
        var low = D2(repeating: .infinity)
        for p in points { low = pointwiseMin(low, p) }
        return D2(low.x.rounded(.down), low.y.rounded(.down))
    }
}

/// Packs islands into tiles of the unit square by their outlines. Each column of the
/// grid keeps the runs of rows its placed islands fill; an island goes to the first
/// rows where each of its columns finds room, so it can sit under an overhang or in a
/// gap that boxes would close. An outer search finds the largest scale that fits.
struct UVPacker {
    /// Each island's outline in texture units, sized, once for every way it may turn.
    var islands: [[[D2]]]
    var tiles: Int
    var cells: Int
    var margin: Int
    /// Runs of rows taken in each column before packing starts, by locked islands.
    var blocked: [[SIMD2<Int>]]?
    /// Try only the first four turns of each island: its quarter turns.
    var quartersOnly = false
    /// Place islands in order of bounding box area instead of area.
    var byBox = false

    /// Places for every island at `scale`, or nil when one does not fit: the chosen turn
    /// and the cell where its grown outline's corner goes.
    func place(scale: Double) -> [(turn: Int, x: Int, y: Int)]? {
        let columns = tiles * cells, border = (margin + 1) / 2
        var taken = blocked ?? [[SIMD2<Int>]](repeating: [], count: columns)
        let areas = islands.indices.map { area($0) }
        let order = islands.indices.sorted { a, b in areas[a] != areas[b] ? areas[a] > areas[b] : a < b }
        let ceiling = cells - border + margin
        var result = [(turn: Int, x: Int, y: Int)](repeating: (0, 0, 0), count: islands.count)
        struct Candidate: Sendable { var score: SIMD3<Int>, shape: Int, x: Int, y: Int }
        for index in order {
            var shapes: [(turn: Int, shape: UVPackShape, filled: [Int])] = []
            for (turn, outline) in islands[index].enumerated() where !quartersOnly || turn < 4 {
                let shape = UVPackShape(triangles: outline.map { $0 * scale * Double(cells) }, margin: margin)
                guard shape.width <= cells - 2 * border + 2 * margin, shape.height <= ceiling - border + margin else { continue }
                shapes.append((turn, shape, (0..<shape.width).filter { shape.top[$0] <= shape.bottom[$0] }))
            }
            // Fixed blocks of columns, searched in parallel and reduced in order, so the
            // choice never depends on which thread finishes first.
            var blocks: [SIMD3<Int>] = []
            for (k, item) in shapes.enumerated() {
                for tile in 0..<tiles {
                    let first = tile * cells + border - margin, last = (tile + 1) * cells - border + margin - item.shape.width
                    guard first <= last else { continue }
                    for x in stride(from: first, through: last, by: 32) { blocks.append(SIMD3(k, x, min(last, x + 31))) }
                }
            }
            let snapshot = taken, start = border - margin, items = shapes, work = blocks
            let found = [Candidate?](unsafeUninitializedCapacity: blocks.count) { buffer, count in
                nonisolated(unsafe) let output = buffer.baseAddress!
                let search: @Sendable (Int) -> Void = { b in
                    let block = work[b], item = items[block.x]
                    var best: Candidate?
                    for x in block.y...block.z {
                        guard let y = Self.lowest(item.shape, item.filled, x, from: start, below: ceiling, in: snapshot, columns: columns) else { continue }
                        let candidate = Candidate(score: SIMD3(y + item.shape.height, y, x), shape: block.x, x: x, y: y)
                        if best == nil || Self.before(candidate.score, best!.score) { best = candidate }
                    }
                    output.advanced(by: b).initialize(to: best)
                }
                #if canImport(Dispatch)
                DispatchQueue.concurrentPerform(iterations: work.count, execute: search)
                #else
                for b in 0..<work.count { search(b) }
                #endif
                count = work.count
            }
            var chosen: Candidate?
            for candidate in found {
                guard let candidate else { continue }
                if chosen == nil || Self.before(candidate.score, chosen!.score)
                    || (candidate.score == chosen!.score && shapes[candidate.shape].turn < shapes[chosen!.shape].turn) { chosen = candidate }
            }
            guard let chosen else { return nil }
            let shape = shapes[chosen.shape].shape
            result[index] = (shapes[chosen.shape].turn, chosen.x, chosen.y)
            for c in 0..<shape.width where (0..<columns).contains(chosen.x + c) {
                for run in shape.coreRuns[c] { Self.insert(run &+ chosen.y, into: &taken[chosen.x + c]) }
            }
        }
        return result
    }

    /// The first row from `from` at which every filled column of the grown outline misses
    /// the runs already taken, or nil when the outline would pass `below`.
    static func lowest(_ shape: UVPackShape, _ filled: [Int], _ x: Int, from: Int, below: Int,
                       in taken: [[SIMD2<Int>]], columns: Int) -> Int? {
        var y = from, moved = true
        while moved {
            moved = false
            for c in filled {
                let gx = x + c
                guard gx >= 0, gx < columns else { continue }
                for part in shape.runs[c] {
                    for run in taken[gx] {
                        if run.y < y + part.x { continue }
                        if run.x > y + part.y { break }
                        y = run.y + 1 - part.x
                        moved = true
                    }
                }
                if y + shape.height > below { return nil }
            }
        }
        return y
    }

    /// Add a run of rows to a column's sorted runs, merging what touches.
    static func insert(_ run: SIMD2<Int>, into runs: inout [SIMD2<Int>]) {
        var merged = run, kept: [SIMD2<Int>] = []
        kept.reserveCapacity(runs.count + 1)
        var placed = false
        for r in runs {
            if r.y + 1 < merged.x { kept.append(r) }
            else if r.x > merged.y + 1 {
                if !placed { kept.append(merged); placed = true }
                kept.append(r)
            } else { merged = SIMD2(min(r.x, merged.x), max(r.y, merged.y)) }
        }
        if !placed { kept.append(merged) }
        runs = kept
    }

    /// The size islands are placed by, largest first: their area, or with `byBox` their
    /// first turn's bounding box, so a ring goes before the islands that fit inside it.
    private func area(_ i: Int) -> Double {
        let t = islands[i][0]
        guard byBox else {
            var sum = 0.0
            for k in stride(from: 0, to: t.count, by: 3) { sum += abs((t[k + 1] - t[k]).cross(t[k + 2] - t[k])) }
            return sum
        }
        var low = D2(repeating: .infinity), high = -low
        for p in t { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
        return t.isEmpty ? 0 : (high.x - low.x) * (high.y - low.y)
    }

    private static func before(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> Bool {
        a.x != b.x ? a.x < b.x : a.y != b.y ? a.y < b.y : a.z < b.z
    }
}

extension PolyMesh {
    /// Pack the islands of the chosen faces into the unit square, or `tiles` squares in a
    /// row along u. `equal` first scales each island to its true size so all share one
    /// texel density; `keep` keeps their relative sizes. Islands of `locked` faces stay
    /// where they are and keep their space. A margin of `margin` texels at `resolution`
    /// separates islands; half of it lines the tile's border.
    func packingUV(_ faces: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let resolution = edit.modifier.resolution ?? 1024, margin = edit.modifier.margin ?? 4, tiles = edit.uv.tiles ?? 1
        let turns = edit.uv.rotate ?? "right"
        let (island, count) = uvIslands(), tc = triangleCorners(), owner = triangleFaces()
        let lockedFaces = try edit.uv.locked.map { try uvFaces(select($0)) } ?? [Bool](repeating: false, count: faceCount)
        var moving = [Bool](repeating: false, count: count), locked = moving
        for f in 0..<faceCount {
            if lockedFaces[f] { locked[island[f]] = true } else if faces[f] { moving[island[f]] = true }
        }
        for i in 0..<count where locked[i] { moving[i] = false }
        let packed = (0..<count).filter { moving[$0] }
        guard !packed.isEmpty else { throw ModelingError("uvPack selects no islands to pack") }
        var texture = [Double](repeating: 0, count: count), surface = texture
        for f in 0..<faceCount {
            texture[island[f]] += abs(uvArea(f))
            surface[island[f]] += Double(faceArea(f))
        }
        // Each island in texture units, sized as the mode says, then every turn it may take:
        // quarter turns, and for `any` also quarter turns of its smallest bounding rectangle.
        var factors: [Double] = [], turnsOf: [[D2]] = [], outlines: [[[D2]]] = [], corners: [[D2]] = []
        var triangles = [[Int]](repeating: [], count: count)
        for t in 0..<tc.count / 3 { triangles[island[owner[t]]].append(t) }
        let quarters = [D2(1, 0), D2(0, 1), D2(-1, 0), D2(0, -1)]
        for i in packed {
            guard texture[i] > 0 else { throw ModelingError("Island \(i) has no texture area. Unwrap or project it before packing.") }
            let factor = edit.mode == "keep" ? 1 : (surface[i] / texture[i]).squareRoot()
            var points: [D2] = []
            for t in triangles[i] { for k in 0..<3 { points.append(D2(uvs[tc[3 * t + k]]) * factor) } }
            var options = turns == "none" ? [D2(1, 0)] : quarters
            if turns == "any" {
                // Diagonals let a long island use the square's longest line.
                let eighth = D2(0.5.squareRoot(), 0.5.squareRoot())
                options += quarters.map { Self.spin(eighth, $0) }
                let up = Self.upright(points)
                if abs(up.x) < 1 - 1e-9 && abs(up.y) < 1 - 1e-9 { options += quarters.map { Self.spin(up, $0) } }
            }
            var shapes: [[D2]] = [], lows: [D2] = []
            for r in options {
                let turned = points.map { Self.spin($0, r) }
                var low = D2(repeating: .infinity)
                for p in turned { low = pointwiseMin(low, p) }
                shapes.append(turned.map { $0 - low })
                lows.append(low)
            }
            factors.append(factor)
            turnsOf.append(options)
            outlines.append(shapes)
            corners.append(lows)
        }
        let cells = max(64, min(512, resolution))
        func packer(_ cells: Int, quarters: Bool, byBox: Bool) -> UVPacker {
            let cellMargin = Int((Double(margin) * Double(cells) / Double(resolution)).rounded(.up))
            var blocked: [[SIMD2<Int>]]?
            if locked.contains(true) {
                var runs = [[SIMD2<Int>]](repeating: [], count: tiles * cells)
                for t in 0..<tc.count / 3 where locked[island[owner[t]]] {
                    let points = (0..<3).map { D2(uvs[tc[3 * t + $0]]) * Double(cells) }
                    let shape = UVPackShape(triangles: points, margin: 0), low = UVPackShape.origin(of: points)
                    for c in 0..<shape.width where (0..<tiles * cells).contains(Int(low.x) + c) {
                        for run in shape.coreRuns[c] { UVPacker.insert(run &+ Int(low.y), into: &runs[Int(low.x) + c]) }
                    }
                }
                blocked = runs
            }
            var packer = UVPacker(islands: outlines, tiles: tiles, cells: cells, margin: cellMargin, blocked: blocked, quartersOnly: quarters)
            packer.byBox = byBox
            return packer
        }
        var total = 0.0, longest = 0.0
        for outline in outlines {
            var size = D2.zero
            for p in outline[0] { size = pointwiseMax(size, p) }
            longest = max(longest, turns == "none" ? max(size.x, size.y) : min(size.x, size.y))
            for k in stride(from: 0, to: outline[0].count, by: 3) {
                total += abs((outline[0][k + 1] - outline[0][k]).cross(outline[0][k + 2] - outline[0][k])) / 2
            }
        }
        guard total > 0 else { throw ModelingError("uvPack: the islands have no area") }
        // Coarse to fine: a full search on a coarse grid, then a few steps on each finer one.
        let bound = min((Double(tiles) / total).squareRoot(), 1 / max(longest, 1e-30))
        // Each way of turning and ordering islands is searched on the coarse grid; the best goes on.
        var grid = max(64, cells / 4), chosen = (quarters: false, byBox: false)
        var best: (scale: Double, places: [(turn: Int, x: Int, y: Int)])?
        for option in (turns == "any" ? [true, false] : [false]).flatMap({ q in [(quarters: q, byBox: false), (quarters: q, byBox: true)] }) {
            var low = 0.0, high = bound, found: [(turn: Int, x: Int, y: Int)]?
            let coarse = packer(grid, quarters: option.quarters, byBox: option.byBox)
            if let fit = coarse.place(scale: high) { (low, found) = (high, fit) } else {
                for _ in 0..<40 {
                    let middle = low == 0 ? high / 2 : (low + high) / 2
                    if let fit = coarse.place(scale: middle) { (low, found) = (middle, fit) } else { high = middle }
                    if low > 0 && high - low < 1e-2 * low { break }
                }
            }
            if let found, low > (best?.scale ?? 0) { (best, chosen) = ((low, found), option) }
        }
        while grid < cells, let known = best {
            grid = min(cells, grid * 2)
            let fine = packer(grid, quarters: chosen.quarters, byBox: chosen.byBox)
            var low = 0.0, high = min(bound, known.scale * (grid == cells ? 1.05 : 1.08)), found: [(turn: Int, x: Int, y: Int)]?
            if let fit = fine.place(scale: known.scale) { (low, found) = (known.scale, fit) } else { high = known.scale }
            var floor = low > 0 ? low : known.scale * 0.8
            for _ in 0..<4 {
                let middle = (max(low, floor) + high) / 2
                if let fit = fine.place(scale: middle) { (low, found) = (middle, fit) } else {
                    high = middle
                    if low == 0 { floor *= 0.8 }
                }
            }
            guard let found, low > 0 else { best = nil; break }
            best = (low, found)
        }
        // Boxes, as `unwrap` packs: kept when they fit larger, as rectangles sometimes do.
        var boxes: (scale: Double, origins: [D2], turns: [Int])?
        if tiles == 1 && !locked.contains(true) {
            var sizes: [D2] = [], chosen: [Int] = []
            for k in outlines.indices {
                var pick = 0, least = Double.infinity, size = D2.zero
                let range = turns == "none" ? 0..<1 : turns == "any" && outlines[k].count > 8 ? 8..<12 : 0..<4
                for turn in range {
                    var extent = D2.zero
                    for p in outlines[k][turn] { extent = pointwiseMax(extent, p) }
                    let tall = extent.y >= extent.x * (1 - 1e-9)
                    let area = extent.x * extent.y * (tall ? 1 : 1.5)
                    if area < least { (least, pick, size) = (area, turn, extent) }
                }
                sizes.append(size)
                chosen.append(pick)
            }
            let order = sizes.indices.sorted {
                sizes[$0].y != sizes[$1].y ? sizes[$0].y > sizes[$1].y : sizes[$0].x != sizes[$1].x ? sizes[$0].x > sizes[$1].x : $0 < $1
            }
            let gap = Double(margin) / Double(resolution)
            func attempt(_ scale: Double) -> [D2]? {
                guard let placed = MeshUnwrapPacking.place(sizes.map { $0 * scale + D2(repeating: gap) }, order: order),
                      placed.height <= 1 else { return nil }
                return placed.origins
            }
            var low = 0.0, high = bound * 1.5, found: [D2]?
            for _ in 0..<60 {
                let middle = (low + high) / 2
                if let fit = attempt(middle) { (low, found) = (middle, fit) } else { high = middle }
                if low > 0 && high - low < 1e-5 * low { break }
            }
            if let found, low > 0 { boxes = (low, found, chosen) }
        }
        let useBoxes = boxes != nil && boxes!.scale > (best?.scale ?? 0)
        guard useBoxes || best != nil else {
            throw ModelingError("\(packed.count) islands with this margin do not fit \(tiles) tile\(tiles == 1 ? "" : "s"). Use a smaller margin or more tiles.")
        }
        let cellMargin = Int((Double(margin) * Double(cells) / Double(resolution)).rounded(.up))
        var facesOf = [[Int]](repeating: [], count: count)
        for f in 0..<faceCount { facesOf[island[f]].append(f) }
        var out = uvs
        for (k, i) in packed.enumerated() {
            let turn: Int, scale: Double, origin: D2
            if useBoxes {
                (turn, scale) = (boxes!.turns[k], boxes!.scale)
                origin = boxes!.origins[k] + D2(repeating: Double(margin) / Double(resolution) / 2)
            } else {
                let place = best!.places[k]
                (turn, scale) = (place.turn, best!.scale)
                let outlineLow = UVPackShape.origin(of: outlines[k][turn].map { $0 * scale * Double(cells) })
                origin = (D2(Double(place.x + cellMargin), Double(place.y + cellMargin)) - outlineLow) / Double(cells)
            }
            for f in facesOf[i] {
                for h in face(f) {
                    let p = Self.spin(D2(uvs[h]) * factors[k], turnsOf[k][turn]) - corners[k][turn]
                    let q = p * scale + origin
                    out[h] = V2(Float(q.x), Float(q.y))
                }
            }
        }
        return try withUVs(out)
    }

    /// A point turned by the unit complex number `r`.
    static func spin(_ p: D2, _ r: D2) -> D2 { D2(p.x * r.x - p.y * r.y, p.x * r.y + p.y * r.x) }

    /// The unit direction that turns points so their smallest enclosing rectangle is axis aligned.
    static func upright(_ points: [D2]) -> D2 {
        let sorted = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        func side(_ a: D2, _ b: D2, _ c: D2) -> Double { (b - a).cross(c - a) }
        var hull: [D2] = []
        for pass in 0..<2 {
            let base = hull.count
            for p in pass == 0 ? sorted : sorted.reversed() {
                while hull.count >= base + 2 && side(hull[hull.count - 2], hull[hull.count - 1], p) <= 0 { hull.removeLast() }
                hull.append(p)
            }
            hull.removeLast()
        }
        var best = D2(1, 0), least = Double.infinity
        for i in hull.indices where hull.count > 2 {
            var d = hull[(i + 1) % hull.count] - hull[i]
            let size = (d * d).sum().squareRoot()
            guard size > 0 else { continue }
            d /= size
            var low = D2(repeating: .infinity), high = -low
            for p in hull {
                let q = D2(p.x * d.x + p.y * d.y, p.y * d.x - p.x * d.y)
                low = pointwiseMin(low, q)
                high = pointwiseMax(high, q)
            }
            let extent = high - low
            if extent.x * extent.y < least * (1 - 1e-12) { (least, best) = (extent.x * extent.y, d) }
        }
        return best
    }
}
