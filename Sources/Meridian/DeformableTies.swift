import Foundation

/// Ties between particles and dynamic rigid bodies. The rigid step has
/// already moved each body for this tick, so the solver works on a copy:
/// it moves the copy with the body's real mass and inertia, and what that
/// took becomes a change of the body's velocity for the next rigid step.
extension DeformableSolver {
    /// Where a tie's point on its body is `back` seconds before the tick ends.
    func anchor(_ tie: DeformableAttachment, _ mass: DeformableMass, back: Double) -> (point: D3, arm: D3) {
        var arm = tie.arm
        if mass.angular != .zero { arm = Quaternion(rotationVector: mass.angular * -back).rotate(arm) }
        arm += mass.turn.crossed(with: arm)
        return (mass.body.position - mass.linear * back + mass.sweepShift + mass.shift + arm, arm)
    }

    /// Bring a particle and its point on a body together, each moving by
    /// its share of the inverse mass, the body's including its inertia.
    mutating func attach(_ frame: inout DeformableFrame, _ index: Int, back: Double, h: Double) {
        let tie = frame.attachments[index], mass = frame.masses[tie.mass], body = mass.body
        let (point, arm) = anchor(tie, mass, back: back)
        let d = x[tie.particle] - point, length = d.norm
        guard length > 1e-12 else { return }
        let n = d / length, lever = arm.crossed(with: n)
        let wb = body.inverseMass + (lever * body.inverseInertia(lever)).sum()
        let wp = weight[tie.particle]
        guard wp + wb > 0 else { return }
        let push = n * (length / (wp + wb))
        x[tie.particle] -= push * wp
        frame.masses[tie.mass].shift += push * body.inverseMass
        frame.masses[tie.mass].turn += body.inverseInertia(arm.crossed(with: push))
        let impulse = n * (length * Self.transfer(wp, wb, h: h))
        frame.masses[tie.mass].kick += impulse * body.inverseMass
        frame.masses[tie.mass].twist += body.inverseInertia(arm.crossed(with: impulse))
    }

    /// No particle of a rope held at two places can be further from either
    /// than the rope between them is long. Pulled tight, that leaves only
    /// the straight line: the load a tether carries between the holders
    /// straightens the rope, which the links alone, feeling none of that
    /// load, would leave bowed. A particle lying on something is left to it.
    mutating func reach(_ span: (a: Int, b: Int, length: Double)) {
        guard span.b > span.a + 1 else { return }
        let step = span.length / Double(span.b - span.a)
        for i in (span.a + 1)..<span.b where weight[i] > 0 && touched[i] == Self.untouched {
            for (holder, links) in [(span.a, i - span.a), (span.b, span.b - i)] {
                let d = x[i] - x[holder], far = (d * d).sum().squareRoot(), limit = step * Double(links)
                if far > limit { x[i] = x[holder] + d * (limit / far) }
            }
        }
    }

    /// Where a holder of a rope is when the tick ends.
    private func end(_ frame: DeformableFrame, _ e: DeformableTether.End) -> (point: D3, arm: D3, tie: Int?) {
        switch e {
        case .pin(let k): return (frame.pins[k].target, .zero, nil)
        case .attachment(let k):
            let found = anchor(frame.attachments[k], frame.masses[frame.attachments[k].mass], back: 0)
            return (found.point, found.arm, k)
        }
    }

    private func inverse(_ frame: DeformableFrame, _ e: (point: D3, arm: D3, tie: Int?), along n: D3) -> Double {
        guard let k = e.tie else { return 0 }
        let body = frame.masses[frame.attachments[k].mass].body, lever = e.arm.crossed(with: n)
        return body.inverseMass + (lever * body.inverseInertia(lever)).sum()
    }

    /// Rebuild contact points in link order. A path through these supports
    /// can be taut even when the straight distance between holders is short.
    /// No wrap history is needed to resume a saved rope.
    func routeTethers(_ frame: inout DeformableFrame) {
        // Routing samples the saved span before the first solve. It is
        // independent of the moving contact allowance for that slice.
        var routeWork = DeformableContactWork()
        let skin = settings.resolvedThickness
        let margin = skin + min(0.1 * skin, 0.002)
        func particle(_ e: DeformableTether.End) -> Int {
            switch e {
            case .pin(let i): return frame.pins[i].particle
            case .attachment(let i): return frame.attachments[i].particle
            }
        }
        for k in frame.tethers.indices {
            let tether = frame.tethers[k]
            frame.tethers[k].guides.removeAll(keepingCapacity: false)
            guard settings.collisions != false, !frame.colliders.isEmpty else { continue }
            let first = particle(tether.a), last = particle(tether.b)
            var guides = [DeformableTether.Guide]()
            var hits = [FaceHit]()
            for i in first..<last {
                let a = x[i], b = x[i + 1]
                var best: (hit: FaceHit, collider: Int)?
                for j in frame.colliders.indices {
                    let obstacle = frame.colliders[j]
                    if let mask = obstacle.exempt, i + 1 < mask.count, mask[i] || mask[i + 1] { continue }
                    let reach = obstacle.body.extent + D3(repeating: margin)
                    let center = obstacle.body.position
                    if (pointwiseMin(a, b) - center - reach).max() > 0 ||
                        (center - pointwiseMax(a, b) - reach).max() > 0 { continue }
                    hits.removeAll(keepingCapacity: true)
                    if let mesh = obstacle.body.triangleSurface {
                        Self.meshHits(mesh, collider: obstacle, h: 0, skin: margin,
                                      start: (a, b, b), end: (a, b, b), rope: true, into: &hits, work: &routeWork)
                    } else if let hit = Self.linkHit(obstacle, h: 0, skin: margin, from: a, b, to: a, b, work: &routeWork) {
                        hits.append(hit)
                    }
                    for hit in hits where hit.depth > (best?.hit.depth ?? 0) { best = (hit, j) }
                }
                guard let best else { continue }
                let hit = best.hit
                let point = hit.onTriangle + hit.normal * (hit.depth + skin - margin)
                if let previous = guides.last, (previous.point - point).norm < 1e-6 { continue }
                if (point - x[first]).norm < 1e-6 || (point - x[last]).norm < 1e-6 { continue }
                guides.append(.init(point: point, collider: best.collider))
            }
            frame.tethers[k].guides = guides
        }
    }

    private struct RoutedConstraint {
        var length = 0.0, inverse = 0.0, parting = 0.0
        var loads = [(index: Int, force: D3, torque: D3)]()
    }

    /// The negative gradient of path length is one tangent at each end and
    /// the difference of adjacent tangents at a guide. Sum contributions on
    /// the same body before computing effective mass, including their torque.
    private func routedConstraint(_ tether: DeformableTether, _ frame: DeformableFrame,
                                  starts: [D3] = []) -> RoutedConstraint {
        let a = end(frame, tether.a), b = end(frame, tether.b)
        var route = RoutedConstraint()
        var points = [a.point]
        for guide in tether.guides {
            let collider = frame.colliders[guide.collider]
            var p = guide.point
            if let m = collider.mass {
                let mass = frame.masses[m]
                p += mass.sweepShift + mass.shift + mass.turn.crossed(with: p - mass.body.position)
            }
            points.append(p)
        }
        points.append(b.point)
        var incoming = D3.zero
        for i in points.indices {
            var outgoing = D3.zero
            if i + 1 < points.count {
                let d = points[i + 1] - points[i], distance = d.norm
                route.length += distance
                if distance > 1e-10 { outgoing = d / distance }
            }
            let pull = outgoing - incoming
            incoming = outgoing
            let slot: Int?
            if i == 0 || i == points.count - 1 {
                let side = i == 0 ? tether.a : tether.b
                switch side {
                case .pin(let k):
                    if !starts.isEmpty {
                        let speed = (frame.pins[k].target - starts[k]) / Game.timeStep
                        route.parting -= (speed * pull).sum()
                    }
                    slot = nil
                case .attachment(let k): slot = frame.attachments[k].mass
                }
            } else {
                let support = frame.colliders[tether.guides[i - 1].collider]
                slot = support.mass
                if slot == nil { route.parting -= (support.velocity(at: points[i]) * pull).sum() }
            }
            guard let slot else { continue }
            let arm = points[i] - frame.masses[slot].body.position
            let torque = arm.crossed(with: pull)
            if let j = route.loads.firstIndex(where: { $0.index == slot }) {
                route.loads[j].force += pull
                route.loads[j].torque += torque
            } else {
                route.loads.append((slot, pull, torque))
            }
        }
        for load in route.loads {
            let m = frame.masses[load.index]
            route.inverse += m.body.inverseMass * (load.force * load.force).sum()
            route.inverse += (load.torque * m.body.inverseInertia(load.torque)).sum()
            route.parting -= (load.force * (m.linear + m.ahead) + load.torque * m.angular).sum()
        }
        return route
    }

    /// Hold two holders of a rope no further apart than the rope between
    /// them, where the tick ends. The distance a body is moved is an error
    /// of where the rigid step left it, to be made up over the next tick,
    /// along the rope as it lies now: a pull along where the rope lay a
    /// moment ago would push a swinging load along its path.
    func limit(_ frame: inout DeformableFrame, _ index: Int) {
        let tether = frame.tethers[index]
        if !tether.guides.isEmpty {
            let path = routedConstraint(tether, frame)
            if path.length > tether.length * (1 - 5e-4) - 1e-4 { frame.tethers[index].taut = true }
            guard path.length > tether.length, path.inverse > 1e-12 else { return }
            let correction = (path.length - tether.length) / path.inverse
            for load in path.loads {
                let i = load.index, body = frame.masses[i].body
                let shift = load.force * (body.inverseMass * correction)
                let turn = body.inverseInertia(load.torque * correction)
                frame.masses[i].shift += shift
                frame.masses[i].turn += turn
                frame.masses[i].kick += shift / Game.timeStep
                frame.masses[i].twist += turn / Game.timeStep
            }
            return
        }
        let a = end(frame, tether.a), b = end(frame, tether.b)
        let d = b.point - a.point, length = d.norm
        // Straight to within a hair counts as taut, or a load hanging still
        // would be caught one tick and dropped the next.
        if length > tether.length * (1 - 5e-4) - 1e-4 { frame.tethers[index].taut = true }
        guard length > tether.length else { return }
        let n = d / length, wa = inverse(frame, a, along: n), wb = inverse(frame, b, along: n)
        guard wa + wb > 0 else { return }
        let push = n * ((length - tether.length) / (wa + wb)), rate = 1 / Game.timeStep
        for (side, sign) in [(a, 1.0), (b, -1.0)] {
            guard let k = side.tie else { continue }
            let m = frame.attachments[k].mass, body = frame.masses[m].body
            let linear = push * (sign * body.inverseMass), angular = body.inverseInertia(side.arm.crossed(with: push * sign))
            frame.masses[m].shift += linear
            frame.masses[m].turn += angular
            frame.masses[m].kick += linear * rate
            frame.masses[m].twist += angular * rate
        }
    }

    /// A rope that was pulled straight stops its holders flying apart: the
    /// speed at which they separate is taken out, as an inelastic rope does.
    /// The speed counted includes what gravity will add over the next tick:
    /// the rope must hold the load through that tick, not notice a tick
    /// late that it fell. A late pull is off the rope's line by the angle
    /// the load swung meanwhile, and that feeds a swing.
    func settle(_ frame: inout DeformableFrame, starts: [D3]) {
        guard frame.tethers.contains(where: \.taut) else { return }
        var linear = [D3](repeating: .zero, count: frame.masses.count), angular = linear
        func velocity(_ e: DeformableTether.End, _ arm: D3) -> D3 {
            switch e {
            case .pin(let k): return (frame.pins[k].target - starts[k]) / Game.timeStep
            case .attachment(let k):
                let m = frame.attachments[k].mass, mass = frame.masses[m]
                return mass.linear + mass.ahead + linear[m] + (mass.angular + angular[m]).crossed(with: arm)
            }
        }
        for _ in 0..<4 {
            for tether in frame.tethers where tether.taut {
                if !tether.guides.isEmpty {
                    let path = routedConstraint(tether, frame, starts: starts)
                    var parting = path.parting
                    for load in path.loads {
                        parting -= (load.force * linear[load.index] + load.torque * angular[load.index]).sum()
                    }
                    guard parting > 0, path.inverse > 1e-12 else { continue }
                    let impulse = parting / path.inverse
                    for load in path.loads {
                        let i = load.index, body = frame.masses[i].body
                        linear[i] += load.force * (body.inverseMass * impulse)
                        angular[i] += body.inverseInertia(load.torque * impulse)
                    }
                    continue
                }
                let a = end(frame, tether.a), b = end(frame, tether.b)
                let d = b.point - a.point, length = d.norm
                guard length > 1e-9 else { continue }
                let n = d / length
                let parting = ((velocity(tether.b, b.arm) - velocity(tether.a, a.arm)) * n).sum()
                let wa = inverse(frame, a, along: n), wb = inverse(frame, b, along: n)
                guard parting > 0, wa + wb > 0 else { continue }
                let impulse = n * (parting / (wa + wb))
                for (side, sign) in [(a, 1.0), (b, -1.0)] {
                    guard let k = side.tie else { continue }
                    let m = frame.attachments[k].mass, body = frame.masses[m].body
                    linear[m] += impulse * (sign * body.inverseMass)
                    angular[m] += body.inverseInertia(side.arm.crossed(with: impulse * sign))
                }
            }
        }
        for m in frame.masses.indices {
            frame.masses[m].kick += linear[m]
            frame.masses[m].twist += angular[m]
        }
    }
}
