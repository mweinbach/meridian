import Foundation

/// One of the simple shapes an emitting surface is lit from in the real-time
/// renderers: a flat rectangle that shines from one face, a sphere, or a tube.
/// Held in the draw's own scaled space, before its yaw and position.
struct EmitterShape: Sendable {
    enum Kind: Int, Sendable { case rectangle, sphere, tube }

    var kind: Kind
    var center: V3
    /// Rectangle: its two edges; it shines along `u × v`. Tube: `u` is the axis.
    var u, v: V3
    /// Rectangle: half its size along `u` and `v`. Sphere: its radius, twice.
    /// Tube: half its length, then its radius.
    var half: V2
    /// The emission map's mean over the shape's own area, white without a
    /// map. Radiance is the material's emission colour times this.
    var tint: V3
    /// A rectangle fitted to an open sheet shines from both faces, as the
    /// sheet does when path traced. One on a closed body shines outwards.
    var twoSided = false
    /// Where a mapped rectangle is bright, when its light is far from even.
    var tile: EmitterTile?

    /// The area that emits at `tint`, so the shape gives off what the surface does.
    var area: Float {
        switch kind {
        case .rectangle: 4 * half.x * half.y * (twoSided ? 2 : 1)
        case .sphere: 4 * .pi * half.x * half.x
        case .tube: 4 * .pi * half.y * half.x
        }
    }

    /// The radius of a ball about `center` that holds the shape.
    var extent: Float {
        switch kind {
        case .rectangle: (half.x * half.x + half.y * half.y).squareRoot()
        case .sphere: half.x
        case .tube: half.x + half.y
        }
    }
}

/// Fits shapes to one emitting mesh. The cells are the ones the path tracers
/// sample from (`RayEmitters`): a triangle each without a map, and under a map
/// the same grid of smaller triangles weighted by the same texel means, so
/// both kinds of renderer agree about where a surface is bright.
struct EmitterFit {
    /// The most shapes a mapped surface is split into, the flat faces a mesh
    /// may have before it is treated as curved, and the cells a fit may read.
    static let pieces = 8, faces = 6, cellBudget = 1 << 15, finest = 24
    /// Normals within this cosine of each other belong to one flat face.
    static let flat: Float = 0.93
    /// A mapped piece is cut in two while its light is further from even than this.
    static let uneven: Float = 0.08

    private struct Cell {
        var a, b, c: V3
        var normal, color: V3
        var area, weight: Float
        var middle: V3 { (a + b + c) / 3 }
    }

    private var cells = [Cell]()
    private let mapped: Bool
    /// An open sheet emits from both of its faces; see `EmitterShape.twoSided`.
    private var open = false
    private(set) var shapes = [EmitterShape]()

    init(_ mesh: Mesh, scale: V3, map: Texture2D?, box: BoxBlend? = nil) {
        mapped = map != nil
        gather(mesh, scale, map, box)
        if mapped { trim() }
        guard !cells.isEmpty else { return }
        let total = cells.reduce(Float(0)) { $0 + $1.weight }
        guard total > 0, total.isFinite else { return }
        let all = Array(cells.indices)
        if length(meanNormal(all)) >= Self.flat { flatten([all]); return }
        // Gather flat faces greedily. A surface most of which fits no face is curved.
        var seeds = [V3](), groups = [[Int]](), pool = [Int]()
        for i in all {
            let n = cells[i].normal
            if let k = seeds.firstIndex(where: { dot($0, n) >= Self.flat }) { groups[k].append(i) }
            else if seeds.count < Self.faces { seeds.append(n); groups.append([i]) }
            else { pool.append(i) }
        }
        func weight(_ ids: [Int]) -> Float { ids.reduce(Float(0)) { $0 + cells[$1].weight } }
        if weight(pool) > 0.15 * total { shapes = [rounded(all)]; return }
        var faces = [[Int]]()
        for group in groups {
            if weight(group) >= 0.01 * total && length(meanNormal(group)) >= Self.flat { faces.append(group) }
            else { pool.append(contentsOf: group) }
        }
        flatten(faces)
        if weight(pool) >= 0.02 * total { shapes.append(rounded(pool)) }
    }

    private mutating func gather(_ mesh: Mesh, _ scale: V3, _ map: Texture2D?, _ box: BoxBlend?) {
        let vertices = mesh.vertices, indices = mesh.indices
        var n = 1
        var size = V2.zero
        if let map {
            size = V2(Float(map.levels[0].width), Float(map.levels[0].height))
            n = RayEmitters.divisions(mesh, map, finest: Self.finest, budget: Self.cellBudget)
        }
        let stride = n == 1 ? 1 : 2 * n * n, share = 1 / Float(n * n)
        cells.reserveCapacity(indices.count / 3 * (n == 1 ? 1 : n * n))
        // The faces of a closed body sum to nothing; those of a sheet do not.
        var sum = V3.zero, surface: Float = 0
        defer { open = length(sum) > 0.05 * surface }
        for i in Swift.stride(from: 0, to: indices.count - 2, by: 3) {
            let a = vertices[Int(indices[i])].position * scale, b = vertices[Int(indices[i + 1])].position * scale
            let c = vertices[Int(indices[i + 2])].position * scale
            let turn = cross(b - a, c - a), doubled = length(turn)
            guard doubled > 0, doubled.isFinite else { continue }
            // Shine to the side the shading normals are on, as the surface does.
            let shaded = (vertices[Int(indices[i])].normal + vertices[Int(indices[i + 1])].normal
                + vertices[Int(indices[i + 2])].normal) / scale
            let normal = turn / doubled * (dot(turn, shaded) < 0 ? -1 : 1)
            sum += normal * doubled
            surface += doubled
            guard let map else {
                cells.append(Cell(a: a, b: b, c: c, normal: normal, color: V3(repeating: 1),
                                  area: doubled * 0.5, weight: doubled * 0.5))
                continue
            }
            let face = MapTriangle(mesh, i, scale: scale, box: box)
            let lod = max(0, log2f(max(1, RayEmitters.extent(face.uv, size: size) / Float(n))) - 2)
            for cell in 0..<stride where RayEmitters.exists(cell, divisions: n) {
                let p = RayEmitters.corners(cell, divisions: n)
                let color = Self.mean(map, face, p, lod: lod)
                let area = doubled * 0.5 * share, weight = area * rayLuminance(color)
                guard weight > 0, weight.isFinite else { continue }
                func place(_ w: V2) -> V3 { a * (1 - w.x - w.y) + b * w.x + c * w.y }
                cells.append(Cell(a: place(p.0), b: place(p.1), c: place(p.2), normal: normal, color: color,
                                  area: area, weight: weight))
            }
        }
    }

    /// Mean emission over a cell, from sixteen points spread evenly across
    /// it, each read at texels a quarter of the cell wide. The path tracers'
    /// table takes four broader ones, which is enough to steer samples; here
    /// a blurred cell would move light to where the map is dark, and across
    /// the map's edge to its far side.
    private static func mean(_ map: Texture2D, _ face: MapTriangle, _ p: (V2, V2, V2), lod: Float) -> V3 {
        var sum = V4.zero
        for at in spread {
            let w = p.0 + (p.1 - p.0) * at.x + (p.2 - p.0) * at.y
            sum += face.sample(map, at: w, lod: lod)
        }
        return V3(max(0, sum.x), max(0, sum.y), max(0, sum.z)) / Float(spread.count)
    }

    /// Sixteen points spread evenly over a triangle, as weights of its
    /// second and third corners: the middles of the sixteen it quarters into twice.
    private static let spread: [V2] = {
        var points = [V2]()
        for i in 0..<4 {
            for j in 0..<(4 - i) {
                points.append(V2(Float(i) + 1 / 3, Float(j) + 1 / 3) / 4)
                if i + j < 3 { points.append(V2(Float(i) + 2 / 3, Float(j) + 2 / 3) / 4) }
            }
        }
        return points
    }()

    /// Leaves out the faintest cells of a mapped surface, those under a tenth
    /// of the brightness most of its light comes at and together under a
    /// tenth of its light, and gives what they gave off to the rest. The
    /// glow at the edge of a bright part, and what a repeating map carries
    /// across its edge, would otherwise stretch the shapes toward the dark.
    private mutating func trim() {
        var total: Float = 0, typical: Float = 0
        for cell in cells { total += cell.weight; typical += cell.weight * cell.weight / cell.area }
        guard total > 0, typical.isFinite else { return }
        typical /= total
        let faint = cells.indices.filter { cells[$0].weight < 0.1 * typical * cells[$0].area }
            .sorted { cells[$0].weight * cells[$1].area != cells[$1].weight * cells[$0].area
                ? cells[$0].weight * cells[$1].area < cells[$1].weight * cells[$0].area : $0 < $1 }
        var dropped: Float = 0, gone = Set<Int>()
        for i in faint {
            guard dropped + cells[i].weight <= 0.1 * total else { break }
            dropped += cells[i].weight
            gone.insert(i)
        }
        guard dropped > 0, dropped < total else { return }
        let gain = total / (total - dropped)
        cells = cells.indices.compactMap { i in
            guard !gone.contains(i) else { return nil }
            var cell = cells[i]
            cell.color *= gain
            cell.weight *= gain
            return cell
        }
    }

    private func meanNormal(_ ids: [Int]) -> V3 {
        var sum = V3.zero, total: Float = 0
        for i in ids { sum += cells[i].normal * cells[i].weight; total += cells[i].weight }
        return total > 0 ? sum / total : .zero
    }

    /// Weight, centre and the second moments of the cells' surface about it.
    private func moments(_ ids: [Int]) -> (weight: Float, center: V3, x: V3, y: V3, z: V3) {
        var total: Float = 0, center = V3.zero
        for i in ids { center += cells[i].middle * cells[i].weight; total += cells[i].weight }
        center /= total
        var x = V3.zero, y = V3.zero, z = V3.zero
        for i in ids {
            let cell = cells[i], a = cell.a - center, b = cell.b - center, c = cell.c - center, s = a + b + c
            let w = cell.weight / 12
            // The exact integral of p pᵀ over a triangle, from its corners.
            for p in [a, b, c, s] { x += p * (p.x * w); y += p * (p.y * w); z += p * (p.z * w) }
        }
        return (total, center, x / total, y / total, z / total)
    }

    private func light(_ ids: [Int]) -> (color: V3, area: Float) {
        var color = V3.zero, area: Float = 0
        for i in ids { color += cells[i].color * cells[i].area; area += cells[i].area }
        return (color, area)
    }

    // MARK: Flat faces

    private struct Piece {
        var ids: [Int]
        var shape: EmitterShape
        var weight, unevenness: Float
    }

    /// One rectangle a face, then the most uneven mapped faces are halved
    /// where their light parts, until the pieces are even or run out.
    private mutating func flatten(_ faces: [[Int]]) {
        var list = faces.map { piece($0) }
        while mapped, list.count < max(Self.pieces, faces.count) {
            var best = -1, score: Float = 0
            for (i, p) in list.enumerated() where p.unevenness > Self.uneven && p.weight * p.unevenness > score {
                best = i
                score = p.weight * p.unevenness
            }
            guard best >= 0 else { break }
            guard let (low, high) = halves(list[best]) else { list[best].unevenness = 0; continue }
            let axis = list[best].shape.u
            list[best] = piece(low, along: axis)
            list.append(piece(high, along: axis))
        }
        shapes.append(contentsOf: list.map { piece in
            var shape = piece.shape
            if mapped { shape.tile = tile(piece.ids, shape) }
            return shape
        })
    }

    /// The cells' light laid over their rectangle: the mean colour of what
    /// lies in each texel, and less where the surface covers under half of one.
    /// A cell is laid down at points no further apart than half a texel, so a
    /// cell wider than a texel covers every texel it lies over. Sixteen points
    /// a cell, however wide, left most columns of a narrow piece of a sign
    /// empty, and the wall beside the sign took those gaps up as streaks.
    private func tile(_ ids: [Int], _ shape: EmitterShape) -> EmitterTile? {
        let side = EmitterTile.side
        var light = [V3](repeating: .zero, count: side * side), ground = [Float](repeating: 0, count: side * side)
        let scale = V2(Float(side) / (2 * shape.half.x), Float(side) / (2 * shape.half.y))
        func bin(_ x: Float, _ half: Float) -> Int { min(side - 1, max(0, Int((x / half * 0.5 + 0.5) * Float(side)))) }
        for i in ids {
            let cell = cells[i]
            func texels(_ e: V3) -> Float { max(abs(dot(e, shape.u)) * scale.x, abs(dot(e, shape.v)) * scale.y) }
            let widest = max(texels(cell.b - cell.a), texels(cell.c - cell.b), texels(cell.a - cell.c))
            let points = Self.spread(Int(min(Float(Self.finestSplit), max(4, (2 * widest).rounded(.up)))))
            let share = cell.area / Float(points.count)
            for at in points {
                let p = cell.a + (cell.b - cell.a) * at.x + (cell.c - cell.a) * at.y - shape.center
                let k = bin(dot(p, shape.v), shape.half.y) * side + bin(dot(p, shape.u), shape.half.x)
                light[k] += cell.color * share
                ground[k] += share
            }
        }
        let each = 4 * shape.half.x * shape.half.y / Float(side * side)
        return EmitterTile(light.indices.map { light[$0] / max(ground[$0], 0.5 * each) })
    }

    /// The most times a cell's edges are split when it is laid over a tile:
    /// enough for one cell to cover a whole tile at half a texel apart.
    static let finestSplit = 2 * EmitterTile.side

    /// Points spread evenly over a triangle, as weights of its second and
    /// third corners: the middles of the `n` × `n` triangles its edges split it into.
    private static func spread(_ n: Int) -> [V2] {
        if n == 4 { return spread }
        var points = [V2]()
        points.reserveCapacity(n * n)
        for i in 0..<n {
            for j in 0..<(n - i) {
                points.append(V2(Float(i) + 1 / 3, Float(j) + 1 / 3) / Float(n))
                if i + j < n - 1 { points.append(V2(Float(i) + 2 / 3, Float(j) + 2 / 3) / Float(n)) }
            }
        }
        return points
    }

    /// The direction, among the cells' own edges, whose rectangle about the
    /// cells is smallest: a square panel's sides, and not its diagonal.
    private func squarest(_ ids: [Int], _ t1: V3, _ t2: V3) -> Float {
        var angles = [Float]()
        for i in ids where angles.count < 12 {
            let cell = cells[i]
            for edge in [cell.b - cell.a, cell.c - cell.b, cell.a - cell.c] {
                var angle = atan2f(dot(edge, t2), dot(edge, t1)).truncatingRemainder(dividingBy: .pi / 2)
                if angle < 0 { angle += .pi / 2 }
                if !angles.contains(where: { abs($0 - angle) < 0.01 || abs(abs($0 - angle) - .pi / 2) < 0.01 }) { angles.append(angle) }
            }
        }
        var best: Float = 0, least = Float.infinity
        for angle in angles.sorted() {
            let u = t1 * cosf(angle) + t2 * sinf(angle), v = t2 * cosf(angle) - t1 * sinf(angle)
            var low = V2(repeating: .infinity), high = -low
            for i in ids {
                for p in [cells[i].a, cells[i].b, cells[i].c] {
                    let q = V2(dot(p, u), dot(p, v))
                    low = pointwiseMin(low, q)
                    high = pointwiseMax(high, q)
                }
            }
            let area = (high.x - low.x) * (high.y - low.y)
            if area < least * 0.999 { least = area; best = angle }
        }
        return best
    }

    /// The rectangle that gives off the cells' light: square to the cells'
    /// own edges, or along `axis` for a piece cut from a larger one, as large
    /// as an evenly lit rectangle with the same spread of light, and no
    /// larger than the cells themselves.
    private func piece(_ ids: [Int], along axis: V3? = nil) -> Piece {
        let m = moments(ids), n = normalized(meanNormal(ids))
        let t1 = normalized(cross(abs(n.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0), n)), t2 = cross(n, t1)
        // The spread of the light within the plane.
        let a = dot(t1, V3(dot(m.x, t1), dot(m.y, t1), dot(m.z, t1)))
        let b = dot(t1, V3(dot(m.x, t2), dot(m.y, t2), dot(m.z, t2)))
        let d = dot(t2, V3(dot(m.x, t2), dot(m.y, t2), dot(m.z, t2)))
        let angle = axis.map { atan2f(dot($0, t2), dot($0, t1)) } ?? squarest(ids, t1, t2)
        let co = cosf(angle), si = sinf(angle)
        let u = t1 * co + t2 * si, v = cross(n, u)
        let alongU = max(0, a * co * co + 2 * b * co * si + d * si * si)
        let alongV = max(0, a * si * si - 2 * b * co * si + d * co * co)
        // A rectangle lit evenly has a variance of a third of its half size squared.
        let found = light(ids), floor = max(1e-4, (found.area * 1e-4).squareRoot())
        var half = V2(max(floor, (3 * alongU).squareRoot()), max(floor, (3 * alongV).squareRoot()))
        var low = V2(repeating: .infinity), high = -low
        for i in ids {
            for p in [cells[i].a, cells[i].b, cells[i].c] {
                let q = V2(dot(p - m.center, u), dot(p - m.center, v))
                low = pointwiseMin(low, q)
                high = pointwiseMax(high, q)
            }
        }
        low = pointwiseMax(low, -half)
        high = pointwiseMin(high, half)
        let center = m.center + u * (0.5 * (low.x + high.x)) + v * (0.5 * (low.y + high.y))
        half = pointwiseMax(V2(repeating: floor), (high - low) * 0.5)
        let shape = EmitterShape(kind: .rectangle, center: center, u: u, v: v, half: half,
                                 tint: found.color / (4 * half.x * half.y), twoSided: open)
        return Piece(ids: ids, shape: shape, weight: m.weight, unevenness: mapped ? unevenness(ids, shape, m.weight) : 0)
    }

    /// How far the light is from even over its rectangle, zero to one: the
    /// larger of its uneven placement and its uneven colour.
    private func unevenness(_ ids: [Int], _ shape: EmitterShape, _ total: Float) -> Float {
        let side = 6
        var bins = [Float](repeating: 0, count: side * side)
        let tone = light(ids).color
        let hue = tone / max(1e-20, tone.sum())
        var colour: Float = 0
        // A few large cells would each fall in one bin and leave the rest
        // empty, so their light is laid down over the ground they cover.
        let coarse = ids.count < side * side * 16
        func bin(_ x: Float, _ half: Float) -> Int { min(side - 1, max(0, Int((x / half * 0.5 + 0.5) * Float(side)))) }
        func lay(_ point: V3, _ weight: Float) {
            let p = point - shape.center
            bins[bin(dot(p, shape.v), shape.half.y) * side + bin(dot(p, shape.u), shape.half.x)] += weight
        }
        for i in ids {
            let cell = cells[i]
            if coarse {
                let share = cell.weight / Float(Self.spread.count)
                for at in Self.spread { lay(cell.a + (cell.b - cell.a) * at.x + (cell.c - cell.a) * at.y, share) }
            } else {
                lay(cell.middle, cell.weight)
            }
            let own = cells[i].color / max(1e-20, cells[i].color.sum()), gap = own - hue
            colour += cells[i].weight * (abs(gap.x) + abs(gap.y) + abs(gap.z))
        }
        let even = total / Float(side * side)
        let placement = bins.reduce(Float(0)) { $0 + abs($1 - even) } / (2 * total)
        return max(placement, colour / (2 * total))
    }

    /// Splits a piece across one of its axes where the two sides' light
    /// differs most, in where it lies and in its colour (Otsu's threshold
    /// over the cells' weights, with the hues' distance beside the places').
    private func halves(_ piece: Piece) -> ([Int], [Int])? {
        var best: (score: Float, axis: V3, at: Float)?
        for axis in [piece.shape.u, piece.shape.v] {
            let places = piece.ids.map { dot(cells[$0].middle - piece.shape.center, axis) }
            guard let low = places.min(), let high = places.max(), high - low > 1e-6 else { continue }
            let count = 32
            var weight = [Float](repeating: 0, count: count), moment = weight
            var tone = [V3](repeating: .zero, count: count)
            for (k, i) in piece.ids.enumerated() {
                let bin = min(count - 1, Int((places[k] - low) / (high - low) * Float(count)))
                weight[bin] += cells[i].weight
                moment[bin] += cells[i].weight * places[k]
                tone[bin] += cells[i].color * cells[i].area
            }
            let total = weight.reduce(0, +), sum = moment.reduce(0, +), all = tone.reduce(V3.zero, +)
            var w: Float = 0, m: Float = 0, near = V3.zero
            for bin in 0..<(count - 1) {
                w += weight[bin]
                m += moment[bin]
                near += tone[bin]
                guard w > 0, total - w > 0 else { continue }
                let far = all - near, hue = near / max(1e-20, near.sum()) - far / max(1e-20, far.sum())
                let apart = (m / w - (sum - m) / (total - w)) / (high - low)
                let gap = apart * apart + (abs(hue.x) + abs(hue.y) + abs(hue.z)) * (abs(hue.x) + abs(hue.y) + abs(hue.z))
                let score = w * (total - w) * gap
                if score > (best?.score ?? 0) { best = (score, axis, low + (high - low) * Float(bin + 1) / Float(count)) }
            }
        }
        guard let best else { return nil }
        var low = [Int](), high = [Int]()
        for i in piece.ids {
            if dot(cells[i].middle - piece.shape.center, best.axis) < best.at { low.append(i) } else { high.append(i) }
        }
        return low.isEmpty || high.isEmpty ? nil : (low, high)
    }

    // MARK: Curved surfaces

    /// A sphere of the surface's own area at its centre, or a tube along it
    /// when it is some two and a half times longer than it is wide.
    private func rounded(_ ids: [Int]) -> EmitterShape {
        var found = light(ids)
        if open { found.area *= 2; found.color *= 2 }
        let m = moments(ids)
        let (values, axes) = Self.principal(m.x, m.y, m.z)
        if values.x > 6 * max(values.y, 1e-12) {
            let length = (12 * values.x).squareRoot(), radius = found.area / (2 * .pi * length)
            let axis = axes.0, side = normalized(cross(abs(axis.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0), axis))
            return EmitterShape(kind: .tube, center: m.center, u: axis, v: side, half: V2(length * 0.5, radius),
                                tint: found.color / found.area)
        }
        let radius = (found.area / (4 * .pi)).squareRoot()
        return EmitterShape(kind: .sphere, center: m.center, u: V3(1, 0, 0), v: V3(0, 1, 0), half: V2(radius, radius),
                            tint: found.color / found.area)
    }

    /// Eigenvalues, largest first, and their axes, by Jacobi rotations.
    static func principal(_ x: V3, _ y: V3, _ z: V3) -> (V3, (V3, V3, V3)) {
        var a = [[x.x, x.y, x.z], [x.y, y.y, y.z], [x.z, y.z, z.z]]
        var e: [[Float]] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        for _ in 0..<12 {
            for (p, q) in [(0, 1), (0, 2), (1, 2)] where abs(a[p][q]) > 1e-20 {
                let theta = 0.5 * atan2f(2 * a[p][q], a[q][q] - a[p][p]), c = cosf(theta), s = sinf(theta)
                for k in 0..<3 {
                    let kp = a[k][p], kq = a[k][q]
                    a[k][p] = c * kp - s * kq
                    a[k][q] = s * kp + c * kq
                }
                for k in 0..<3 {
                    let pk = a[p][k], qk = a[q][k]
                    a[p][k] = c * pk - s * qk
                    a[q][k] = s * pk + c * qk
                }
                for k in 0..<3 {
                    let kp = e[k][p], kq = e[k][q]
                    e[k][p] = c * kp - s * kq
                    e[k][q] = s * kp + c * kq
                }
            }
        }
        let order = [0, 1, 2].sorted { a[$0][$0] > a[$1][$1] }
        func axis(_ i: Int) -> V3 { normalized(V3(e[0][i], e[1][i], e[2][i])) }
        return (V3(a[order[0]][order[0]], a[order[1]][order[1]], a[order[2]][order[2]]),
                (axis(order[0]), axis(order[1]), axis(order[2])))
    }
}

/// Fits are kept by mesh, map and scale, so a still emitter is fitted once
/// and one whose colour or strength is animated is never fitted again. A
/// mesh that deforms is a new mesh each frame and is fitted each frame.
final class EmitterFitCache: @unchecked Sendable {
    static let shared = EmitterFitCache()

    private struct Key: Hashable {
        let mesh: ObjectIdentifier
        let map: ObjectIdentifier?
        let scale: V3
        let box: BoxBlend?
    }
    private struct Entry {
        // Keeping the assets alive keeps their identities from being reused.
        let mesh: Mesh
        let map: Texture2D?
        let shapes: [EmitterShape]
        var used: Int
    }

    private let lock = NSLock()
    private var entries = [Key: Entry]()
    private var generation = 0

    func shapes(_ mesh: Mesh, scale: V3, map: Texture2D?, box: BoxBlend? = nil) -> [EmitterShape] {
        // Without a map the projection makes no difference to the light.
        let box = map == nil ? nil : box
        let key = Key(mesh: ObjectIdentifier(mesh), map: map.map(ObjectIdentifier.init), scale: scale, box: box)
        lock.lock()
        if var entry = entries[key] {
            entry.used = generation
            entries[key] = entry
            lock.unlock()
            return entry.shapes
        }
        lock.unlock()
        let shapes = EmitterFit(mesh, scale: scale, map: map, box: box).shapes
        lock.lock()
        entries[key] = Entry(mesh: mesh, map: map, shapes: shapes, used: generation)
        lock.unlock()
        return shapes
    }

    /// Called once per list of lights. Drops what the last few lists did not use.
    func turn() {
        lock.lock()
        generation += 1
        if generation % 16 == 0 { entries = entries.filter { generation - $0.value.used <= 32 } }
        lock.unlock()
    }
}
