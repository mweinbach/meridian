import Foundation

/// Breakable masonry in the local XY plane of a solid cube. Rows start at the
/// foundation (-Y); changing the bond pattern lays a new, undamaged wall.
public struct Fracture: Codable, Sendable, Equatable {
    public var columns: Int { didSet { if columns != oldValue { damage = nil } } }
    public var rows: Int { didSet { if rows != oldValue { damage = nil } } }
    /// Energy needed to break one block at the epicenter; density is in kg/m³.
    public var strength, density: Float
    /// Normalized damage in row-major order. One means released, nil means pristine.
    public private(set) var damage: [Float]?

    public init(columns: Int = 8, rows: Int = 5, strength: Float = 1, density: Float = 500) {
        self.columns = columns
        self.rows = rows
        self.strength = strength
        self.density = density
    }

    public var isDamaged: Bool { damage != nil }

    public var isValid: Bool {
        guard MasonryGrid.valid(columns, rows), (0.001...1e6).contains(strength),
              (0.001...1e6).contains(density) else { return false }
        guard let damage else { return true }
        guard damage.count == columns * rows, damage.contains(where: { $0 > 0 }) else { return false }
        let grid = MasonryGrid(columns, rows)
        return damage.indices.allSatisfy { i in
            (0...1).contains(damage[i]) && (damage[i] == 1 || grid.supported(i, by: damage))
        }
    }

    /// Only copy the damage buffer once we know a block changed. A new hole can
    /// sever load paths above it; walk bottom-up so that collapse propagates in
    /// the same event, without dependence on dictionary or solver traversal order.
    mutating func strike(point: D3, scale: D3, radius: Double, energy: Float) -> [Release]? {
        let grid = MasonryGrid(columns, rows)
        var changed: [Float]?
        var released: [Release] = []
        let radius2 = radius * radius
        for i in 0..<(rows * columns) {
            let old = damage?[i] ?? 0
            if old == 1 { continue }
            let block = grid.block(i)
            let d = block.distanceSquared(to: point, scale: scale)
            if d > 0 && d >= radius2 { continue }
            let weight = d == 0 ? Float(1) : Float(1 - d / radius2)
            let dose = energy * weight * weight
            let value = min(1, old + dose / strength)
            if value == old { continue }
            if changed == nil { changed = damage ?? [Float](repeating: 0, count: rows * columns) }
            changed![i] = value
            if value == 1 { released.append(Release(index: i, energy: dose)) }
        }
        guard changed != nil else { return nil }
        if !released.isEmpty {
            for i in columns..<(rows * columns) where changed![i] < 1 && !grid.supported(i, by: changed!) {
                changed![i] = 1
                released.append(Release(index: i, energy: 0))
            }
        }
        damage = changed
        return released
    }

    struct Release {
        let index: Int
        let energy: Float
    }
}

/// A released body retains its source texture chart, not a reference to the
/// parent entity. Removing or relaying the wall cannot change the rubble.
struct FractureFragment: Codable, Sendable, Equatable {
    let columns, rows, index: Int
    let wallScale: V3
    /// Nil for a whole brick. A crushing blow cleaves along its longer axis.
    let secondHalf: Bool?

    var block: MasonryGrid.Block {
        let brick = MasonryGrid(columns, rows).block(index)
        guard let secondHalf else { return brick }
        let size = V3(brick.size) * wallScale
        let axis = size.x >= size.y ? 0 : 1
        let cut = brick.low[axis] + brick.size[axis] * (0.41 + Double(masonryNoise(index)) * 0.18)
        var low = brick.low, high = brick.high
        if secondHalf { low[axis] = cut } else { high[axis] = cut }
        return MasonryGrid.Block(low: low, high: high)
    }

    var isValid: Bool {
        MasonryGrid.valid(columns, rows) && (0..<(columns * rows)).contains(index)
            && (0..<3).allSatisfy { (0.000001...1e9).contains(wallScale[$0]) }
    }
}

/// All consumers use the same staggered joints, including the two cut end blocks.
struct MasonryGrid {
    let columns, rows: Int

    init(_ columns: Int, _ rows: Int) {
        self.columns = columns
        self.rows = rows
    }

    static func valid(_ columns: Int, _ rows: Int) -> Bool {
        (1...32).contains(columns) && (1...32).contains(rows) && columns * rows <= 512
    }

    struct Block {
        let low, high: D3
        var center: D3 { (low + high) * 0.5 }
        var size: D3 { high - low }

        func distanceSquared(to point: D3, scale: D3) -> Double {
            let a = low * scale - point, b = point - high * scale
            let d = D3(max(0, a.x, b.x), max(0, a.y, b.y), max(0, a.z, b.z))
            return (d * d).sum()
        }
    }

    static let whole = Block(low: D3(repeating: -0.5), high: D3(repeating: 0.5))

    func block(_ i: Int) -> Block {
        let row = i / columns, column = i % columns
        let stagger = row.isMultiple(of: 2) ? -0.25 : 0.25
        let left = column == 0 ? -0.5 : (Double(column) + stagger) / Double(columns) - 0.5
        let right = column + 1 == columns ? 0.5 : (Double(column + 1) + stagger) / Double(columns) - 0.5
        let bottom = Double(row) / Double(rows) - 0.5
        let top = Double(row + 1) / Double(rows) - 0.5
        return Block(low: D3(left, bottom, -0.5), high: D3(right, top, 0.5))
    }

    /// A block bears on the one or two bricks with positive overlap below it.
    /// Edge contact alone (a neighboring column) cannot hold up a floating slab.
    func supported(_ i: Int, by damage: [Float]) -> Bool {
        if i < columns || damage[i - columns] < 1 { return true }
        let offset = (i / columns).isMultiple(of: 2) ? -1 : 1
        return (0..<columns).contains(i % columns + offset) && damage[i - columns + offset] < 1
    }
}

/// Invisible world-space collision proxies. Join adjacent bricks into runs, and
/// merge full courses vertically; consecutive staggered partial runs never align.
func fractureColliders(_ entity: Entity) -> [Entity] {
    guard let wall = entity.fracture else { return [entity] }
    var proxy = entity
    proxy.fracture = nil
    proxy.hidden = true
    guard let damage = wall.damage, damage.contains(1) else { return [proxy] }
    let grid = MasonryGrid(wall.columns, wall.rows)
    let basis = Basis(entity), scale = D3(entity.scale)
    var result: [Entity] = []
    var i = 0
    while i < damage.count {
        if damage[i] == 1 { i += 1; continue }
        let start = i
        let end = (i / wall.columns + 1) * wall.columns
        while i < end && damage[i] < 1 { i += 1 }
        if i - start == wall.columns {
            while i < damage.count && !damage[i..<(i + wall.columns)].contains(1) { i += wall.columns }
        }
        let run = MasonryGrid.Block(low: grid.block(start).low, high: grid.block(i - 1).high)
        proxy.position = entity.position + basis.rotate(run.center * scale)
        proxy.scale = V3(run.size * scale)
        result.append(proxy)
    }
    return result
}
