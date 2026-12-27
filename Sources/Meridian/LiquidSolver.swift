import Foundation

/// Equal-mass, position-based fluids. Lengths in the kernels are divided
/// by the rest spacing, so the constraint conditioning is resolution independent.
struct LiquidSolver {
    struct Sample {
        var previous = V3.zero, gradient = V3.zero, delta = V3.zero, incoming = V3.zero
        var density: Float = 0, squared: Float = 0, pressure: Float = 0
        var cell = 0
    }

    /// Each unordered pair is visited once. The gradient is a scalar times
    /// the separation vector, so the pair cache needs no vector storage.
    private struct Pair {
        let a, b: UInt32
        var slope: Float = 0
        var separationRatio: Float = 0
    }

    private let settings: LiquidSettings
    private let spacing, inverseSpacing, dt, smoothing, speedLimit: Float
    private let capillaryStep: Float
    private let diffusionNumber: Double
    private var diffused = [D3]()
    private(set) var viscousHeat = 0.0
    private let limit: V3
    private let row, plane, cellCount: Int
    private struct Bin {
        var first = 0, end = 0
    }
    private var bins = [Bin]()
    private var ordered = [Int]()
    private var samples: [Sample]
    private var pairs = [Pair]()
    private var constraints = [LiquidConstraint]()
    private let velocityIterations: Int
    private var projectedBody = false
    private var boundary = FlowWork(), mixing = FlowWork()
    private var loads = [String: LiquidBoundaryWork.Sum]()
    private var discharges = 0
    private(set) var performance = LiquidPerformance()
    var spray: LiquidSpray?

    var dissipation: LiquidDissipation? {
        var total = boundary
        total.include(mixing)
        guard total.energy > 0 || discharges > 0 else { return nil }
        let discharge = Double(discharges) * settings.particleMass / settings.massDensity
        var ranked: [LiquidBoundaryWork] = loads.map { $0.value.result($0.key) }
        ranked.sort { a, b in
            if a.energy == b.energy { return a.collider < b.collider }
            return a.energy > b.energy
        }
        return LiquidDissipation(energy: total.energy, boundaryEnergy: boundary.energy,
                                 dischargedVolume: discharge, involvedVolume: total.volume,
                                 center: total.center, exposure: total.exposure, coupling: total.coupling,
                                 effectiveVolume: total.effectiveVolume,
                                 receivers: ranked.isEmpty ? nil : Array(ranked.prefix(LiquidBoundaryWork.limit)))
    }

    private mutating func recordBoundary(_ solid: LiquidObstacle, at p: V3, normal: V3, separation: Float,
                                         energy: Double, impulse: Double, volume: Double,
                                         exposure: Double, beforeEnd: Float) {
        boundary.add(energy, volume: volume, at: p, exposure: exposure, coupling: solid.coupling)
        // The hydraulic source remains at the parcel. The load acts on
        // the actual face, including the residual gap after projection.
        guard let id = solid.collider, impulse > 0, separation >= 0 else { return }
        loads[id, default: .init()].add(energy: energy, volume: volume, impulse: impulse, fluidCenter: p,
                                        point: p - normal * separation, normal: normal,
                                        coupling: solid.coupling, exposure: exposure, beforeEnd: beforeEnd)
    }

    // Wendland C2 with support 2 in spacing units. Return W and -W'(r)/r
    // without a division at the origin. The normalisation constant cancels
    // from the ratio of sampled density to the rest lattice's density.
    private static func kernel(_ r: Float) -> (weight: Float, slope: Float) {
        let w = max(0, 1 - 0.5 * r), cube = w * w * w
        return (cube * w * (1 + 2 * r), 5 * cube)
    }

    private static let face = kernel(1).weight
    private static let edge = kernel(Float(2).squareRoot()).weight
    private static let corner = kernel(Float(3).squareRoot()).weight
    private static let rest = 1 + 6 * face + 12 * edge + 8 * corner
    private static let closest: Float = 0.88
    // Half the kernel's second moment along any rest-lattice axis, in
    // spacing units. The two sides contribute equally. The Taylor expansion
    // of Σ W_ij (v_j - v_i) therefore starts with moment × h² × ∇²v.
    private static let moment = face + 4 * edge + 4 * corner
    static let pressureConstants = V4(moment, edge + 2 * corner, corner, rest)
    static var minimumSeparation: Float { closest }

    // A flat cut through the rest lattice breaks 1 face, 4 edge and
    // 4 corner bonds per spacing² and creates two surfaces. Normalize
    // the pair potential -C σ spacing² W(q) to this work. W has a
    // minimum-energy separation q = 1 and zero force at q = 2.
    private static let capillaryScale: Float = {
        func bond(_ q: Float) -> Float { (2 - q) * (2 - q) * (2 * q - 1) }
        return 12 / (1 + 4 * bond(Float(2).squareRoot()) + 4 * bond(Float(3).squareRoot()))
    }()

    init(_ settings: LiquidSettings, velocityIterations: Int) {
        self.settings = settings
        self.velocityIterations = velocityIterations
        spacing = settings.spacing
        inverseSpacing = 1 / spacing
        dt = 1 / (60 * Float(settings.substeps))
        diffusionNumber = (settings.kinematicViscosity ?? 0) * Game.timeStep
            / (Double(settings.substeps) * Double(spacing) * Double(spacing))
        capillaryStep = Self.capillaryScale * (settings.surfaceTension ?? 0) * dt * dt / Float(settings.particleMass)
        smoothing = 1 - powf(1 - settings.viscosity, 1 / Float(settings.substeps))
        speedLimit = min(100, 0.48 * spacing / dt)
        limit = (settings.size - spacing) * 0.5
        let grid = settings.size / (spacing * 2.2)
        row = Int(grid.x) + 3
        plane = row * (Int(grid.y) + 3)
        cellCount = plane * (Int(grid.z) + 3)
        samples = Array(repeating: Sample(), count: settings.particleCount)
        if settings.backend == .cpu || diffusionNumber > 0 || capillaryStep > 0 {
            pairs.reserveCapacity(18 * samples.count)
        }
    }

    mutating func advance(positions: inout [V3], velocities: inout [V3],
                          obstacles: [LiquidObstacle], acceleration: V3,
                          nozzlePhase: inout Float?, inNozzle: inout Int?, nozzleSequence: inout UInt32?,
                          bodies: inout [LiquidBody]) {
        let solids = obstacles.filter { $0.intersects(halfSize: settings.size * 0.5, dt: 1 / 60) }
        let force = settings.gravity + acceleration
        spray?.beginTick(count: positions.count)
        for substep in 0..<settings.substeps {
            projectedBody = false
            let remaining = Float(settings.substeps - 1 - substep) * dt
            var contacts = solids
            if remaining > 0 {
                for i in contacts.indices { contacts[i].center -= solids[i].velocity * remaining }
            }
            spray?.fly(force: force, dt: dt, contacts: contacts, halfSize: settings.size * 0.5)
            if diffusionNumber > 0 || capillaryStep > 0 { index(positions) }
            // Viscous heating precedes prediction. Only the remaining motion
            // enters the pressure, impact, spray and acoustic work budgets.
            if diffusionNumber > 0 { diffuse(&velocities, positions: positions, contacts: contacts) }
            if capillaryStep > 0 {
                surfaceTension(positions, velocities: &velocities, acceleration: force, inNozzle: inNozzle)
            }
            if let jet = settings.jet, let outlet = jet.nozzleRadius {
                discharge(jet, outlet: outlet, force: force, positions: &positions, velocities: &velocities,
                          phase: &nozzlePhase, inNozzle: &inNozzle, sequence: &nozzleSequence)
            }
            for i in positions.indices {
                let p = positions[i]
                samples[i].previous = p
                if i == inNozzle { spray?.foam[i] = 0 }
                var v = velocities[i] + force * dt
                if let jet = settings.jet, jet.nozzleRadius == nil {
                    let d = (p - jet.center) / jet.radius, falloff = 1 - dot(d, d)
                    if falloff > 0 { v += (jet.velocity - v) * (1 - expf(-60 * dt * falloff)) }
                }
                samples[i].incoming = limited(v, to: speedLimit)
                var next = p + samples[i].incoming * dt
                for solid in contacts {
                    let swept = solid.swept(next, from: p, dt: dt, padding: spacing * 0.5)
                    if solid.bodyIndex != nil, swept != next {
                        samples[i].previous += swept - next
                        projectedBody = true
                    }
                    next = swept
                }
                positions[i] = project(next, particle: i, against: contacts)
                if !bodies.isEmpty { velocities[i] = (positions[i] - samples[i].previous) / dt }
            }

            let completed = metalPressure(&positions, contacts: contacts, inNozzle: inNozzle)
            let smoothed = completed == settings.iterations && contacts.isEmpty && smoothing > 0
            var travel: Float = .infinity
            for _ in completed..<settings.iterations {
                // Cache a thin shell beyond support. Rebuild only if a pair
                // outside it could have travelled into the kernel.
                if travel >= 0.1 * spacing {
                    index(positions)
                    travel = 0
                }
                pressure(positions)
                travel += correct(&positions, contacts: contacts, inNozzle: inNozzle)
                performance.cpuPasses += 1
            }
            if !smoothed && smoothing > 0 && travel >= 0.1 * spacing { index(positions) }
            updateVelocities(&velocities, positions: positions, contacts: contacts, bodies: &bodies,
                             support: force * dt, beforeEnd: remaining, smoothed: smoothed)
        }
        if spray?.drops.isEmpty == false { absorbSpray(positions) }
    }

    /// Solids need the exact CPU projection (including the dynamic body's
    /// displacement correction) between passes. Tanks without solids batch the
    /// solve, including XSPH, with a single synchronization per substep.
    private mutating func metalPressure(_ positions: inout [V3], contacts: [LiquidObstacle], inNozzle: Int?) -> Int {
        guard settings.backend == .metal, performance.fallback == nil else { return 0 }
        #if canImport(Metal)
        let count = contacts.isEmpty ? settings.iterations : 1
        var completed = 0
        while completed < settings.iterations {
            do {
                try LiquidMetalPressure.solve(&positions, samples: &samples, settings: settings,
                                              iterations: count, nozzle: inNozzle, dt: dt,
                                              smoothing: contacts.isEmpty ? smoothing : 0, work: &performance)
            } catch {
                performance.fallback = error
                break
            }
            if !contacts.isEmpty {
                for i in positions.indices where i != inNozzle {
                    positions[i] = project(positions[i], particle: i, against: contacts)
                }
            }
            completed += count
        }
        return completed
        #else
        performance.fallback = .unavailable
        return 0
        #endif
    }

    /// Integrate ν∇²v by solving each equal-mass bond exactly, in forward
    /// and reverse half steps. A pair's relative speed decays at twice its
    /// exchange rate. Each update is a convex average with equal and opposite
    /// impulses, even for an arbitrarily stiff bond.
    private mutating func diffuse(_ velocities: inout [V3], positions: [V3], contacts: [LiquidObstacle]) {
        guard !pairs.isEmpty else { return }
        // Keep the splitting error small at ordinary rates and bound the
        // cost of unresolved diffusion in a stiff fluid or a very fine grid.
        let passes = Int(min(8, max(1, ceil(4 * diffusionNumber))))
        let rate = Float(diffusionNumber / Double(passes)) / Self.moment
        for k in pairs.indices {
            let i = Int(pairs[k].a), j = Int(pairs[k].b)
            let weight = Self.kernel(length(positions[i] - positions[j]) * inverseSpacing).weight
            guard weight > 0 else { continue }
            if !contacts.isEmpty, divided(positions[i], positions[j], by: contacts) { continue }
            // Reuse the pair scratch until the pressure pass rebuilds it.
            pairs[k].separationRatio = -0.5 * expm1f(-rate * weight)
        }
        // Accumulate the small exchanges in Double. Rounding a dozen weak
        // water contacts separately can erase the entire physical signal.
        diffused.removeAll(keepingCapacity: true)
        diffused.reserveCapacity(velocities.count)
        for v in velocities { diffused.append(D3(v)) }
        for _ in 0..<passes {
            for k in pairs.indices { exchange(pairs[k]) }
            for k in pairs.indices.reversed() { exchange(pairs[k]) }
        }
        var loss = 0.0
        for i in velocities.indices {
            let before = D3(velocities[i]), after = D3(V3(diffused[i]))
            loss += (before - after).projected(on: before + after)
        }
        // The state is stored as Float. Accept only resolvable dissipation
        // and measure the work of the velocities actually kept by the tank.
        guard loss > 0 else { return }
        viscousHeat += 0.5 * settings.particleMass * loss
        for i in velocities.indices { velocities[i] = V3(diffused[i]) }
    }

    /// A thin wall can separate two neighbours inside the kernel. The
    /// solids hold end-of-substep poses. Translate both endpoints into
    /// that frame to test the segment at the instant of diffusion.
    private func divided(_ a: V3, _ b: V3, by contacts: [LiquidObstacle]) -> Bool {
        let midpoint = (a + b) * 0.5
        for solid in contacts {
            let shift = solid.velocity * dt
            // Every active segment is shorter than two spacings.
            guard solid.contact(midpoint + shift, padding: spacing) != nil else { continue }
            if solid.swept(b + shift, from: a + shift, dt: 0, padding: 0) != b + shift { return true }
        }
        return false
    }

    private mutating func exchange(_ pair: Pair) {
        guard pair.separationRatio > 0 else { return }
        let i = Int(pair.a), j = Int(pair.b)
        let increment = (diffused[j] - diffused[i]) * Double(pair.separationRatio)
        diffused[i] += increment
        diffused[j] -= increment
    }

    /// Central, equal and opposite pair forces conserve linear and angular
    /// momentum. Reuse the pressure grid and its scratch space. A disabled
    /// or legacy tank skips this entire pass.
    private mutating func surfaceTension(_ positions: [V3], velocities: inout [V3],
                                         acceleration: V3, inNozzle: Int?) {
        for i in samples.indices {
            samples[i].squared = 0
            samples[i].delta = .zero
        }
        for k in pairs.indices {
            let i = Int(pairs[k].a), j = Int(pairs[k].b)
            let q = length(positions[i] - positions[j]) * inverseSpacing
            guard q > 1e-6, q < 2, i != inNozzle, j != inNozzle else { continue }
            let weight = 2 - q
            pairs[k].slope = (1 - q) * weight / q
            samples[i].squared += weight
            samples[j].squared += weight
        }
        // At very small spacing the capillary time scale can be shorter
        // than a substep. Bound the sum of each parcel's displacements to
        // 0.1 spacing and its remaining speed budget. Take the smaller gain
        // for both ends of every bond so a stiff contact stays symmetric.
        for i in samples.indices where samples[i].squared > 0 {
            let spare = max(0, speedLimit - length(velocities[i] + acceleration * dt))
            let travel = min(0.1, spare * dt * inverseSpacing)
            samples[i].pressure = min(capillaryStep, travel / samples[i].squared) / dt
        }
        for pair in pairs where pair.slope != 0 {
            let i = Int(pair.a), j = Int(pair.b)
            let gain = min(samples[i].pressure, samples[j].pressure)
            let delta = (positions[i] - positions[j]) * (gain * pair.slope)
            samples[i].delta += delta
            samples[j].delta -= delta
        }
        for i in velocities.indices { velocities[i] += samples[i].delta }
    }

    /// Flux through a circular inlet is area × speed. Transfer a particle
    /// whenever the integrated volume reaches spacing³. A single-file inlet
    /// and the travel limit ensure less than one transfer per substep.
    private mutating func discharge(_ jet: LiquidJet, outlet: Float, force: V3, positions: inout [V3],
                           velocities: inout [V3], phase: inout Float?, inNozzle: inout Int?, sequence: inout UInt32?) {
        let velocity = limited(jet.velocity, to: speedLimit)
        let speed = length(velocity), r = outlet * inverseSpacing
        let amount = Float.pi * r * r * (speed * dt * inverseSpacing)
        guard amount > 0 else { inNozzle = nil; return }
        let prior = phase ?? 0, total = prior + amount
        let fraction = total < 1 ? total : total - 1
        phase = fraction
        let axis = velocity / speed
        func pickup() -> Int? {
            // Draw from the back of the inlet, clear of the emerging stream.
            let intake = jet.center - axis * (0.72 * jet.radius)
            var closest = Float.infinity, source: Int?
            for i in positions.indices {
                let d = positions[i] - jet.center
                guard dot(d, d) <= jet.radius * jet.radius, dot(d, axis) < -0.25 * spacing,
                      dot(velocities[i], axis) < 0.5 * speed else { continue }
                let offset = positions[i] - intake
                let distance = dot(offset, offset)
                if distance < closest { closest = distance; source = i }
            }
            return source
        }
        // A dry pump skips this discharge instead of accumulating debt.
        if total >= 1, let source = inNozzle ?? pickup() {
            discharges += 1
            var launch = velocity
            if let strength = jet.turbulence, strength > 0 {
                let index = sequence ?? 0
                sequence = index &+ 1
                // Preserve the metered axial flux. Only use the remaining
                // travel budget for lateral motion at the outlet plane.
                let budget = speedLimit * speedLimit - dot(jet.velocity, jet.velocity)
                if budget > 0 {
                    launch += eddy(index, axis: axis) * min(strength * speed, budget.squareRoot())
                }
            }
            // Back up from the exact discharge time. Semi-implicit Euler gives
            // p(t) = p0 + v0 t + a t(t + dt)/2 at integral steps. Its extension
            // to t = -delay avoids bunching and gravity jitter between emissions.
            let delay = dt * ((1 - prior) / amount)
            positions[source] = jet.center - launch * delay - force * (0.5 * delay * (dt - delay))
            velocities[source] = launch - force * delay
            inNozzle = nil
        }
        // Until the next crossing, prescribe the flow inside the short pipe.
        // This parcel displaces adjacent water and is part of the same mass.
        let remaining = (1 - fraction) * speed * dt / amount
        if remaining <= jet.radius {
            if inNozzle == nil { inNozzle = pickup() }
            if let i = inNozzle {
                positions[i] = jet.center - axis * remaining - velocity * dt
                velocities[i] = velocity - force * dt
            }
        } else {
            inNozzle = nil
        }
    }

    /// Advect a coherent lateral eddy through the outlet over four parcels.
    /// Interpolate points inside the unit disk so the turbulence setting is
    /// a bound, independent of the frame rate and solver substep count.
    private func eddy(_ index: UInt32, axis: V3) -> V3 {
        func sample(_ i: UInt32) -> V2 {
            var h = (i &+ 1) &* 0x9e3779b9
            h = (h ^ (h >> 16)) &* 0x7feb352d
            h = (h ^ (h >> 15)) &* 0x846ca68b
            h ^= h >> 16
            let angle = Float(h >> 16) * (2 * Float.pi / 65536)
            let radius = (Float(h & 0xffff) / 65535).squareRoot()
            return V2(cosf(angle), sinf(angle)) * radius
        }
        let i = index >> 2, t = Float(index & 3) * 0.25
        let a = sample(i), v = a + (sample(i + 1) - a) * (t * t * (3 - 2 * t))
        let u = normalized(cross(abs(axis.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0), axis))
        return u * v.x + cross(axis, u) * v.y
    }

    private func limited(_ value: V3, to limit: Float) -> V3 {
        let squared = dot(value, value)
        return squared > limit * limit ? value * (limit / squared.squareRoot()) : value
    }

    private mutating func project(_ value: V3, particle: Int, against contacts: [LiquidObstacle]) -> V3 {
        var point = value.clamped(lowerBound: -limit, upperBound: limit)
        for solid in contacts {
            if let hit = solid.contact(point, padding: spacing * 0.5) {
                // A plain clamp can push the particle back inside a solid
                // touching the floor. Satisfy the contact plane using only
                // the axes still free to move after each wall is reached.
                let original = point
                var normal = hit.normal, depth = hit.depth
                for _ in 0..<3 {
                    let squared = dot(normal, normal)
                    if squared < 1e-8 { break }
                    let target = point + normal * (depth / squared)
                    let next = target.clamped(lowerBound: -limit, upperBound: limit)
                    depth -= dot(normal, next - point)
                    point = next
                    if next == target { break }
                    normal.replace(with: V3.zero, where: next .!= target)
                }
                if depth > 0.00001 * spacing {
                    point = solid.exitWhenPinned(original, padding: spacing * 0.5, limit: limit)
                }
                // Project out of the solid without adding an infinite-mass
                // bounce to the velocity inferred from displacement. The
                // finite-mass impulse is solved once after pressure and shear.
                if solid.bodyIndex != nil {
                    samples[particle].previous += point - original
                    projectedBody = true
                }
            }
        }
        return point
    }

    private func bin(_ point: V3) -> Int {
        let p = (point + settings.size * 0.5) / (spacing * 2.2)
        return (Int(p.z) + 1) * plane + (Int(p.y) + 1) * row + Int(p.x) + 1
    }

    private mutating func countCells(_ positions: [V3]) {
        performance.cpuGrids += 1
        if bins.isEmpty {
            bins = Array(repeating: Bin(), count: cellCount)
            ordered = Array(repeating: 0, count: positions.count)
        } else {
            bins.withUnsafeMutableBufferPointer { $0.update(repeating: Bin()) }
        }
        for i in positions.indices {
            let cell = bin(positions[i])
            samples[i].cell = cell
            bins[cell].end += 1
        }
        var total = 0
        var occupied = 0
        for cell in bins.indices {
            if bins[cell].end > 0 { occupied += 1 }
            total += bins[cell].end
            bins[cell].end = total
            bins[cell].first = total
        }
        performance.peakActiveCells = max(performance.peakActiveCells, occupied)
    }

    /// Build only ranges for returning drops. No pair allocation or scan
    /// through the whole tank per tracer, even with GPU pressure enabled.
    private mutating func absorbSpray(_ positions: [V3]) {
        countCells(positions)
        for i in positions.indices {
            let cell = samples[i].cell
            bins[cell].first -= 1
            ordered[bins[cell].first] = i
        }
        let bins = self.bins, ordered = self.ordered
        let row = self.row, plane = self.plane
        let radius2 = 0.42 * spacing * spacing
        guard let drops = spray?.drops else { return }
        let cells = drops.map { bin($0.position) }
        spray?.absorb(cells: cells) { p, cell in
            for z in -1...1 {
                for y in -1...1 {
                    let middle = cell + z * plane + y * row
                    for b in (middle - 1)...(middle + 1) {
                        let range = bins[b]
                        for k in range.first..<min(range.end, range.first + 96) {
                            let j = ordered[k], d = p - positions[j]
                            if dot(d, d) < radius2 { return j }
                        }
                    }
                }
            }
            return nil
        }
    }

    /// Counting sort into contiguous cell ranges. Fill backwards while
    /// querying to preserve the newest-first order inside each cell.
    private mutating func index(_ positions: [V3]) {
        pairs.removeAll(keepingCapacity: true)
        countCells(positions)
        let width = spacing * 2.2
        // Keep both candidate scans and stored pairs linear even when a
        // moving solid compresses the entire fill into a single cell.
        let maximum = 96
        for i in positions.indices {
            let point = positions[i], cell = samples[i].cell
            let first = pairs.count
            layers: for z in -1...1 {
                for y in -1...1 {
                    let middle = cell + z * plane + y * row
                    for bin in (middle - 1)...(middle + 1) {
                        let range = bins[bin]
                        for k in range.first..<min(range.end, range.first + maximum) {
                            let j = ordered[k]
                            let d = point - positions[j]
                            if dot(d, d) < width * width {
                                pairs.append(Pair(a: UInt32(i), b: UInt32(j)))
                                if pairs.count - first == maximum { break layers }
                            }
                        }
                    }
                }
            }
            bins[cell].first -= 1
            ordered[bins[cell].first] = i
        }
    }

    /// The domain walls replace missing kernel mass. At a flat face the
    /// lattice loses 1 face + 4 edge + 4 corner samples. Inclusion-exclusion
    /// avoids counting a missing sample twice at edges or three times at corners.
    private func wallMass(_ p: V3) -> Float {
        let gap = (limit - V3(abs(p.x), abs(p.y), abs(p.z))) * inverseSpacing
        let f = (1 - gap).clamped(lowerBound: .zero, upperBound: V3(repeating: 1))
        let w = f * f
        let edge = Self.edge + 2 * Self.corner
        return Self.moment * w.sum() - edge * (w.x * w.y + w.x * w.z + w.y * w.z) + Self.corner * w.x * w.y * w.z
    }

    private mutating func pressure(_ positions: [V3]) {
        for i in positions.indices {
            samples[i].density = 1 + wallMass(positions[i])
            samples[i].gradient = .zero
            samples[i].squared = 0
            samples[i].delta = .zero
        }
        for k in pairs.indices {
            let i = Int(pairs[k].a), j = Int(pairs[k].b)
            let d = (positions[i] - positions[j]) * inverseSpacing
            let r = length(d)
            let (density, slope) = Self.kernel(r)
            let gradient = d * slope
            let g2 = dot(gradient, gradient)
            samples[i].density += density
            samples[j].density += density
            samples[i].gradient += gradient
            samples[j].gradient -= gradient
            samples[i].squared += g2
            samples[j].squared += g2
            pairs[k].slope = slope
            // Unilateral pressure allows a free surface. A short-range
            // nonpenetration constraint keeps isolated droplets distinct
            // where the density gradient goes to zero.
            pairs[k].separationRatio = 0
            if r < Self.closest {
                if r > 1e-5 {
                    pairs[k].separationRatio = Self.closest / r
                } else {
                    let axis = (i + j) % 3
                    samples[i].delta[axis] += 0.1 * spacing
                    samples[j].delta[axis] -= 0.1 * spacing
                }
            }
        }
        for i in samples.indices {
            let gradient = samples[i].gradient
            let denominator = samples[i].squared + dot(gradient, gradient) + 0.05
            samples[i].pressure = 0.55 * max(0, samples[i].density - Self.rest) / denominator
        }
    }

    private mutating func correct(_ positions: inout [V3], contacts: [LiquidObstacle], inNozzle: Int?) -> Float {
        for pair in pairs {
            let i = Int(pair.a), j = Int(pair.b)
            var scale = pair.slope * (samples[i].pressure + samples[j].pressure)
            if pair.separationRatio > 0 {
                // A rising jet slows and thickens near its apex. A rigid
                // minimum separation buckles a thin stream into beads.
                let packing = min(1, max(samples[i].density, samples[j].density) / Self.rest)
                scale += 0.35 * max(0, packing * pair.separationRatio - 1)
            }
            let delta = (positions[i] - positions[j]) * scale
            samples[i].delta += delta
            samples[j].delta -= delta
        }
        var largest: Float = 0
        for i in positions.indices where i != inNozzle {
            let p = positions[i]
            let next = project(p + limited(samples[i].delta, to: 0.18 * spacing), particle: i, against: contacts)
            largest = max(largest, dot(next - p, next - p))
            positions[i] = next
        }
        return largest.squareRoot()
    }

    /// Recovering velocity from a moving solid's prescribed sweep can turn
    /// displacement of its neighbours into free kinetic energy, even when
    /// the actual body is very light. Isolate the pressure correction d and
    /// find the largest fraction a in [0,1] giving |v + a d|² <= |v|² for
    /// the equal-mass fluid. The normal solve transfers real work separately.
    private mutating func pressureVelocities(_ velocities: inout [V3], positions: [V3]) {
        var work = 0.0, squared = 0.0
        for i in positions.indices {
            let change = (positions[i] - samples[i].previous) / dt - velocities[i]
            samples[i].delta = change
            work += Double(dot(velocities[i], change))
            squared += Double(dot(change, change))
        }
        let gain = squared > 0 ? Float(max(0, min(1, -2 * work / squared))) : 1
        for i in velocities.indices {
            velocities[i] += samples[i].delta * gain
            samples[i].delta = .zero
        }
    }

    private mutating func updateVelocities(_ velocities: inout [V3], positions: [V3], contacts: [LiquidObstacle],
                                           bodies: inout [LiquidBody], support: V3, beforeEnd: Float, smoothed: Bool) {
        if projectedBody {
            pressureVelocities(&velocities, positions: positions)
        } else {
            for i in positions.indices {
                velocities[i] = (positions[i] - samples[i].previous) / dt
                if !smoothed { samples[i].delta = .zero }
            }
        }
        if smoothing > 0 && !smoothed {
            // XSPH in equal and opposite pairs conserves linear momentum.
            for pair in pairs {
                let i = Int(pair.a), j = Int(pair.b)
                let d = (positions[i] - positions[j]) * inverseSpacing
                let weight = Self.kernel(length(d)).weight
                let density = max(Self.rest, samples[i].density, samples[j].density)
                let delta = (velocities[j] - velocities[i]) * (smoothing * weight / density)
                samples[i].delta += delta
                samples[j].delta -= delta
            }
        }
        let tolerance = 0.0001 * spacing
        let mass = settings.particleMass
        let volume = mass / settings.massDensity
        // Only the acceleration into a constraint can be resting support.
        // Vertical gravity cannot silence a horizontal impact, even if the
        // caller uses just one integration substep.
        // Use the cohesion actually integrated by this solver. An omitted
        // value leaves the particle equations at zero surface tension.
        let sigma = settings.surfaceTension ?? 0
        let capillary2 = sigma / (Float(settings.massDensity) * spacing)
        var loss = FlowWork(), net = 0.0
        constraints.removeAll(keepingCapacity: true)
        for i in positions.indices {
            let p = positions[i]
            var v = velocities[i] + samples[i].delta
            var incoming = samples[i].incoming
            let free = Double(saturate(2 * (Self.rest - samples[i].density) / (Self.rest - 1)))
            for (obstacle, solid) in contacts.enumerated() {
                let padding = spacing * 0.5 + tolerance
                if let hit = solid.contact(p, padding: padding) {
                    if let index = solid.bodyIndex {
                        let arm = bodies[index].arm(at: p, beforeEnd: beforeEnd)
                        constraints.append(LiquidConstraint(particle: i, index: index, axis: hit.normal,
                                                            arm: arm, mass: mass, target: bodies[index],
                                                            obstacle: obstacle, separation: padding - hit.depth))
                    } else {
                        let surface = solid.surfaceVelocity(at: p)
                        let approach = min(0, dot(incoming - surface, hit.normal))
                        let bias = min(0, dot(support, hit.normal))
                        if approach * approach > max(capillary2, 2.25 * bias * bias) {
                            spray?.impact(i, at: p, axis: hit.normal, speed2: approach * approach,
                                          exposure: Float(free), settings: settings)
                            recordBoundary(solid, at: p, normal: hit.normal, separation: padding - hit.depth,
                                           energy: 0.5 * mass * Double(approach * approach),
                                           impulse: -mass * Double(approach), volume: volume,
                                           exposure: free, beforeEnd: beforeEnd)
                        }
                        incoming -= hit.normal * approach
                        let inward = dot(v - surface, hit.normal)
                        v -= hit.normal * min(0, inward)
                    }
                }
            }
            velocities[i] = limited(confined(v, at: p, tolerance: tolerance), to: speedLimit)
            if !contacts.isEmpty { incoming = limited(incoming, to: speedLimit) }
            let unblocked = confined(incoming, at: p, tolerance: tolerance)
            let stopped = incoming - unblocked
            if stopped != .zero {
                var normal2: Float = 0
                for k in 0..<3 where stopped[k] != 0 {
                    let bias = stopped[k] * support[k] > 0 ? support[k] : 0
                    let loss = stopped[k] * stopped[k]
                    if loss > max(capillary2, 2.25 * bias * bias) { normal2 += loss }
                }
                if normal2 > 0 {
                    boundary.add(0.5 * mass * Double(normal2), volume: volume, at: p, exposure: free)
                    spray?.impact(i, at: p, axis: -normalized(stopped), speed2: normal2,
                                  exposure: Float(free), settings: settings)
                }
            }
            // Pressure can exchange energy between parcels. Bound the
            // sum of local losses by the net loss across all equal masses.
            let old2 = dot(unblocked, unblocked), new2 = dot(velocities[i], velocities[i])
            let work = 0.5 * mass * Double(old2 - new2)
            net += work
            let change = unblocked - velocities[i]
            if spray != nil { samples[i].squared = 0 }
            if work > 0, dot(change, change) > max(capillary2, 1.5 * dot(change, support)) {
                loss.add(work, volume: volume, at: p, exposure: free)
                if spray != nil {
                    samples[i].squared = old2 - new2
                    samples[i].gradient = -change
                }
            }
        }
        if net > 0 && loss.energy > 0 {
            let share = min(1, net / loss.energy)
            mixing.include(loss, scale: share)
            if spray != nil {
                for i in samples.indices where samples[i].squared > 0 {
                    let exposure = saturate(2 * (Self.rest - samples[i].density) / (Self.rest - 1))
                    spray?.impact(i, at: positions[i], axis: normalized(samples[i].gradient),
                                  speed2: samples[i].squared * Float(share), exposure: exposure, settings: settings)
                }
            }
        }
        // Resolve simultaneous hits together. A single left-to-right pass
        // gives an otherwise symmetric wave an artificial turning moment.
        guard !constraints.isEmpty else { return }
        let speedSquared = Double(speedLimit) * Double(speedLimit)
        for _ in 0..<velocityIterations {
            var largest = 0.0
            for k in constraints.indices {
                let i = constraints[k].particle, j = constraints[k].index
                let correction = constraints[k].solve(&velocities[i], &bodies[j], speedSquared: speedSquared)
                largest = max(largest, correction)
                velocities[i] = confined(velocities[i], at: positions[i], tolerance: tolerance)
            }
            if largest < 1e-6 { break }
        }
        for row in constraints {
            let bias = min(0, row.localNormal.projected(on: D3(support)))
            guard 2 * row.dissipatedPerMass > max(Double(capillary2), 2.25 * bias * bias) else { continue }
            let free = Double(saturate(2 * (Self.rest - samples[row.particle].density) / (Self.rest - 1)))
            spray?.impact(row.particle, at: positions[row.particle], axis: V3(row.localNormal),
                          speed2: Float(2 * row.dissipatedPerMass), exposure: Float(free), settings: settings)
            recordBoundary(contacts[row.obstacle], at: positions[row.particle],
                           normal: V3(row.localNormal), separation: row.separation,
                           energy: mass * row.dissipatedPerMass, impulse: mass * row.accumulated,
                           volume: volume, exposure: free, beforeEnd: beforeEnd)
        }
    }

    private func confined(_ velocity: V3, at p: V3, tolerance: Float) -> V3 {
        var v = velocity
        for k in 0..<3 {
            if p[k] <= -limit[k] + tolerance { v[k] = max(0, v[k]) }
            if p[k] >= limit[k] - tolerance { v[k] = min(0, v[k]) }
        }
        return v
    }
}
