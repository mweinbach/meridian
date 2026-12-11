import Foundation

/// Depth-averaged Saint-Venant equations on a square grid. Each interior
/// face is solved once, with its mass and advective momentum flux shared
/// by both cells. Only the hydrostatic force on the bed differs by side.
struct BasinStepper {
    static let maximumSteps = 512
    let columns, rows: Int
    let spacing, gravity, resistance: Float
    let highResolution: Bool

    init(_ s: BasinSettings, gravity: Float) {
        columns = s.columns
        rows = s.rows
        spacing = s.cellSize
        self.gravity = gravity
        resistance = gravity * s.friction * s.friction
        highResolution = s.highResolution
    }

    /// Cell-center to face changes in (free-surface height, u, v).
    private struct Slope {
        var x = V3.zero, z = V3.zero
    }

    func advance(_ cells: inout [V3], bed: [Float], air: inout [Float],
                 kinematicViscosity: Double = 0) -> (steps: Int, heat: Double) {
        var primitive = [V4](repeating: .zero, count: cells.count)
        var slope = [Slope](repeating: Slope(), count: highResolution ? cells.count : 0)
        var stage = [V3](repeating: .zero, count: slope.count)
        var stageAir = [Float](repeating: 0, count: highResolution ? air.count : 0)
        var concentration = [Float](repeating: 0, count: air.count)
        var diffusion = kinematicViscosity > 0
            ? BasinViscosity(columns: columns, rows: rows, spacing: spacing, viscosity: kinematicViscosity) : nil
        var heat = 0.0
        var remaining = Float(Game.timeStep), steps = 0
        while remaining > 0 && steps < Self.maximumSteps {
            let rate = reconstruct(cells, bed, &primitive, &slope)
            guard rate > 0 else { break }
            // The four outgoing discharges sum to at most 2 h * rate.
            // Leave at least a tenth of the water in the donor cell.
            let limit = spacing * 0.45
            let dt = min(remaining, limit / rate)
            if highResolution {
                // SSP RK2. A newly wetted front can demand a shorter second
                // Euler stage. Keep the combination convex and preserve the
                // full first-order time increment even in that case.
                for i in cells.indices { stage[i] = cells[i] }
                for i in air.indices { stageAir[i] = air[i] }
                transport(&stage, bed, primitive, slope, dt: dt, air: &stageAir, concentration: &concentration)
                let speed = reconstruct(stage, bed, &primitive, &slope)
                let second = speed > 0 ? min(dt, limit / speed) : dt
                transport(&stage, bed, primitive, slope, dt: second, air: &stageAir, concentration: &concentration)
                let weight = dt / (dt + second)
                for i in cells.indices {
                    // Preserve a stationary reach bit for bit even if a
                    // distant front shortened the second Euler stage.
                    let q = cells[i] + (stage[i] - cells[i]) * weight
                    cells[i] = resolved(q, dt: dt)
                }
                for i in air.indices { air[i] += (stageAir[i] - air[i]) * weight }
            } else {
                transport(&cells, bed, primitive, slope, dt: dt, air: &air, concentration: &concentration)
            }
            // Only the accepted state exchanges momentum. Neither the
            // provisional Runge-Kutta stage nor the air tracer gets a pass.
            heat += diffusion?.diffuse(&cells, bed: bed, dt: Double(dt)) ?? 0
            remaining -= dt
            steps += 1
        }
        return (steps, heat)
    }

    /// Each primitive (h,u,v,sqrt(g h)) is reused by four faces while
    /// the conserved array accumulates the next state in place.
    private func reconstruct(_ cells: [V3], _ bed: [Float], _ p: inout [V4], _ slope: inout [Slope]) -> Float {
        var fastest: Float = 0
        for i in cells.indices {
            let q = cells[i]
            guard q.x > BasinState.dryDepth else { p[i] = .zero; continue }
            let inv: Float = 1 / q.x
            let u = q.y * inv, v = q.z * inv, c = (gravity * q.x).squareRoot()
            p[i] = V4(q.x, u, v, c)
            // A rarefaction into a dry bed travels at u ± 2c.
            fastest = max(fastest, max(abs(u), abs(v)) + 2 * c)
        }
        guard highResolution else { return fastest }
        var expansion: Float = 0
        for row in 0..<rows {
            for col in 0..<columns {
                let i = row * columns + col, q = p[i]
                var d = Slope()
                if q.x > 0 {
                    if col > 0 && col + 1 < columns { d.x = gradient(p, bed, i, 1) }
                    if row > 0 && row + 1 < rows { d.z = gradient(p, bed, i, columns) }
                    let speed = max(abs(q.y) + abs(d.x.y), abs(q.z) + abs(d.z.z))
                    let h = q.x + max(abs(d.x.x), abs(d.z.x))
                    fastest = max(fastest, speed + 2 * (gravity * h).squareRoot())
                    // HLL outflow across a reconstructed face is bounded
                    // by hFace * (fastest + outwardVelocity) / 2. Summing
                    // opposite faces cancels the mean velocity, leaving
                    // only expansion from their antisymmetric slopes.
                    let stretch = (q.y * d.x.x + q.z * d.z.x) / q.x
                    expansion = max(expansion, d.x.y + d.z.z + stretch)
                }
                slope[i] = d
            }
        }
        return fastest + 0.5 * expansion
    }

    /// Monotonized centered slopes on the free surface, not the water
    /// depth. Resolve discontinuous wet/dry interfaces at first order.
    @inline(__always) private func gradient(_ p: [V4], _ bed: [Float], _ i: Int, _ offset: Int) -> V3 {
        let a = p[i - offset], b = p[i], c = p[i + offset]
        guard a.x > 0, c.x > 0 else { return .zero }
        func limited(_ l: Float, _ r: Float) -> Float {
            guard l * r > 0 else { return 0 }
            let centered = 0.25 * abs(l + r)
            return copysignf(min(centered, 0.75 * min(abs(l), abs(r))), l)
        }
        let left = (b.x - a.x) + (bed[i] - bed[i - offset])
        let right = (c.x - b.x) + (bed[i + offset] - bed[i])
        let change = limited(left, right)
        let depth = abs(change) <= Float.ulpOfOne * max(a.x, max(b.x, c.x))
            ? 0 : min(0.5 * b.x, max(-0.5 * b.x, change))
        return V3(depth, limited(b.y - a.y, c.y - b.y), limited(b.z - a.z, c.z - b.z))
    }

    @inline(__always) private func edge(_ p: V4, _ slope: V3) -> V4 {
        let h = p.x + slope.x
        return V4(h, p.y + slope.y, p.z + slope.z, (gravity * h).squareRoot())
    }

    private func transport(_ cells: inout [V3], _ bed: [Float], _ state: [V4], _ slope: [Slope], dt: Float,
                           air: inout [Float], concentration: inout [Float]) {
        let ratio = dt / spacing
        // The signed mass flux already includes the reconstructed water
        // level and bed step. Upwind the tracer on those exact same faces,
        // using concentrations from the start of the integration stage.
        for i in air.indices {
            concentration[i] = state[i].x > 0 ? max(0, air[i] / state[i].x) : 0
        }
        @inline(__always) func advect(_ i: Int, _ j: Int, _ volume: Float) {
            let transfer = volume * concentration[volume > 0 ? i : j]
            air[i] -= transfer
            air[j] += transfer
        }
        for row in 0..<rows {
            for column in 0..<columns {
                let i = row * columns + column
                let p = state[i]
                var q = cells[i]
                if highResolution {
                    // face() subtracts each face's hydrostatic pressure.
                    // Restore the difference within a sloping cell.
                    let pressure = 2 * ratio * gravity * p.x
                    q.y -= pressure * slope[i].x.x
                    q.z -= pressure * slope[i].z.x
                }
                if column == 0 { q.y += ratio * wall(p, outward: -p.y) }
                if row == 0 { q.z += ratio * wall(p, outward: -p.z) }
                if column + 1 < columns {
                    let j = i + 1
                    let l = highResolution ? edge(p, slope[i].x) : p
                    let r = highResolution ? edge(state[j], -slope[j].x) : state[j]
                    let flux = face(l, r, bedStep: bed[j] - bed[i], axis: 1)
                    if !air.isEmpty { advect(i, j, ratio * flux.left.x) }
                    q -= ratio * flux.left
                    cells[j] += ratio * flux.right
                } else { q.y -= ratio * wall(p, outward: p.y) }
                if row + 1 < rows {
                    let j = i + columns
                    let l = highResolution ? edge(p, slope[i].z) : p
                    let r = highResolution ? edge(state[j], -slope[j].z) : state[j]
                    let flux = face(l, r, bedStep: bed[j] - bed[i], axis: 2)
                    if !air.isEmpty { advect(i, j, ratio * flux.left.x) }
                    q -= ratio * flux.left
                    cells[j] += ratio * flux.right
                } else { q.z -= ratio * wall(p, outward: p.z) }
                // Both incoming neighbors have already sent their fluxes.
                // Apply Manning drag just once per full substep.
                cells[i] = resolved(q, dt: highResolution ? 0 : dt)
            }
        }
    }

    @inline(__always) private func resolved(_ q: V3, dt: Float) -> V3 {
        guard q.x > BasinState.dryDepth else { return V3(max(0, q.x), 0, 0) }
        if q.y == 0 && q.z == 0 { return q }
        let speed = (q.y * q.y + q.z * q.z).squareRoot() / q.x
        var loss = max(1, speed / BasinState.maximumSpeed)
        // Analytic quadratic drag cannot reverse a draining front.
        if resistance > 0 && dt > 0 {
            loss = max(loss, 1 + dt * resistance * speed / (q.x * cbrtf(q.x)))
        }
        return V3(q.x, q.y / loss, q.z / loss)
    }

    /// The reflected Riemann state reverses normal velocity. A wall
    /// cannot apply negative absolute pressure to a receding fluid.
    @inline(__always) private func wall(_ p: V4, outward u: Float) -> Float {
        p.x * max(-0.5 * gravity * p.x, u * (u + abs(u) + p.w))
    }

    @inline(__always) private func face(_ l: V4, _ r: V4, bedStep dz: Float, axis n: Int)
        -> (left: V3, right: V3) {
        if l.x == 0 && r.x == 0 { return (.zero, .zero) }
        // Reconstruct over the higher of the two bed elevations. Use
        // relative differences for precision on a high-altitude shelf.
        let a = max(0, l.x - max(0, dz)), b = max(0, r.x + min(0, dz))
        if a == 0 && b == 0 {
            var left = V3.zero, right = V3.zero
            left[n] = wall(l, outward: l[n])
            right[n] = wall(r, outward: -r[n])
            return (left, right)
        }
        if l[n] == 0 && r[n] == 0 && abs(a - b) <= 2 * Float.ulpOfOne * max(l.x, r.x) {
            return (.zero, .zero)
        }
        let ca = dz > 0 ? (gravity * a).squareRoot() : l.w
        let cb = dz < 0 ? (gravity * b).squareRoot() : r.w
        let u = l[n], v = r[n]
        let plus, minus: Float
        if a == 0 {
            plus = max(0, v + cb)
            minus = max(0, 2 * cb - v)
        } else if b == 0 {
            plus = max(0, u + 2 * ca)
            minus = max(0, ca - u)
        } else {
            plus = max(0, max(u + ca, v + cb))
            minus = max(0, max(ca - u, cb - v))
        }
        guard plus + minus > 0 else { return (.zero, .zero) }
        let inv: Float = 1 / (plus + minus)
        let alpha = plus * inv, beta = minus * inv
        // HLL flux expressed as two nonnegative outgoing discharges.
        // Transport tangential velocity upwind of their net flux.
        let fromLeft = a * (u + minus) * alpha
        let fromRight = b * (plus - v) * beta
        let flow = fromLeft - fromRight
        var flux = V3(flow, 0, 0)
        flux[n] = fromLeft * u - fromRight * v
        let transverse = 3 - n
        flux[transverse] = flow * (flow >= 0 ? l[transverse] : r[transverse])
        // Subtract each side's own resting pressure analytically before
        // accumulation. A level lake and dry terraces stay exactly still.
        let pressure = 0.5 * gravity * (b - a) * (b + a)
        var left = flux, right = flux
        left[n] += beta * pressure
        right[n] -= alpha * pressure
        return (left, right)
    }
}
