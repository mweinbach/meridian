import Foundation

/// One touch between a particle and a dynamic body in one substep: where on
/// the body, which way out, how far the particle was pushed out and how far
/// it is still inside, how much of the two the body is the lighter part, and
/// how fast the body's surface was moving there.
struct DeformableStrike {
    let particle, mass: Int
    let normal, lift: D3
    let left, borne: Double
    let arm, surface: D3
    let friction: Double
}

extension DeformableMass {
    /// The inverse mass the body shows at `arm` from its centre, pushed along `axis`.
    func inverse(at arm: D3, along axis: D3) -> Double {
        let lever = arm.crossed(with: axis)
        return body.inverseMass + (lever * body.inverseInertia(lever)).sum()
    }

    /// Take an impulse at `arm` from the centre, as a change of velocity.
    mutating func take(_ impulse: D3, at arm: D3) {
        kick += impulse * body.inverseMass
        twist += body.inverseInertia(arm.crossed(with: impulse))
    }

    /// How far a particle of inverse mass `wp` gives way to this body: its
    /// share of the two by mass, counting every particle that touched the
    /// body in the last substep as one load, and the part of the way out of
    /// the body it is moved in one of a tick's `slices`. Against a heavy
    /// body a particle is put outside it at once. Against a light one it
    /// hardly moves, and the body is pushed off it over the next ticks. The
    /// body only moves between ticks and the particles in every slice, so
    /// the particles are that much the stiffer of the two: sprung against
    /// where a light body stood a moment ago, they would throw it about.
    func yield(to wp: Double, slices: Double) -> (share: Double, step: Double) {
        let load = Double(max(1, crowd)) * body.inverseMass
        let way = wp / (wp + load * slices * slices)
        return (wp / (wp + load), way > 1 - 1e-9 ? 1 : 1 - pow(1 - way, 1 / slices))
    }
}

extension DeformableSolver {
    /// The part of what is left inside a body that the two are pushed apart
    /// by in a tick.
    static let partRate = 0.2

    /// Settle each touch between a particle and a dynamic body. The push
    /// out of the body moved the particle as if nothing could stop the
    /// body; the speed that push would leave it with is taken back, and the
    /// two instead share the speed at which they were closing, by their
    /// inverse masses, as two things that meet and do not bounce. A heavy
    /// body carries the particle along; a light one is stopped by it, and
    /// is counted as falling on through the next tick, since nothing else
    /// may be holding it up. How hard they pressed is kept for `rub`.
    mutating func exchange(_ frame: inout DeformableFrame, h: Double) {
        for m in frame.masses.indices { frame.masses[m].crowd = 0 }
        for strike in struck {
            let i = strike.particle, m = strike.mass, mass = frame.masses[m], wp = weight[i]
            frame.masses[m].crowd += 1
            var free = v[i] - strike.lift / h, press = 0.0
            let there = strike.surface + mass.ahead * strike.borne + mass.kick + mass.twist.crossed(with: strike.arm)
            let closing = ((free - there) * strike.normal).sum() - Self.partRate * strike.left / Game.timeStep
            if closing < 0 {
                press = -closing / (wp + mass.inverse(at: strike.arm, along: strike.normal))
                free += strike.normal * (press * wp)
                frame.masses[m].take(strike.normal * -press, at: strike.arm)
            }
            v[i] = free
            if held[i] < 0 {
                held[i] = Int32(rubs.count)
                rubs.append((strike, press))
            } else {
                rubs[Int(held[i])] = (strike, rubs[Int(held[i])].press + press)
            }
        }
        struck.removeAll(keepingCapacity: true)
    }

    /// Friction between the particles and the dynamic bodies they pressed
    /// on, once a tick. The slide is how far each particle went over the
    /// whole tick against how fast the body now moves: within a tick the
    /// particles of a springy body shake faster than a body can answer,
    /// and friction against that shaking would walk the body about.
    mutating func rub(_ frame: inout DeformableFrame) {
        for (strike, press) in rubs where press > 0 {
            let i = strike.particle, m = strike.mass, mass = frame.masses[m], wp = weight[i]
            let there = mass.linear + mass.kick + (mass.angular + mass.twist).crossed(with: strike.arm)
            var slide = (x[i] - began[i]) / Game.timeStep - there
            slide -= strike.normal * (slide * strike.normal).sum()
            let slip = slide.norm
            guard slip > 1e-12 else { continue }
            let along = slide / slip
            let drag = min(slip / (wp + mass.inverse(at: strike.arm, along: along)), strike.friction * press)
            v[i] -= along * (drag * wp)
            frame.masses[m].take(along * drag, at: strike.arm)
        }
    }
}
