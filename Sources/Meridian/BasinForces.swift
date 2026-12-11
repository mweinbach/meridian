import Foundation

/// Reactions stay private to a single contact solve. Waking a sleeping
/// island can restart the solve, so only commit the accepted impulses.
struct BasinReaction {
    let id: String
    let massPerDepth: Double
    var momentum: [Int: SIMD2<Double>] = [:]
}

/// A frozen, world-oriented free surface for a rigid tick. Horizontal
/// impulses accumulate between substeps before the finite-volume update.
struct BasinDomain {
    typealias Pair = SIMD2<Double>

    struct Share {
        let index: Int
        let mass: Double
        let velocity: Pair
        let radial: Pair
        var weight: Double
    }

    struct Contact {
        var immersion: Immersion
        let shares: [Share]
        let inverseMass: Double
        let meanRadial: Pair
    }

    let id: String
    let origin: D3
    let frame: Basis
    let grid: BasinSettings
    let state: BasinState
    private(set) var reaction: BasinReaction

    init(_ tank: Entity, settings: BasinSettings, state: BasinState, density: Double) {
        id = tank.id
        origin = tank.position
        frame = Basis(tank)
        grid = settings
        self.state = state
        let spacing = Double(settings.cellSize)
        reaction = BasinReaction(id: id, massPerDepth: density * spacing * spacing)
    }

    /// Equal-angle sectors and equal increments of chord height. The
    /// representative half-chord is the area mean over its annulus, so
    /// summing the fully wet chords recovers the volume of the sphere.
    private static let disk: [(offset: V2, halfChord: Double, volume: Double)] = {
        var samples = [(V2, Double, Double)]()
        for ring in 0..<5 {
            let a = Double(ring) / 5, b = Double(ring + 1) / 5
            let fraction = b*b*b - a*a*a
            let h = (2.0/3.0) * fraction / (b*b - a*a)
            let radius = Float(sqrt(1 - h*h))
            for sector in 0..<12 {
                let phase = Double(sector) + (ring.isMultiple(of: 2) ? 0 : 0.5)
                let angle = Float(phase * .pi / 6)
                samples.append((V2(cosf(angle), sinf(angle)) * radius, h, fraction / 12))
            }
        }
        return samples
    }()

    /// A short wave can reach the side before it reaches the pivot. Use
    /// the analytic cap on level water and integrate the local departures
    /// from that plane. An isolated dry center cannot hide a wet flank.
    private func sphereImmersion(_ body: RigidBody, center: D3) -> Immersion {
        let p = V2(Float(center.x), Float(center.z)), r = body.radius
        let middle = state.sample(at: p, settings: grid)
        func interval(_ s: BasinSample?) -> (low: Double, high: Double) {
            guard let s, s.depth > BasinState.dryDepth else { return (-1,-1) }
            let low = min(1, max(-1, (Double(s.bed) - center.y) / r))
            let high = min(1, max(-1, (Double(s.elevation) - center.y) / r))
            return (low,high)
        }
        let reference = interval(middle)
        let bottom = body.cap((reference.low + 1) / 2), top = body.cap((reference.high + 1) / 2)
        var result = Immersion(fraction: top.fraction - bottom.fraction, moment: top.moment - bottom.moment)
        if r < Double(grid.cellSize) * 0.5 { return result }
        for (offset,h,volume) in Self.disk {
            let q = interval(state.sample(at: p + offset * Float(r), settings: grid))
            if q == reference { continue }
            func portion(_ limits: (low: Double, high: Double)) -> (Double,Double) {
                let a = max(-h,limits.low), b = min(h,limits.high)
                let fill = volume * max(0,b - a) / (2 * h)
                return (fill, fill * (b+a) * 0.5 * r)
            }
            let wet = portion(q), base = portion(reference)
            result.fraction += wet.0 - base.0
            result.moment.y += wet.1 - base.1
        }
        result.fraction = min(1, max(0, result.fraction))
        let limit = r * result.fraction
        result.moment.y = min(limit,max(-limit,result.moment.y))
        return result
    }

    func contact(_ body: RigidBody) -> Contact? {
        let p = frame.inverse(body.position - origin)
        let r = body.radius > 0 ? body.radius : body.half.norm
        guard abs(p.x) <= Double(grid.size.x) * 0.5 + r,
              abs(p.z) <= Double(grid.size.y) * 0.5 + r else { return nil }

        // Clip against BOTH limits of a finite water column. A dry high
        // bank and an object under a raised channel displace no liquid.
        var wet = Immersion()
        if body.radius > 0 {
            wet = sphereImmersion(body, center: p)
        } else {
            body.hullColumns { mid, up, weight in
                let local = p + frame.inverse(mid)
                guard let s = state.sample(at: V2(Float(local.x), Float(local.z)), settings: grid),
                      s.depth > BasinState.dryDepth else { return }
                let low = max(-1, (Double(s.bed) - local.y) / up.y)
                let high = min(1, (Double(s.elevation) - local.y) / up.y)
                guard high > low else { return }
                let portion = 0.5 * (high - low) * weight
                wet.fraction += portion
                wet.moment += (mid + up * (0.5 * (low + high))) * portion
            }
        }
        guard wet.fraction > 1e-12 else { return nil }

        // Scatter the opposite drag to the same wet footprint whose
        // velocities drive the hull. The effective inverse mass of this
        // weighted velocity is sum(w_i² / m_i), including shallow films.
        let center = p + frame.inverse(wet.moment / wet.fraction)
        let xz = V2(Float(center.x), Float(center.z))
        let support = max(2 * grid.cellSize, min(Float(r), 16 * grid.cellSize))
        let footprint = state.wetFootprint(xz, radius: support, settings: grid)
        var shares = [Share]()
        var total = 0.0, mean = Pair.zero, flow = Pair.zero
        for (i, influence) in footprint {
            let cell = state.cells[i]
            guard cell.x > BasinState.dryDepth else { continue }
            let floor = Double(state.bed[i])
            guard floor < p.y + r, floor + Double(cell.x) > p.y - r else { continue }
            let mass = reaction.massPerDepth * Double(cell.x)
            let current = Pair(Double(cell.y), Double(cell.z)) / Double(cell.x)
                + (reaction.momentum[i] ?? .zero) / mass
            let offset = grid.center(column: i % grid.columns, row: i / grid.columns) - xz
            let distance = (offset * offset).sum().squareRoot()
            let radial = distance > 1e-6 ? Pair(offset / distance) : .zero
            let weight = Double(influence) * mass
            total += weight
            mean += weight * radial
            flow += weight * current
            shares.append(Share(index: i, mass: mass, velocity: current, radial: radial, weight: weight))
        }
        guard total > 0 else { return nil }
        flow /= total
        wet.flow = frame.rotate(D3(flow.x, 0, flow.y)) * wet.fraction
        var inverse = 0.0
        for j in shares.indices {
            shares[j].weight /= total
            inverse += shares[j].weight * shares[j].weight / shares[j].mass
        }
        return Contact(immersion: wet, shares: shares, inverseMass: inverse, meanRadial: mean / total)
    }

    @discardableResult
    mutating func exchange(with body: inout RigidBody, contact: Contact, settings: WorldPhysics, dt: Double) -> WaterDrag {
        var drag = body.applyWaterLoad(contact.immersion, settings: settings, dt: dt, inverseWaterMass: contact.inverseMass)
        guard drag.impulse != .zero else { return drag }
        let j = frame.inverse(drag.impulse)
        let opposite = -Pair(j.x, j.z)
        // A plunging hull pushes the surface radially. Remove the mean
        // radial direction first so an asymmetric bank cannot manufacture
        // horizontal momentum. Bound the work by dissipated vertical drag.
        var amplitude = abs(j.y)
        let sign = j.y >= 0 ? 1.0 : -1.0
        if amplitude > 0 {
            var quadratic = 0.0, linear = 0.0
            for cell in contact.shares {
                let direction = (cell.radial - contact.meanRadial) * (cell.weight * sign)
                let after = cell.velocity + opposite * (cell.weight / cell.mass)
                linear += (after * direction).sum()
                quadratic += 0.5 * (direction * direction).sum() / cell.mass
            }
            let energy = drag.dissipated * (j.y * j.y / j.projected(on: j))
            if amplitude * (linear + quadratic * amplitude) > energy {
                let root = sqrt(linear * linear + 4 * quadratic * energy)
                amplitude = linear >= 0 ? 2 * energy / (linear + root) : (root - linear) / (2 * quadratic)
            }
            // Only the remainder is lost. The redirected part is in the
            // resolved surface motion and will be accounted for downstream.
            drag.dissipated = max(0, drag.dissipated - amplitude * (linear + quadratic * amplitude))
        }
        for cell in contact.shares {
            let radial = (cell.radial - contact.meanRadial) * (sign * amplitude)
            reaction.momentum[cell.index, default: .zero] += (opposite + radial) * cell.weight
        }
        return drag
    }
}

extension Game {
    var orderedBasins: [String] {
        if let basinIDs { return basinIDs }
        let ids = orderedIDs.filter { entities[$0]?.basin != nil }
        basinIDs = ids
        return ids
    }

    func physicsBasins() -> [BasinDomain] {
        orderedBasins.compactMap { id in
            guard let tank = entities[id], let settings = tank.basin, let state = basinState(id) else { return nil }
            return BasinDomain(tank, settings: settings, state: state, density: physics.waterDensity)
        }
    }

    func applyBasinReactions(_ impulses: [BasinReaction]) {
        for response in impulses {
            let id = response.id
            guard let settings = entities[id]?.basin else { continue }
            basinStates[id, default: BasinState(settings: settings)]
                .applyReaction(response.momentum, massPerDepth: response.massPerDepth)
            basinMeshes[id] = nil
        }
    }
}
