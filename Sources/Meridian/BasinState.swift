import Foundation

public struct BasinSample: Codable, Equatable, Sendable {
    public let bed, depth, elevation: Float
    public let velocity: V2
    public let foam: Float
}

/// Momentum is in local XZ axes, in kg·m/s. Energy includes translation
/// and gravitational potential relative to the local Y = 0 datum.
public struct BasinReport: Codable, Equatable, Sendable {
    /// Filled by the scene probe. A standalone solver has no world clock.
    public internal(set) var tick: Int? = nil
    public let volume, mass, energy: Double
    public let momentum: SIMD2<Double>
    public let wetCells, substeps: Int
    public let maxDepth, peakSpeed: Float
    public let airVolume: Double
    /// Water aloft is included in total volume, momentum and energy.
    public let airborneVolume: Double
    public let droplets: Int
    /// Joules converted to heat over the last tick. Omitted if inactive.
    public let viscousHeat: Double?
}

/// The finite-volume state stores depth in metres and the depth-integrated
/// X and Z fluxes in m²/s. The same cell averages feed rendering and probes.
public struct BasinState: Codable, Equatable, Sendable {
    /// Keep residual volume below the wetting threshold, but suppress its
    /// poorly conditioned velocity and omit it from the visible surface.
    public static let dryDepth: Float = 0.00001
    static let maximumSpeed: Float = 1024
    public private(set) var cells: [V3] = []
    public private(set) var bed: [Float] = []
    public private(set) var substeps = 0
    /// Hydraulic loss in joules, excluding viscous heat, edits, pours,
    /// airborne launch work and the preceding hull impulse.
    public private(set) var dissipatedEnergy: Double?
    public private(set) var viscousHeat: Double?
    /// Equivalent column of dispersed gas in metres, not water depth.
    public private(set) var airDepth: [Float]?
    /// Highest recently exposed depth and seconds since contact, indexed
    /// like cells. A resting lake needs no extra storage until it recedes.
    var watermarks: [V2]?
    var hullMarks: [String: BasinHullMark]?
    var flight: BasinSpray?
    private(set) var landings: [BasinSpray.Landing]?
    private let columns: Int
    private let cellSize: Float
    // A cache, never authoritative save data. A decoded state determines
    // equilibrium from its conserved fields before the first solve.
    private var resting: Bool?
    private(set) var excitation: BasinExcitation?
    private enum CodingKeys: String, CodingKey {
        case columns, cellSize, cells, bed, substeps, dissipatedEnergy, viscousHeat, airDepth, watermarks, hullMarks, flight, landings
    }

    public static func == (lhs: BasinState, rhs: BasinState) -> Bool {
        lhs.columns == rhs.columns && lhs.cellSize == rhs.cellSize && lhs.substeps == rhs.substeps &&
        lhs.cells == rhs.cells && lhs.bed == rhs.bed && lhs.dissipatedEnergy == rhs.dissipatedEnergy &&
        lhs.viscousHeat == rhs.viscousHeat && lhs.airDepth == rhs.airDepth &&
        lhs.watermarks == rhs.watermarks && lhs.hullMarks == rhs.hullMarks &&
        lhs.flight == rhs.flight && lhs.landings == rhs.landings
    }

    public init(settings s: BasinSettings) {
        columns = s.columns
        cellSize = s.cellSize
        guard s.isValid else { return }
        bed = s.resolvedBed()
        cells = Array(repeating: .zero, count: bed.count)
        let velocity = s.initialVelocity
        for row in s.filledRows {
            for column in s.filledColumns {
                let i = column + row * columns
                let depth = max(0, s.level - bed[i])
                cells[i] = depth > Self.dryDepth ? V3(depth, depth * velocity.x, depth * velocity.y) : V3(depth, 0, 0)
            }
        }
    }

    func compatible(_ s: BasinSettings) -> Bool {
        s.validGrid && columns == s.columns && cellSize == s.cellSize &&
        cells.count == s.columns * s.rows && bed.count == cells.count && (airDepth?.count ?? cells.count) == cells.count &&
        (watermarks?.count ?? cells.count) == cells.count
    }

    /// Check a decoded standalone state against its matching scene settings.
    public func valid(for s: BasinSettings) -> Bool {
        guard compatible(s), s.isValid, bed == s.resolvedBed(),
              (0...BasinStepper.maximumSteps).contains(substeps) else { return false }
        if let dissipatedEnergy, !dissipatedEnergy.isFinite || dissipatedEnergy < 0 { return false }
        if let viscousHeat, !viscousHeat.isFinite || viscousHeat < 0 { return false }
        if let flight, flight.drops.count > BasinSpray.capacity || !flight.drops.allSatisfy({ $0.valid(s.size * 0.5) }) { return false }
        if let landings {
            guard landings.count <= BasinSpray.capacity, landings.allSatisfy({ $0.valid(s) }),
                  let dissipatedEnergy, landings.reduce(0.0, { $0 + $1.energy }) <= dissipatedEnergy else { return false }
        }
        if let airDepth, !cells.indices.allSatisfy({ (0...max(0, cells[$0].x)).contains(airDepth[$0]) }) { return false }
        guard validWatermarks else { return false }
        return cells.allSatisfy { q in
            guard q.x >= 0 && q.x <= 6_553_600 else { return false }
            if q.x <= Self.dryDepth { return q.y == 0 && q.z == 0 }
            return max(abs(q.y), abs(q.z)) <= q.x * Self.maximumSpeed && q.y.isFinite && q.z.isFinite
        }
    }

    /// False means the cell averages are unchanged and the renderer can
    /// retain its mesh. A slope at zero gravity does not qualify as a lake
    /// at rest, so restoring gravity always releases a suspended dam.
    @discardableResult public mutating func step(settings s: BasinSettings, physics: WorldPhysics = WorldPhysics(),
                                                 wind: V3 = .zero) -> Bool {
        guard compatible(s), physics.isValid, length(wind) <= 1024 else { return false }
        landings = nil
        viscousHeat = nil
        if let count = flight?.drops.count, count > 0 {
            let impacts = flight!.advance(&cells, bed: bed, grid: s, world: physics, wind: wind)
            if !impacts.isEmpty { landings = impacts }
            if flight!.drops.count != count { resting = false }
        }
        if resting == nil { resting = isLevel() }
        if resting != true || watermarks != nil { recordWatermarks(resting:resting == true) }
        if resting == true {
            substeps = 0
            dissipatedEnergy = nil
            excitation = nil
            guard let air = airDepth else { return false }
            airDepth = nil
            airDepth = BasinFoam.decaying(air, halfLife: s.foamHalfLife)
            return true
        }
        let solver = BasinStepper(s, gravity: Float(physics.gravity))
        let initial = energyDensitySum(physics.gravity)
        var air = airDepth ?? []
        airDepth = nil
        let accepted = solver.advance(&cells, bed: bed, air: &air, kinematicViscosity: physics.kinematicViscosity)
        substeps = accepted.steps
        let loss = initial - energyDensitySum(physics.gravity)
        // Heat cannot be spent a second time on spray, bubbles or sound.
        let heat = min(accepted.heat, max(0, loss))
        if heat > 0 { viscousHeat = heat * Double(cellSize) * Double(cellSize) * physics.waterDensity }
        var work = max(0, loss - heat) * Double(cellSize) * Double(cellSize) * physics.waterDensity
        if s.spray > 0, work > 0 {
            if flight == nil { flight = BasinSpray() }
            work -= flight!.launch(&cells, bed: bed, grid: s, world: physics, energy: work)
        }
        dissipatedEnergy = work + (landings?.reduce(0.0) { $0 + $1.energy } ?? 0)
        let changed = !air.isEmpty
        excitation = BasinFoam.produce(in: &air, cells: cells, bed: bed, energy: dissipatedEnergy ?? 0,
                                       settings: s, physics: physics, landings: landings)
        airDepth = air.isEmpty ? nil : air
        return substeps > 0 || landings != nil || changed || airDepth != nil
    }

    private func energyDensitySum(_ gravity: Double) -> Double {
        var energy = 0.0
        for i in cells.indices where cells[i].x > 0 {
            let q = cells[i], h = Double(q.x), u = Double(q.y), v = Double(q.z)
            energy += (u*u + v*v) * 0.5 / h + gravity * h * (Double(bed[i]) + 0.5 * h)
        }
        return energy
    }

    private func isLevel() -> Bool {
        func balanced(_ i: Int, _ j: Int) -> Bool {
            let step = bed[j] - bed[i]
            let a = max(0, cells[i].x - max(0, step))
            let b = max(0, cells[j].x + min(0, step))
            return abs(a - b) <= 2 * Float.ulpOfOne * max(cells[i].x, cells[j].x)
        }
        for i in cells.indices {
            if cells[i].y != 0 || cells[i].z != 0 { return false }
            if i % columns != 0 && !balanced(i - 1, i) { return false }
            if i >= columns && !balanced(i - columns, i) { return false }
        }
        return true
    }

    /// Sample the containing cell. Interpolating across a bank would smear
    /// the elevation and manufacture water on the wrong side of a barrier.
    public func sample(at point: V2, settings s: BasinSettings) -> BasinSample? {
        guard compatible(s), let index = cellIndex(at: point, settings: s) else { return nil }
        let q = cells[index], y = bed[index]
        return BasinSample(bed: y, depth: q.x, elevation: y + q.x,
                           velocity: q.x > Self.dryDepth ? V2(q.y, q.z) / q.x : .zero,
                           foam: BasinFoam.coverage(airDepth?[index] ?? 0))
    }

    public func report(settings s: BasinSettings, physics: WorldPhysics = WorldPhysics()) -> BasinReport {
        var depth = 0.0, energy = 0.0, momentum = SIMD2<Double>.zero
        var wet = 0, maximum: Float = 0, speedSquared: Float = 0
        if compatible(s) {
            for i in cells.indices {
                let q = cells[i]
                guard q.x > 0 else { continue }
                let h = Double(q.x), flux = SIMD2(Double(q.y), Double(q.z))
                depth += h
                maximum = max(maximum, q.x)
                momentum += flux
                if q.x > Self.dryDepth {
                    wet += 1
                    speedSquared = max(speedSquared, (q.y * q.y + q.z * q.z) / (q.x * q.x))
                }
            }
        }
        if compatible(s) { energy = energyDensitySum(physics.gravity) }
        let area = Double(cellSize) * Double(cellSize), scale = area * physics.waterDensity
        var airborne = 0.0
        energy *= scale
        momentum *= scale
        if let flight {
            for drop in flight.drops {
                airborne += drop.volume
                energy += drop.energy(physics)
                momentum += SIMD2(Double(drop.velocity.x), Double(drop.velocity.z)) * (physics.waterDensity * drop.volume)
            }
        }
        let volume = depth * area + airborne
        return BasinReport(volume: volume, mass: volume * physics.waterDensity, energy: energy,
                           momentum: momentum, wetCells: wet, substeps: substeps,
                           maxDepth: maximum, peakSpeed: speedSquared.squareRoot(),
                           airVolume: (airDepth?.reduce(0.0) { $0 + Double($1) } ?? 0) * area,
                           airborneVolume: airborne, droplets: flight?.drops.count ?? 0, viscousHeat: viscousHeat)
    }

    private mutating func disturbed() {
        resting = nil
        dissipatedEnergy = nil
        viscousHeat = nil
        landings = nil
        excitation = nil
    }

    /// Add a weighted velocity change without altering the fluid volume.
    public mutating func addVelocity(_ delta: V2, at center: V2, radius: Float, settings s: BasinSettings) {
        guard delta != .zero, (delta * delta).sum() <= 10_000 else { return }
        for (i, weight) in footprint(center, radius: radius, settings: s) where cells[i].x > Self.dryDepth {
            let h = cells[i].x
            var velocity = V2(cells[i].y, cells[i].z) / h + delta * weight
            let speed = (velocity * velocity).sum().squareRoot()
            if speed > 100 { velocity *= 100 / speed }
            cells[i] = V3(h, h * velocity.x, h * velocity.y)
            disturbed()
        }
    }

    /// Cell impulses from floating bodies, in local XZ kg·m/s. The
    /// conserved horizontal flux is momentum divided by density and area,
    /// not by the instantaneous wet mass of the cell.
    mutating func applyReaction(_ momentum: [Int: SIMD2<Double>], massPerDepth: Double) {
        guard massPerDepth > 0, massPerDepth.isFinite else { return }
        for (i, impulse) in momentum where impulse != .zero && cells.indices.contains(i) {
            let q = cells[i]
            guard q.x > Self.dryDepth else { continue }
            var flux = SIMD2(Double(q.y), Double(q.z)) + impulse / massPerDepth
            let limit = Double(q.x) * Double(Self.maximumSpeed)
            let magnitude = hypot(flux.x, flux.y)
            guard magnitude.isFinite else { continue }
            if magnitude > limit { flux *= limit / magnitude }
            cells[i] = V3(q.x, Float(flux.x), Float(flux.y))
            disturbed()
        }
    }

    /// Pour stationary water into the basin or drain a negative volume with
    /// its share of momentum. Return the actual signed change in cubic metres.
    /// Exhausted cells cede their unused share to the rest of the footprint.
    @discardableResult public mutating func addWater(_ volume: Double, at center: V2, radius: Float,
                                                    settings s: BasinSettings) -> Double {
        guard compatible(s), volume.isFinite, volume != 0 else { return 0 }
        let area = Double(cellSize) * Double(cellSize), pour = volume > 0
        var targets: [(index: Int, capacity: Double, weight: Double)] = []
        var totalWeight = 0.0
        for (i, w) in footprint(center, radius: radius, settings: s) {
            let capacity = pour ? 100 - Double(cells[i].x) : Double(cells[i].x)
            guard capacity > 0 else { continue }
            targets.append((i, capacity, Double(w)))
            totalWeight += Double(w)
        }
        // Fill the most constrained cells first. The remaining cells can
        // then receive their exact weighted shares in a single pass.
        targets.sort { $0.capacity * $1.weight < $1.capacity * $0.weight }
        var remaining = abs(volume) / area, change = 0.0
        for (i, capacity, weight) in targets {
            let old = cells[i], depth = Double(old.x)
            let amount = min(capacity, remaining * (weight / max(weight, totalWeight)))
            let next = Float(pour ? depth + amount : depth - amount)
            if !pour, next < old.x { rememberDepth(old.x, at:i) }
            if next <= Self.dryDepth { cells[i] = V3(next, 0, 0) }
            else if pour { cells[i].x = next }
            else { cells[i] = V3(next, old.y * (next / old.x), old.z * (next / old.x)) }
            if !pour { airDepth?[i] *= next / old.x }
            let applied = Double(next) - depth
            change += applied
            remaining = max(0, remaining - abs(applied))
            totalWeight -= weight
        }
        if change != 0 { disturbed() }
        return change * area
    }

    private func cellIndex(at p: V2, settings s: BasinSettings) -> Int? {
        let half = s.size * 0.5
        guard abs(p.x) <= half.x, abs(p.y) <= half.y else { return nil }
        let grid = (p + half) / cellSize
        return min(s.rows - 1, Int(grid.y)) * columns + min(columns - 1, Int(grid.x))
    }

    /// Vertical intersection length of adjacent water columns, expressed
    /// relative to the first bed to preserve precision at large elevations.
    static func overlap(_ left: Float, _ right: Float, step: Float) -> Float {
        min(left - max(0, step), right + min(0, step))
    }

    /// Restrict a body's momentum exchange to the pool at its contact.
    /// A dry ridge can shelter water inside the support disk. Even two
    /// wet cells need overlapping water columns to transmit this impulse.
    func wetFootprint(_ p: V2, radius: Float, settings s: BasinSettings) -> [(Int, Float)] {
        let samples = footprint(p, radius: radius, settings: s)
        var seed = -1, strongest: Float = 0
        var highestBed = -Double.infinity, lowestTop = Double.infinity
        for (i, w) in samples {
            guard cells[i].x > Self.dryDepth else { lowestTop = -.infinity; continue }
            if w > strongest { seed = i; strongest = w }
            highestBed = max(highestBed, Double(bed[i]))
            lowestTop = min(lowestTop, Double(bed[i]) + Double(cells[i].x))
        }
        guard seed >= 0 else { return [] }
        // The entire disk shares a submerged horizontal plane. Usually
        // this resolves the footprint without a mask or traversal.
        if lowestTop - highestBed > Double(Self.dryDepth) { return samples }
        let start = samples[0].0, end = samples[samples.count - 1].0
        var flags = [UInt8](repeating: 0, count: end - start + 1)
        for (i, _) in samples where cells[i].x > Self.dryDepth { flags[i - start] = 1 }
        flags[seed - start] = 2
        var pending = [seed]
        while let i = pending.popLast() {
            func visit(_ j: Int) {
                guard j >= start, j <= end, flags[j - start] == 1 else { return }
                guard Self.overlap(cells[i].x, cells[j].x, step: bed[j] - bed[i]) > Self.dryDepth else { return }
                flags[j - start] = 2
                pending.append(j)
            }
            // Only face neighbors exchange fluid. Diagonal corners and
            // row wrapping are not paths through a wall.
            if i % columns > 0 { visit(i - 1) }
            if i % columns < columns - 1 { visit(i + 1) }
            visit(i - columns)
            visit(i + columns)
        }
        return samples.filter { flags[$0.0 - start] == 2 }
    }

    func footprint(_ p: V2, radius: Float, settings s: BasinSettings) -> [(Int, Float)] {
        guard compatible(s), radius > 0, radius <= 1e6, abs(p.x) <= 1e6, abs(p.y) <= 1e6 else { return [] }
        let grid = (p + s.size * 0.5) / cellSize, span = radius / cellSize
        func bounds(_ mid: Float, count: Int) -> Range<Int> {
            let start = max(0, Int(floorf(mid - span)))
            return start..<max(start, min(count, Int(ceilf(mid + span))))
        }
        var result: [(Int, Float)] = []
        let xs = bounds(grid.x, count: columns)
        for row in bounds(grid.y, count: s.rows) {
            for x in xs {
                let d = (s.center(column: x, row: row) - p) / radius
                let falloff = 1 - (d * d).sum()
                if falloff > 0 { result.append((row * columns + x, falloff * falloff)) }
            }
        }
        if result.isEmpty, let index = cellIndex(at: p, settings: s) { result.append((index, 1)) }
        return result
    }
}
