import Foundation

/// Implicit horizontal shear diffusion. For two neighboring columns the
/// flux of momentum per unit density is ν * wetHeight * (u₂ - u₁) / dx.
/// Solving for both velocities at the new time keeps the exchange bounded
/// even when the diffusion time is much shorter than a gravity-wave step.
struct BasinViscosity {
    private typealias Pair = SIMD2<Double>
    private struct Row {
        var mean = Pair.zero
        var share = 0.0
        var result = V2.zero
    }
    private let columns, rows: Int
    private let rate: Double
    private var line: [Row]

    init(columns: Int, rows: Int, spacing: Float, viscosity: Double) {
        self.columns = columns
        self.rows = rows
        rate = viscosity / (Double(spacing) * Double(spacing))
        line = Array(repeating: Row(), count: max(columns, rows))
    }

    /// Use the same energy units as BasinState.energyDensitySum. The caller
    /// converts the net accepted loss to joules with cell area and density.
    mutating func diffuse(_ cells: inout [V3], bed: [Float], dt: Double) -> Double {
        let weight = dt * rate
        var loss = 0.0
        for z in 0..<rows {
            loss += sweep(&cells, bed, start: z * columns, stride: 1, count: columns, weight: weight)
        }
        for x in 0..<columns {
            loss += sweep(&cells, bed, start: x, stride: columns, count: rows, weight: weight)
        }
        return loss
    }

    private mutating func sweep(_ cells: inout [V3], _ bed: [Float], start: Int, stride: Int,
                                count: Int, weight: Double) -> Double {
        var loss = 0.0, first = 0
        while first < count {
            if cells[start + first * stride].x <= BasinState.dryDepth { first += 1; continue }
            var j = first, deepest = first
            var carriedDepth = 0.0, carriedFlux = Pair.zero
            // Eliminate the previous neighbor of each tridiagonal row.
            // Carry a positive reduced mass instead of subtracting two
            // nearly equal diagonal entries at very high viscosity.
            while true {
                let i = start + j * stride, q = cells[i]
                let mass = Double(q.x) + carriedDepth
                let flux = Pair(Double(q.y), Double(q.z)) + carriedFlux
                if q.x > cells[start + deepest * stride].x { deepest = j }
                var coupling = 0.0
                if j + 1 < count {
                    let next = i + stride
                    let height = BasinState.overlap(q.x, cells[next].x, step: bed[next] - bed[i])
                    if height > BasinState.dryDepth { coupling = weight * Double(height) }
                }
                let share = coupling / (mass + coupling)
                line[j].mean = flux / mass
                line[j].share = share
                j += 1
                if coupling == 0 { break }
                carriedDepth = mass * share
                carriedFlux = flux * share
            }
            // A closed bank ends the solve. Restart on the next wet reach
            // without carrying either momentum or rounding error across it.
            if j > first + 1 {
                loss += accept(&cells, start: start, stride: stride, range: first..<j, deepest: deepest)
            }
            first = j
        }
        return loss
    }

    private mutating func accept(_ cells: inout [V3], start: Int, stride: Int,
                                 range: Range<Int>, deepest: Int) -> Double {
        var velocity = Pair.zero, residual = Pair.zero, loss = 0.0
        for j in range.reversed() {
            let q = cells[start + j * stride], h = Double(q.x)
            velocity = line[j].mean + (velocity - line[j].mean) * line[j].share
            let stored = V2(velocity * h)
            line[j].result = stored
            let before = Pair(Double(q.y), Double(q.z)), after = Pair(stored)
            let change = before - after
            residual += change
            loss += (change * (before + after)).sum() / (2 * h)
        }
        // Round only once per cell. Place any accumulated Float rounding
        // remainder where it causes the smallest possible velocity change.
        let h = cells[start + deepest * stride].x
        let prior = Pair(line[deepest].result), cap = V2(repeating: h * BasinState.maximumSpeed)
        line[deepest].result = V2(prior + residual).clamped(lowerBound: -cap, upperBound: cap)
        let corrected = Pair(line[deepest].result)
        loss += ((prior - corrected) * (prior + corrected)).sum() / (2 * Double(h))
        // An exact implicit solve is contractive. Reject a sub-ULP exchange
        // if the rounded velocities would instead create kinetic energy.
        guard loss > 0 else { return 0 }
        for j in range {
            let i = start + j * stride
            cells[i].y = line[j].result.x
            cells[i].z = line[j].result.y
        }
        return loss
    }
}
