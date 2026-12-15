import Foundation

/// Every emitting surface of a scene as a list of patches, each drawn in
/// proportion to the light it gives off, so a small bright panel is found as
/// reliably as a lamp. Both path tracers sample from this one list.
///
/// A plain emitter contributes one patch per triangle. A triangle under an
/// emission map is divided into a regular grid of smaller triangles, each
/// weighted by the map there, so the lit strokes of a sign are sampled and
/// its dark backing is not.
struct RayEmitters: Sendable {
    struct Patch: Sendable {
        /// Draw, triangle within its mesh, and cell within the triangle.
        var draw, triangle, cell: UInt32
        /// World area of the whole triangle.
        var area: Float
        /// Running sum of patch weights, for a binary search.
        var cumulative: Float
    }

    /// Where one draw's densities start and how finely its triangles are
    /// divided. `first` is negative for a draw that emits nothing.
    struct Table: Sendable {
        var first: Int32 = -1
        var divisions: Int32 = 1

        var stride: Int { divisions == 1 ? 1 : 2 * Int(divisions) * Int(divisions) }
    }

    /// Finest division of one edge, and the most cells one draw may hold.
    static let finest = 64, budget = 1 << 20

    private(set) var patches = [Patch]()
    private(set) var tables: [Table]
    /// Luminance emitted per unit area by each cell. A point's probability
    /// per unit area is its cell's density over `total`.
    private(set) var densities = [Float]()
    private(set) var total: Float = 0

    init(_ draws: [Draw]) {
        tables = [Table](repeating: Table(), count: draws.count)
        for (index, draw) in draws.enumerated() where draw.material.emission != .zero {
            if let map = draw.material.emissionMap { add(draw, index, map) } else { add(draw, index) }
        }
    }

    private static func area(_ draw: Draw, _ i: Int) -> Float {
        let mesh = draw.mesh
        let a = mesh.vertices[Int(mesh.indices[i])].position
        let b = mesh.vertices[Int(mesh.indices[i + 1])].position
        let c = mesh.vertices[Int(mesh.indices[i + 2])].position
        return 0.5 * length(cross((b - a) * draw.scale, (c - a) * draw.scale))
    }

    private mutating func add(_ draw: Draw, _ index: Int) {
        let luminance = rayLuminance(draw.material.emission)
        tables[index] = Table(first: Int32(densities.count), divisions: 1)
        for i in stride(from: 0, to: draw.mesh.indices.count, by: 3) {
            densities.append(luminance)
            let area = Self.area(draw, i), weight = area * luminance
            guard weight > 0 else { continue }
            total += weight
            patches.append(Patch(draw: UInt32(index), triangle: UInt32(i / 3), cell: 0, area: area, cumulative: total))
        }
    }

    /// Texels spanned by the longest edge of a triangle, in map space.
    static func extent(_ uv: (V2, V2, V2), size: V2) -> Float {
        let e1 = (uv.1 - uv.0) * size, e2 = (uv.2 - uv.0) * size, e3 = e2 - e1
        return max((e1 * e1).sum(), (e2 * e2).sum(), (e3 * e3).sum()).squareRoot()
    }

    static func corners(_ mesh: Mesh, _ i: Int) -> (V2, V2, V2) {
        (mesh.vertices[Int(mesh.indices[i])].uv, mesh.vertices[Int(mesh.indices[i + 1])].uv,
         mesh.vertices[Int(mesh.indices[i + 2])].uv)
    }

    /// How finely a mapped mesh's triangles are divided: cells about eight
    /// texels across, within `finest` and a budget of `budget` cells.
    static func divisions(_ mesh: Mesh, _ map: Texture2D, finest: Int = finest, budget: Int = budget) -> Int {
        let triangles = mesh.indices.count / 3
        guard triangles > 0 else { return 1 }
        let size = V2(Float(map.levels[0].width), Float(map.levels[0].height))
        var widest: Float = 0
        for i in stride(from: 0, to: mesh.indices.count, by: 3) { widest = max(widest, extent(corners(mesh, i), size: size)) }
        let wanted = widest.isFinite ? Int((widest / 8).rounded(.up)) : 1
        let affordable = Int(Float(budget / (2 * triangles)).squareRoot())
        return max(1, min(finest, wanted, affordable))
    }

    /// The map's mean over one cell of a triangle with the given corners.
    /// A wider footprint at the middle picks up light that filtering spreads
    /// in from next door; three inner points weigh the cell.
    static func mean(_ map: Texture2D, _ uv: (V2, V2, V2), cell: Int, divisions n: Int, lod: Float) -> V3 {
        let points = corners(cell, divisions: n)
        func place(_ p: V2) -> V2 { uv.0 * (1 - p.x - p.y) + uv.1 * p.x + uv.2 * p.y }
        let middle = (points.0 + points.1 + points.2) / 3
        var light = map.sample(place(middle), lod: lod + 1)
        for corner in [points.0, points.1, points.2] { light += map.sample(place((middle + corner) * 0.5), lod: lod) }
        return V3(max(0, light.x), max(0, light.y), max(0, light.z)) * 0.25
    }

    private mutating func add(_ draw: Draw, _ index: Int, _ map: Texture2D) {
        let mesh = draw.mesh, triangles = mesh.indices.count / 3
        guard triangles > 0 else { return }
        let size = V2(Float(map.levels[0].width), Float(map.levels[0].height))
        let n = Self.divisions(mesh, map)
        let table = Table(first: Int32(densities.count), divisions: Int32(n))
        tables[index] = table
        let factor = draw.material.emission, share = 1 / Float(n * n)
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let uv = Self.corners(mesh, i), area = Self.area(draw, i)
            let lod = log2f(max(1, Self.extent(uv, size: size) / Float(n)))
            let start = densities.count
            densities.append(contentsOf: repeatElement(0, count: table.stride))
            for cell in 0..<table.stride where Self.exists(cell, divisions: n) {
                let density = rayLuminance(factor * Self.mean(map, uv, cell: cell, divisions: n, lod: lod))
                guard density > 0, density.isFinite else { continue }
                densities[start + cell] = density
                let weight = area * share * density
                guard weight > 0 else { continue }
                total += weight
                patches.append(Patch(draw: UInt32(index), triangle: UInt32(i / 3), cell: UInt32(cell), area: area,
                                     cumulative: total))
            }
        }
    }

    /// Cells are numbered (row × n + column) × 2, plus one for the upper
    /// triangle of that grid square. Column counts along the second corner's
    /// weight and row along the third's.
    static func exists(_ cell: Int, divisions n: Int) -> Bool {
        if n == 1 { return cell == 0 }
        let square = cell / 2, row = square / n, column = square % n
        return row + column <= n - 1 - (cell & 1)
    }

    /// The cell's three corners as (second, third) corner weights.
    static func corners(_ cell: Int, divisions n: Int) -> (V2, V2, V2) {
        let square = cell / 2, base = V2(Float(square % n), Float(square / n)), scale = 1 / Float(n)
        if cell & 1 == 0 { return (base * scale, (base + V2(1, 0)) * scale, (base + V2(0, 1)) * scale) }
        return ((base + V2(1, 1)) * scale, (base + V2(0, 1)) * scale, (base + V2(1, 0)) * scale)
    }

    /// The cell holding a point given by its (second, third) corner weights.
    static func cell(_ weights: V2, divisions n: Int) -> Int {
        if n == 1 { return 0 }
        let scaled = weights * Float(n)
        let column = min(n - 1, max(0, Int(scaled.x))), row = min(n - 1 - column, max(0, Int(scaled.y)))
        let upper = (scaled.x - Float(column)) + (scaled.y - Float(row)) > 1 && row + column <= n - 2
        return (row * n + column) * 2 + (upper ? 1 : 0)
    }

    /// A uniform point of a cell from a uniform point (s, t) of a triangle.
    static func point(_ cell: Int, divisions n: Int, _ local: V2) -> V2 {
        let square = cell / 2, base = V2(Float(square % n), Float(square / n))
        let offset = cell & 1 == 0 ? local : V2(repeating: 1) - local
        return (base + offset) / Float(n)
    }

    /// Luminance per unit area the list assigns to a point of a triangle.
    func density(draw: Int, triangle: Int, weights: V2) -> Float {
        let table = tables[draw]
        guard table.first >= 0 else { return 0 }
        return densities[Int(table.first) + triangle * table.stride + Self.cell(weights, divisions: Int(table.divisions))]
    }

    /// The patch a uniform variate selects.
    func pick(_ variate: Float) -> Patch {
        let key = variate * total
        var low = 0, high = patches.count - 1
        while low < high {
            let mid = (low + high) / 2
            if key < patches[mid].cumulative { high = mid } else { low = mid + 1 }
        }
        return patches[low]
    }
}
