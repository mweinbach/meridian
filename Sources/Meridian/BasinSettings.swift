import Foundation

/// A rectangular bed edit in local XZ metres. Height is absolute in local
/// Y. A high patch behaves as a levee until the water overtops it.
public struct BasinPatch: Codable, Equatable, Sendable {
    public var center, size: V2
    public var height: Float

    public init(center: V2, size: V2, height: Float) {
        self.center = center
        self.size = size
        self.height = height
    }

    var isValid: Bool {
        abs(center.x) <= 1e6 && abs(center.y) <= 1e6 &&
        size.x > 0 && size.x <= 1e6 && size.y > 0 && size.y <= 1e6 && abs(height) <= 1000
    }
}

/// A closed basin centered at the entity origin. Cell (0,0) is at the
/// negative X,Z corner. Each row runs toward +X and rows advance toward +Z.
public struct BasinSettings: Codable, Equatable, Sendable {
    public var columns, rows: Int
    public var cellSize, level: Float
    public var fillMin, fillMax: V2
    public var initialVelocity: V2
    public var bed: [Float]?
    /// Applied in order to the bed, or to a flat bed at zero if omitted.
    public var patches: [BasinPatch]
    /// Manning roughness coefficient in s/m^(1/3). Zero disables bed drag.
    public var friction: Float
    /// Use slope-limited reconstruction and two-stage transport for
    /// better preservation of shallow ripples. The grid stays unchanged.
    public var highResolution: Bool
    /// Fraction of interfacial work available to make new bubble area.
    /// The tracer never contributes to the conserved water mass.
    public var aeration, foamHalfLife: Float
    /// Upper bound on the share of lost hydraulic energy that can lift
    /// discrete drops. Airborne water is removed from the grid until landing.
    public var spray: Float

    public init(columns: Int = 64, rows: Int = 32, cellSize: Float = 0.125, level: Float = 0.5,
                fillMin: V2 = .zero, fillMax: V2 = V2(repeating: 1), initialVelocity: V2 = .zero,
                bed: [Float]? = nil, patches: [BasinPatch] = [], friction: Float = 0.025,
                highResolution: Bool = false, aeration: Float = 0.003, foamHalfLife: Float = 0.65,
                spray: Float = 0) {
        self.columns = columns
        self.rows = rows
        self.cellSize = cellSize
        self.level = level
        self.fillMin = fillMin
        self.fillMax = fillMax
        self.initialVelocity = initialVelocity
        self.bed = bed
        self.patches = patches
        self.friction = friction
        self.highResolution = highResolution
        self.aeration = aeration
        self.foamHalfLife = foamHalfLife
        self.spray = spray
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        columns = try c.decodeIfPresent(Int.self, forKey: .columns) ?? columns
        rows = try c.decodeIfPresent(Int.self, forKey: .rows) ?? rows
        cellSize = try c.decodeIfPresent(Float.self, forKey: .cellSize) ?? cellSize
        level = try c.decodeIfPresent(Float.self, forKey: .level) ?? level
        fillMin = try c.decodeIfPresent(V2.self, forKey: .fillMin) ?? fillMin
        fillMax = try c.decodeIfPresent(V2.self, forKey: .fillMax) ?? fillMax
        initialVelocity = try c.decodeIfPresent(V2.self, forKey: .initialVelocity) ?? initialVelocity
        bed = try c.decodeIfPresent([Float].self, forKey: .bed)
        patches = try c.decodeIfPresent([BasinPatch].self, forKey: .patches) ?? []
        friction = try c.decodeIfPresent(Float.self, forKey: .friction) ?? friction
        highResolution = try c.decodeIfPresent(Bool.self, forKey: .highResolution) ?? highResolution
        aeration = try c.decodeIfPresent(Float.self, forKey: .aeration) ?? aeration
        foamHalfLife = try c.decodeIfPresent(Float.self, forKey: .foamHalfLife) ?? foamHalfLife
        spray = try c.decodeIfPresent(Float.self, forKey: .spray) ?? spray
    }

    public var size: V2 { V2(Float(columns), Float(rows)) * cellSize }

    public func center(column: Int, row: Int) -> V2 {
        V2(Float(column) + 0.5 - 0.5 * Float(columns), Float(row) + 0.5 - 0.5 * Float(rows)) * cellSize
    }

    /// Transport quality and drag can change on an existing moving fluid.
    public func matchesSeed(of other: BasinSettings) -> Bool {
        var prior = self
        prior.friction = other.friction
        prior.highResolution = other.highResolution
        prior.aeration = other.aeration
        prior.foamHalfLife = other.foamHalfLife
        prior.spray = other.spray
        return prior == other
    }

    var validGrid: Bool {
        (2...512).contains(columns) && (2...512).contains(rows) && columns * rows <= 65_536 &&
        (0.05...100).contains(cellSize) && (0...1).contains(friction) && (0...1).contains(aeration)
            && (0.01...60).contains(foamHalfLife) && (0...1).contains(spray)
    }

    /// Why `isValid` is false, in words, or nil. Only for error messages.
    var fault: String? {
        if isValid { return nil }
        guard (2...512).contains(columns), (2...512).contains(rows) else {
            return "basin is \(columns) columns by \(rows) rows; each must be 2...512, with at most 65536 cells. "
                + "Raise cellSize to cover the same area with fewer cells"
        }
        guard columns * rows <= 65_536 else {
            return "basin has \(columns * rows) cells; columns × rows must be at most 65536, such as 256 × 256. "
                + "Raise cellSize to cover the same area with fewer cells"
        }
        guard (0.05...100).contains(cellSize) else { return "basin cellSize is \(cellSize) m; use 0.05...100 m" }
        guard (0...1).contains(friction) else { return "basin friction must be 0...1" }
        guard (0...1).contains(aeration) else { return "basin aeration must be 0...1" }
        guard (0.01...60).contains(foamHalfLife) else { return "basin foamHalfLife must be 0.01...60 s" }
        guard (0...1).contains(spray) else { return "basin spray must be 0...1" }
        guard abs(level) <= 1000 else { return "basin level must be within ±1000 m" }
        guard patches.count <= 256 else { return "basin takes at most 256 patches" }
        guard patches.allSatisfy(\.isValid) else { return "basin patches need a size above 0 and center, size and height within limits" }
        guard (initialVelocity * initialVelocity).sum() <= 10_000 else { return "basin initialVelocity must be at most 100 m/s" }
        guard fillMin.x >= 0, fillMax.x <= 1, fillMin.x < fillMax.x, fillMin.y >= 0, fillMax.y <= 1, fillMin.y < fillMax.y else {
            return "basin fillMin and fillMax are fractions in 0...1 with fillMin below fillMax on each axis"
        }
        if let bed, bed.count != columns * rows { return "basin bed has \(bed.count) heights; it needs columns × rows = \(columns * rows)" }
        if let bed, !bed.allSatisfy({ abs($0) <= 1000 }) { return "basin bed heights must be within ±1000 m" }
        return "basin water would be over 100 m deep somewhere in the fill region"
    }

    public var isValid: Bool {
        guard validGrid, abs(level) <= 1000, patches.count <= 256, patches.allSatisfy(\.isValid),
              (initialVelocity * initialVelocity).sum() <= 10_000,
              fillMin.x >= 0, fillMax.x <= 1, fillMin.x < fillMax.x,
              fillMin.y >= 0, fillMax.y <= 1, fillMin.y < fillMax.y else { return false }
        if let bed {
            guard bed.count == columns * rows, bed.allSatisfy({ abs($0) <= 1000 }) else { return false }
        }
        // Avoid scanning the fill region if no cell can exceed the limit.
        if level - (bed?.min() ?? 0) <= 100 && patches.allSatisfy({ level - $0.height <= 100 }) { return true }
        let heights = resolvedBed()
        for row in filledRows {
            for column in filledColumns where level - heights[column + row * columns] > 100 { return false }
        }
        return true
    }

    private func filledRange(_ lower: Float, _ upper: Float, _ count: Int) -> Range<Int> {
        Int(ceilf(lower * Float(count) - 0.5))..<Int(ceilf(upper * Float(count) - 0.5))
    }

    var filledColumns: Range<Int> { filledRange(fillMin.x, fillMax.x, columns) }
    var filledRows: Range<Int> { filledRange(fillMin.y, fillMax.y, rows) }

    func resolvedBed() -> [Float] {
        var result = bed ?? Array(repeating: 0, count: columns * rows)
        // Evaluate only the footprint of each patch. Half-open ranges make
        // neighboring patches meet even on a line of cell centers.
        func edge(_ x: Float, _ count: Int) -> Int {
            min(count, max(0, Int(ceilf(x / cellSize + 0.5 * Float(count) - 0.5))))
        }
        for patch in patches {
            let first = patch.center - patch.size * 0.5
            let last = patch.center + patch.size * 0.5
            let xs = edge(first.x, columns)..<edge(last.x, columns)
            for z in edge(first.y, rows)..<edge(last.y, rows) {
                for x in xs { result[z * columns + x] = patch.height }
            }
        }
        return result
    }
}
