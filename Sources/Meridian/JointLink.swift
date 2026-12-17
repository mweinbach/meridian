import Foundation

/// A joint bound to two body slots for one tick, with its frames expressed
/// on the bodies that carry the mass.
struct MechanismLink {
    let name: String
    let joint: Joint
    let i, j: Int
    /// Whether each end can move. A static end anchors its island.
    let freeA, freeB: Bool
    let slots: [JointSlot]

    /// A row for one of the six axes, without any role yet.
    func row(_ k: Int, slot: Int, index: Int, _ a: RigidBody, _ b: RigidBody, _ pose: JointPose, driven: Bool = false) -> JointRow {
        k < 3 ? JointRow(link: index, slot: slot, i: i, j: j, a, b, along: pose.axis(k), pose)
              : JointRow(link: index, slot: slot, i: i, j: j, a, b, about: pose.axis(k, driven: driven))
    }

    /// Append this slice's rows: the locks, then everything else with its
    /// response reduced by them. A resumed load is cut to the present bounds
    /// of its row, so a stop resumes only while it is still engaged and a
    /// motor never starts above its present maximum.
    func build(index: Int, _ a: RigidBody, _ b: RigidBody, _ pose: JointPose, dt: Double, loads: [Double]?,
               answers: Bool = true, span: SliceSpan? = nil, projectsStops: Bool = true,
               into rows: inout [JointRow], scratch: inout [Double]) {
        let all = joint.linear + joint.angular
        let first = rows.count
        for (n, slot) in slots.enumerated() where slot.role == .lock {
            var row = self.row(slot.axis, slot: n, index: index, a, b, pose)
            guard row.free > 1e-30 else { continue }
            row.lock(error: pose.coordinate(slot.axis))
            row.block = true
            if let loads { row.impulse = loads[n] * dt }
            rows.append(row)
        }
        let locks = rows.count - first
        let held = locks > 0 && slots.count > locks && Self.factor(rows[first...], into: &scratch)
        for (n, slot) in slots.enumerated() where slot.role != .lock {
            let k = slot.axis
            var row: JointRow
            switch slot.role {
            case .lock: continue
            case .limit: row = self.row(k, slot: n, index: index, a, b, pose)
            case .cone:
                guard let axis = pose.swingAxis else { continue }
                row = JointRow(link: index, slot: n, i: i, j: j, a, b, about: axis)
            case .motor: row = self.row(k, slot: n, index: index, a, b, pose, driven: true)
            case .spring: row = self.row(k, slot: n, index: index, a, b, pose)
            case .drive: continue
            }
            guard row.free > 1e-30 else { continue }
            if held {
                row.reduced = Self.reduce(row, by: rows[first..<first + locks], scratch: &scratch)
                if answers { row.answered(by: first..<first + locks, scratch) }
            }
            switch slot.role {
            case .lock: continue
            case .limit:
                guard row.limit(all[k].limit!, at: pose.coordinate(k), approach: row.speed(a.motion, b.motion), dt: dt,
                                span: span, speculativeProjection: projectsStops)
                else { continue }
            case .cone:
                guard let most = pose.coneLimit(joint), let edge = joint.angular[1].limit else { continue }
                let cone = Joint.Limit(lower: -1e30, upper: most, restitution: edge.restitution, stiffness: edge.stiffness,
                                       damping: edge.damping)
                guard row.limit(cone, at: pose.swing, approach: row.speed(a.motion, b.motion), dt: dt, span: span,
                                speculativeProjection: projectsStops) else { continue }
            case .motor:
                if let motor = all[k].motor {
                    row.bias = -motor.velocity
                    row.bound(motor.maxForce * dt)
                    row.drives = true
                } else { row.bound((all[k].friction ?? 0) * dt) }
            case .spring:
                var error = pose.coordinate(k) - all[k].spring!.target
                if k >= 3 { error = error.remainder(dividingBy: 2 * .pi) }
                guard row.spring(all[k].spring!, error: error, dt: dt, span: span, closing: row.speed(a.motion, b.motion)) else { continue }
            case .drive: continue
            }
            if let loads { row.impulse = min(row.upper, max(row.lower, loads[n] * dt)) }
            rows.append(row)
        }
        if let drive = joint.drive {
            turn(drive, index: index, a, b, pose, locks: held ? rows[first..<first + locks] : rows[first..<first], dt: dt,
                 loads: loads, answers: answers, span: span, into: &rows, scratch: &scratch)
        }
        guard loads != nil else { return }
        if joint.breakForce != nil || joint.breakTorque != nil {
            // A resumed load alone never breaks the connection.
            let (force, torque) = JointRow.transmitted(rows[first...])
            var scale = 1.0
            if let most = joint.breakForce, force.norm > 0.999 * most * dt { scale = 0.999 * most * dt / force.norm }
            if let most = joint.breakTorque, torque.norm > 0.999 * most * dt { scale = min(scale, 0.999 * most * dt / torque.norm) }
            if scale < 1 { for r in first..<rows.count { rows[r].impulse *= scale } }
        }
        // Locks do not lead: the position pass restores them exactly, and a
        // tension kept in joint axes that have since turned would shake a
        // light link under a heavy load.
        for r in first..<rows.count where rows[r].leads && !rows[r].block { rows[r].resumed = rows[r].impulse }
    }

    /// The orientation drive: three springs about the principal axes of the
    /// pair's turning response with the locks holding. About those axes the
    /// three do not disturb one another, and each has the inertia it really
    /// turns, so a drive given as a frequency keeps that frequency whether it
    /// rolls a limb about its own length or swings it from one end. Its kept
    /// load is one torque vector in world axes, spread over the three slots.
    private func turn(_ drive: Joint.OrientationDrive, index: Int, _ a: RigidBody, _ b: RigidBody, _ pose: JointPose,
                      locks: ArraySlice<JointRow>, dt: Double, loads: [Double]?, answers: Bool, span: SliceSpan?,
                      into rows: inout [JointRow], scratch: inout [Double]) {
        let base = slots.count - 3
        let units = [D3(1, 0, 0), D3(0, 1, 0), D3(0, 0, 1)]
        let trial = units.map { JointRow(link: index, slot: base, i: i, j: j, a, b, about: $0) }
        var m = (D3.zero, D3.zero, D3.zero)
        // Each trial row's part held back by the locks, three vectors of at most six.
        var held = [Double](repeating: 0, count: 18)
        for k in 0..<3 {
            _ = Self.reduce(trial[k], by: locks, scratch: &scratch)
            for p in 0..<locks.count { held[6 * k + p] = scratch[36 + p] }
        }
        func entry(_ k: Int, _ l: Int) -> Double {
            var sum = k == l ? trial[k].free : trial[k].coupling(trial[l])
            for p in 0..<locks.count { sum -= held[6 * k + p] * held[6 * l + p] }
            return sum
        }
        m.0 = D3(entry(0, 0), entry(0, 1), entry(0, 2))
        m.1 = D3(m.0.y, entry(1, 1), entry(1, 2))
        m.2 = D3(m.0.z, m.1.z, entry(2, 2))
        let (values, axes) = principalAxes(m)
        let turned = pose.error(from: drive.target)
        let error = pose.bx * turned.x + pose.by * turned.y + pose.bz * turned.z
        let kept = loads.map { D3($0[base], $0[base + 1], $0[base + 2]) }
        for (k, axis) in [axes.0, axes.1, axes.2].enumerated() {
            var row = JointRow(link: index, slot: base + k, i: i, j: j, a, b, about: axis)
            // About an axis the joint's own locks hold there is nothing to
            // drive, and a row there would answer every stray speed between
            // the iteration's lock solves a million times over.
            guard row.free > 1e-30, values[k] > row.free * 1e-4 else { continue }
            row.reduced = min(row.free, values[k])
            if answers, !locks.isEmpty {
                _ = Self.reduce(row, by: locks, scratch: &scratch)
                row.answered(by: locks.indices, scratch)
            }
            guard row.spring(drive.spring, error: error.projected(on: axis), dt: dt, span: span,
                             closing: row.speed(a.motion, b.motion)) else { continue }
            row.vector = true
            if let kept { row.impulse = min(row.upper, max(row.lower, kept.projected(on: axis) * dt)) }
            rows.append(row)
        }
    }

    /// Cholesky factor of the coupling among one joint's locks, at most six,
    /// row by row into `scratch`. False when they are not independent.
    private static func factor(_ locks: ArraySlice<JointRow>, into scratch: inout [Double]) -> Bool {
        let n = locks.count, base = locks.startIndex
        if scratch.count < 48 { scratch = Array(repeating: 0, count: 48) }
        for p in 0..<n {
            for q in 0...p {
                var sum = q == p ? locks[base + p].free : locks[base + p].coupling(locks[base + q])
                for c in 0..<q { sum -= scratch[6 * p + c] * scratch[6 * q + c] }
                if q < p { scratch[6 * p + q] = sum / scratch[6 * q + q] }
                else {
                    guard sum > locks[base + p].free * 1e-9 else { return false }
                    scratch[6 * p + p] = sum.squareRoot()
                }
            }
        }
        return true
    }

    /// A row's response with the joint's locks holding: its own, less what
    /// the locks give back. The Schur complement of the factor above.
    private static func reduce(_ row: JointRow, by locks: ArraySlice<JointRow>, scratch: inout [Double]) -> Double {
        let n = locks.count, base = locks.startIndex
        var taken = 0.0
        for p in 0..<n {
            var sum = row.coupling(locks[base + p])
            for c in 0..<p { sum -= scratch[6 * p + c] * scratch[36 + c] }
            sum /= scratch[6 * p + p]
            scratch[36 + p] = sum
            taken += sum * sum
        }
        return max(row.free - taken, row.free * 1e-6)
    }
}

extension JointRow {
    /// Keep what the joint's locks give back to this row, from what `reduce`
    /// just left in `scratch`: the factor of the locks and this row's
    /// coupling to them, half solved.
    fileprivate mutating func answered(by locks: Range<Int>, _ scratch: [Double]) {
        let n = locks.count
        var p = n - 1
        while p >= 0 {
            var sum = scratch[36 + p]
            for q in (p + 1)..<n { sum -= scratch[6 * q + p] * relief[q] }
            relief[p] = sum / scratch[6 * p + p]
            p -= 1
        }
        held = locks
    }

    /// Net linear and angular impulse a run of rows carries, in world axes.
    static func transmitted(_ rows: ArraySlice<JointRow>) -> (force: D3, torque: D3) {
        var force = D3.zero, torque = D3.zero
        for row in rows {
            if row.turning { torque += row.direction * row.impulse } else { force += row.direction * row.impulse }
        }
        return (force, torque)
    }
}
