import Foundation

/// How an open loop is closed with quads: its corners, one per side, and the
/// number of border edges along each side. Every pattern is made of grids,
/// so the patch holds quads alone.
///
/// - 4 sides: one grid. Opposite sides have equal counts.
/// - 2 sides: one grid whose two other corners lie on the sides, `rows` edges from the first corner.
/// - 3 and 5 sides: a centre vertex joined to a point on each side, and a grid at each corner.
///   Spoke `k` is `spokes[k]` edges long, and side `k` has `spokes[k - 1] + spokes[k + 1]` edges.
public struct PatchPattern: Equatable, Sendable {
    /// Border positions of the corners, ascending, in the patch's own winding.
    public var corners: [Int]
    public var sides: [Int]
    public var spokes: [Int]
    public var rows: Int

    /// Side counts each number of sides can take for a loop of `edges` edges, with the spokes or rows that make them.
    static func choices(sides n: Int, edges: Int, near guess: [Int]) -> [(sides: [Int], spokes: [Int], rows: Int)] {
        let half = edges / 2
        switch n {
        case 2: return [([half, half], [], 1)]
        case 4: return (1..<half).map { ([$0, half - $0, $0, half - $0], [], 0) }
        case 3:
            var found: [(sides: [Int], spokes: [Int], rows: Int)] = []
            for a in 1..<half { for b in 1..<half where half - a - b >= 1 {
                let t = [a, b, half - a - b]
                found.append(((0..<3).map { t[($0 + 2) % 3] + t[($0 + 1) % 3] }, t, 0))
            } }
            return found
        default:
            // Spokes near the ones the geometric corners ask for, summing to half the loop.
            let total = guess.reduce(0, +)
            let ideal = (0..<5).map { k in max(1, total / 2 - guess[(k + 2) % 5] - guess[(k + 3) % 5]) }
            var found: [(sides: [Int], spokes: [Int], rows: Int)] = []
            func visit(_ k: Int, _ t: [Int], _ left: Int) {
                if k == 4 {
                    guard left >= 1, abs(left - ideal[4]) <= 3 else { return }
                    let spokes = t + [left]
                    found.append(((0..<5).map { spokes[($0 + 4) % 5] + spokes[($0 + 1) % 5] }, spokes, 0))
                    return
                }
                for x in max(1, ideal[k] - 3)...max(1, ideal[k] + 3) where x < left { visit(k + 1, t + [x], left - x) }
            }
            visit(0, [], half)
            if found.isEmpty {
                let spokes = (0..<5).map { half / 5 + ($0 < half % 5 ? 1 : 0) }
                found.append(((0..<5).map { spokes[($0 + 4) % 5] + spokes[($0 + 1) % 5] }, spokes, 0))
            }
            return found
        }
    }
}

extension PolyMesh {
    /// Close one open loop with a patch of quads in one of the standard patterns, laid on the target.
    /// The loop is the one the selected edges touch, the one nearest `point`, or the only one.
    func fillingPatch(_ chosen: [Bool]?, _ edit: PolyEdit, surface: RetopologySurface?) throws -> PolyMesh {
        let loops = boundaryLoops()
        let loop: [Int]
        if let chosen {
            let touched = loops.filter { $0.contains { chosen[edges[$0]] } }
            guard touched.count == 1 else { throw ModelingError("fillPatch needs edges of exactly one open loop selected; \(touched.count) are") }
            loop = touched[0]
        } else if let p = edit.point {
            guard let nearest = loops.min(by: { a, b in
                a.map { length(positions[corners[$0]] - p) }.min()! < b.map { length(positions[corners[$0]] - p) }.min()!
            }) else { throw ModelingError("fillPatch needs an open loop; the mesh has none") }
            loop = nearest
        } else {
            guard loops.count == 1 else { throw ModelingError("fillPatch needs a selected edge or a point when the mesh has \(loops.count) open loops") }
            loop = loops[0]
        }
        // The patch winds against the loop's half-edges.
        let ring = loop.map { corners[$0] }, count = ring.count
        let border = (0..<count).map { ring[(count - $0) % count] }
        guard count >= 4, count.isMultiple(of: 2) else {
            throw ModelingError("A patch of quads needs an even number of border edges, at least 4; this loop has \(count). Split one border edge or add a quad beside it")
        }
        let pattern = try patchPattern(border, edit, surface: surface)
        var builder = PolyBuilder(self, faces: true)
        let firstNew = builder.positions.count
        let faces = patchFaces(border, pattern, &builder)
        settlePatch(&builder, from: firstNew, faces: faces, surface: surface)
        let part = parts[cornerFaces[loop[0]]]
        for face in faces { builder.face(face, [V2](repeating: .zero, count: 4), part: part) }
        return try built(builder, edit.kind)
    }

    /// The corners and counts for the loop: the requested number of sides, or one per sharp turn, placed
    /// as near the loop's turns (or the given corner points) as counts that close with quads allow.
    func patchPattern(_ border: [Int], _ edit: PolyEdit, surface: RetopologySurface?) throws -> PatchPattern {
        let count = border.count, p = border.map { positions[$0] }
        var normal = V3.zero
        for i in 0..<count { normal += cross(p[i], p[(i + 1) % count]) }
        normal = length(normal) > 1e-12 ? normalized(normal) : V3(0, 1, 0)
        // How sharply the border turns toward the patch at each vertex.
        let turn = (0..<count).map { i -> Float in
            let up = surface?.nearest(p[i]).normal ?? normal
            func flat(_ d: V3) -> V3 { normalized(d - up * dot(d, up)) }
            let a = flat(p[i] - p[(i + count - 1) % count]), b = flat(p[(i + 1) % count] - p[i])
            return atan2f(dot(cross(a, b), up), dot(a, b))
        }
        var wanted: [Int]
        if let marks = edit.modifier.points {
            wanted = marks.map { m in (0..<count).min { length(p[$0] - m) < length(p[$1] - m) }! }
            guard Set(wanted).count == wanted.count else { throw ModelingError("fillPatch corner points must mark different border vertices") }
            wanted.sort()
        } else {
            var sides = edit.count ?? max(2, min(5, turn.filter { $0 > 0.6 }.count))
            if turn.filter({ $0 > 0.6 }).count < 2, edit.count == nil { sides = 4 }
            if edit.count == nil, count < [2: 4, 3: 6, 4: 4, 5: 10][sides]! { sides = 4 }
            wanted = Array((0..<count).sorted { turn[$0] != turn[$1] ? turn[$0] > turn[$1] : $0 < $1 }.prefix(sides)).sorted()
        }
        let n = wanted.count
        let least = [2: 4, 3: 6, 4: 4, 5: 10][n]!
        guard count >= least else { throw ModelingError("A \(n)-sided patch needs at least \(least) border edges; this loop has \(count)") }
        let guess = (0..<n).map { k in (wanted[(k + 1) % n] - wanted[k] + count) % count }
        func gap(_ a: Int, _ b: Int) -> Int { let d = abs(a - b) % count; return min(d, count - d) }
        var best: (cost: Int, pattern: PatchPattern)?
        for choice in PatchPattern.choices(sides: n, edges: count, near: guess) {
            // Start the first corner near its mark, and keep the rest as near theirs as these counts allow.
            for shift in -min(count / 2, 8)...min(count / 2, 8) {
                var at = ((wanted[0] + shift) % count + count) % count, corners: [Int] = [], cost = 0
                for k in 0..<n {
                    corners.append(at)
                    cost += gap(at, wanted[k])
                    at = (at + choice.sides[k]) % count
                }
                if best.map({ cost < $0.cost }) != false {
                    best = (cost, PatchPattern(corners: corners, sides: choice.sides, spokes: choice.spokes, rows: choice.rows))
                }
            }
        }
        guard var pattern = best?.pattern else { throw ModelingError("No \(n)-sided pattern of quads fits a loop of \(count) edges") }
        if n == 2 { pattern.rows = lensRows(border, pattern) }
        return pattern
    }

    /// Rows across a two-sided patch: one for a slit, half its sides for a round opening.
    private func lensRows(_ border: [Int], _ pattern: PatchPattern) -> Int {
        let count = border.count, half = count / 2, start = pattern.corners[0]
        func at(_ k: Int) -> V3 { positions[border[(start + k) % count]] }
        let reach = length(at(half) - at(0))
        var width: Float = 0
        for j in 1..<half { width = max(width, length(at(j) - at(count - j))) }
        return max(1, min(half / 2, Int((Float(half) * width / max(1e-9, 2 * reach)).rounded())))
    }

    /// The quads of a pattern, with new vertices added to the builder where Coons blends of their sides put them.
    func patchFaces(_ border: [Int], _ pattern: PatchPattern, _ builder: inout PolyBuilder) -> [[Int]] {
        let count = border.count, n = pattern.corners.count
        func side(_ k: Int) -> [Int] { (0...pattern.sides[k]).map { border[(pattern.corners[k] + $0) % count] } }
        var faces: [[Int]] = []
        /// A Coons grid: bottom, right, top and left run around it in its winding, opposite ones of equal count.
        func grid(_ bottom: [Int], _ right: [Int], _ top: [Int], _ left: [Int]) {
            let a = bottom.count - 1, b = right.count - 1
            var cell = [[Int]](repeating: [Int](repeating: -1, count: b + 1), count: a + 1)
            for i in 0...a { cell[i][0] = bottom[i]; cell[i][b] = top[a - i] }
            for j in 0...b { cell[a][j] = right[j]; cell[0][j] = left[b - j] }
            func q(_ i: Int, _ j: Int) -> V3 { builder.positions[cell[i][j]] }
            if a > 1, b > 1 {
                for i in 1..<a { for j in 1..<b {
                    let u = Float(i) / Float(a), v = Float(j) / Float(b)
                    let rails = (q(i, 0) * (1 - v) + q(i, b) * v) + (q(0, j) * (1 - u) + q(a, j) * u)
                    let low = q(0, 0) * ((1 - u) * (1 - v)) + q(a, 0) * (u * (1 - v))
                    let high = q(0, b) * ((1 - u) * v) + q(a, b) * (u * v)
                    cell[i][j] = builder.vertex(rails - low - high)
                } }
            }
            for i in 0..<a { for j in 0..<b { faces.append([cell[i][j], cell[i + 1][j], cell[i + 1][j + 1], cell[i][j + 1]]) } }
        }
        switch n {
        case 4: grid(side(0), side(1), side(2), side(3))
        case 2:
            let r = pattern.rows, first = side(0), second = side(1)
            grid(Array(first[...r]), Array(first[r...]), Array(second[...r]), Array(second[r...]))
        default:
            // Centre at the mean of the border, spokes straight to each side's split point.
            var sum = V3.zero
            for v in border { sum += builder.positions[v] }
            let centre = builder.vertex(sum / Float(count))
            let t = pattern.spokes
            let foot = (0..<n).map { k in side(k)[t[(k + n - 1) % n]] }
            let spokes = (0..<n).map { k -> [Int] in
                let from = builder.positions[foot[k]], to = builder.positions[centre]
                return [foot[k]] + (1..<max(1, t[k])).map { builder.vertex(mix(from, to, Float($0) / Float(t[k]))) } + [centre]
            }
            for k in 0..<n {
                let before = (k + n - 1) % n, along = side(k), back = side(before)
                grid(Array(along[...t[before]]), spokes[k], Array(spokes[before].reversed()), Array(back[t[(before + n - 1) % n]...]))
            }
        }
        return faces
    }

    /// Lay a patch's new vertices on the target and even them out, its border held.
    func settlePatch(_ builder: inout PolyBuilder, from first: Int, faces: [[Int]], surface: RetopologySurface?) {
        let total = builder.positions.count
        guard total > first else { return }
        var rings = [Set<Int>](repeating: [], count: total - first)
        for face in faces {
            for k in face.indices {
                let a = face[k], b = face[(k + 1) % face.count]
                if a >= first { rings[a - first].insert(b) }
                if b >= first { rings[b - first].insert(a) }
            }
        }
        let order = rings.map { $0.sorted() }
        var p = builder.positions
        if let surface { for v in first..<total { p[v] = surface.nearest(p[v]).position } }
        for _ in 0..<20 {
            var next = p
            for v in first..<total where !order[v - first].isEmpty {
                let mean = order[v - first].reduce(V3.zero) { $0 + p[$1] } / Float(order[v - first].count)
                var step = (mean - p[v]) * 0.5
                if let surface {
                    let up = surface.nearest(p[v]).normal
                    step -= up * dot(step, up)
                    next[v] = surface.nearest(p[v] + step).position
                } else { next[v] = p[v] + step }
            }
            p = next
        }
        builder.positions = p
    }
}
