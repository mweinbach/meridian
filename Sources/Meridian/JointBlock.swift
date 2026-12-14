import Foundation

/// The rigid locks of one island of jointed bodies, solved together.
///
/// Row by row, a correction crosses one joint per iteration, so a heavy load
/// on a light chain converges at a rate set by the mass ratio and never
/// arrives. The locks of an island are linear in their impulses while the
/// poses are frozen for a slice, so J M⁻¹ Jᵀ is factored once per slice and
/// every iteration solves all of them exactly. Contacts, stops, motors and
/// springs still iterate against that.
///
/// The matrix is stored by envelope: each row from its first coupled column
/// to the diagonal. Joints are ordered outwards from an anchor, so a chain
/// has a narrow band and a ragdoll a small tree, and the Cholesky factor
/// fills nothing outside the envelope.
struct JointBlock {
    /// Indices into the slice's rows, in elimination order.
    var rows: [Int] = []
    private(set) var factored = false
    private var first: [Int] = [], start: [Int] = []
    private var values: [Double] = [], x: [Double] = []

    /// Above this many stored entries the island is left to the iteration.
    static let budget = 400_000

    mutating func clear() {
        rows.removeAll(keepingCapacity: true)
        factored = false
    }

    /// `seen` is scratch of one entry per body, all −1 on entry and on exit.
    mutating func factor(_ all: [JointRow], seen: inout [Int]) {
        let n = rows.count
        factored = false
        guard n > 0 else { return }
        first.removeAll(keepingCapacity: true)
        start.removeAll(keepingCapacity: true)
        var size = 0
        for p in 0..<n {
            let row = all[rows[p]]
            var f = p
            if row.massA > 0 {
                if seen[row.i] < 0 { seen[row.i] = p }
                f = min(f, seen[row.i])
            }
            if row.massB > 0 {
                if seen[row.j] < 0 { seen[row.j] = p }
                f = min(f, seen[row.j])
            }
            first.append(f)
            start.append(size - f)
            size += p - f + 1
        }
        for p in 0..<n {
            seen[all[rows[p]].i] = -1
            seen[all[rows[p]].j] = -1
        }
        guard size <= Self.budget else { return }
        values.removeAll(keepingCapacity: true)
        values.append(contentsOf: repeatElement(0, count: size))
        for p in 0..<n {
            let row = all[rows[p]], base = start[p]
            for q in first[p]...p {
                // A hair of compliance on the diagonal keeps a redundant
                // set, such as a door on two hinges, positive definite.
                var sum = q == p ? row.k * (1 + 1e-9) : row.coupling(all[rows[q]])
                let other = start[q]
                var c = max(first[p], first[q])
                while c < q {
                    sum -= values[base + c] * values[other + c]
                    c += 1
                }
                if q < p { values[base + q] = sum / values[other + q] }
                else {
                    guard sum > row.k * 1e-12 else { return }
                    values[base + p] = sum.squareRoot()
                }
            }
        }
        factored = true
    }

    private mutating func solve() {
        let n = rows.count
        for p in 0..<n {
            let base = start[p]
            var sum = x[p], c = first[p]
            while c < p {
                sum -= values[base + c] * x[c]
                c += 1
            }
            x[p] = sum / values[base + p]
        }
        var p = n - 1
        while p >= 0 {
            let base = start[p], value = x[p] / values[base + p]
            x[p] = value
            var c = first[p]
            while c < p {
                x[c] -= values[base + c] * value
                c += 1
            }
            p -= 1
        }
    }

    mutating func solveVelocity(_ all: inout [JointRow], _ bodies: inout [RigidBody]) -> Double {
        x.removeAll(keepingCapacity: true)
        for index in rows {
            let row = all[index]
            x.append(-(row.speed(bodies[row.i].motion, bodies[row.j].motion) + row.bias))
        }
        solve()
        var error = 0.0
        for (p, index) in rows.enumerated() {
            let delta = x[p], row = all[index]
            all[index].impulse += delta
            var motion = bodies[row.i].motion
            row.push(delta, &motion, &bodies[row.j].motion)
            bodies[row.i].motion = motion
            error = max(error, abs(delta) * row.k)
        }
        return error
    }

    mutating func solvePosition(_ all: inout [JointRow], _ shifts: inout [RigidMotion]) -> Double {
        x.removeAll(keepingCapacity: true)
        for index in rows {
            let row = all[index]
            x.append(row.correction - row.speed(shifts[row.i], shifts[row.j]))
        }
        solve()
        var error = 0.0
        for (p, index) in rows.enumerated() {
            let delta = x[p], row = all[index]
            all[index].displacement += delta
            var shift = shifts[row.i]
            row.push(delta, &shift, &shifts[row.j])
            shifts[row.i] = shift
            error = max(error, abs(delta) * row.k)
        }
        return error
    }
}
