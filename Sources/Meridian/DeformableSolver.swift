import Foundation

/// A dynamic rigid body that a deformable touches or is tied to, as the
/// rigid step left it at the end of the tick. The solver moves a copy of it
/// with its real mass and reports what it took to do so; the game turns
/// that into an impulse. The rigid solver alone moves the body.
struct DeformableMass {
    let id: String
    let body: RigidBody
    let linear, angular: D3
    /// How far gravity will carry the body over the next tick, as a velocity.
    var ahead = D3.zero
    /// Where the ties want the body, relative to where it is.
    var shift = D3.zero, turn = D3.zero
    /// The change of velocity all of it comes to, in m/s and rad/s.
    var kick = D3.zero, twist = D3.zero
    /// How many particles touched it in the substep before this one.
    var crowd = 0
}

/// One particle tied to a point of a rigid body.
struct DeformableAttachment {
    let particle, mass: Int
    /// From the body's centre to the point, in world axes at the end of the tick.
    let arm: D3
    /// The end of a rope whose length a tether keeps. The particle simply
    /// rides on the body; the tether, not the chain, pulls on it.
    var carried = false
}

/// A stretch of rope between two held particles cannot be longer than the
/// rope between them. Solved directly between the holders, so a heavy load
/// on a light rope does not wait on the chain to converge.
struct DeformableTether {
    /// Indices into the frame's pins or attachments.
    enum End { case pin(Int), attachment(Int) }
    let a, b: End
    let length: Double
    /// Set once the rope between them has been pulled straight this tick.
    var taut = false
}

/// Everything one tick reads from the world, sampled once on the game thread.
struct DeformableFrame {
    var gravity = D3.zero, wind = D3.zero
    var airDensity = 1.2
    var substeps = 8
    /// Particles held to a place, and where each must be when the tick ends.
    var pins = [(particle: Int, target: D3)]()
    var attachments = [DeformableAttachment]()
    var tethers = [DeformableTether]()
    /// Stretches of a rope that does not stretch between two held
    /// particles, with the length of rope between them.
    var spans = [(a: Int, b: Int, length: Double)]()
    var masses = [DeformableMass]()
    var colliders = [DeformableCollider]()
    var forceFields = [EvaluatedForceField]()
    var time = 0.0
    var ground: TerrainStream?
}

/// Position-based dynamics with compliance, in substeps of the fixed tick.
/// Particles and constraints are visited in index order, one Gauss-Seidel
/// pass per substep, in doubles, on one thread: the same input gives the
/// same bits.
struct DeformableSolver {
    let rig: DeformableRig
    let settings: Deformable
    var x, v: [D3]
    var prior = [D3]()
    var weight = [Double]()
    /// Terrain under each particle at the start of the tick, as a plane.
    var floor = [(point: D3, normal: D3)?]()
    var hash = DeformableHash()
    var scratch = [D3]()
    /// What each particle touched this tick: nothing, a dynamic body by its
    /// place in the frame's masses, or the world (and more than one thing).
    var touched = [Int32]()
    static let untouched: Int32 = -1, world: Int32 = -2
    /// The touches on dynamic bodies in the substep being solved; and for
    /// the tick, each such particle's last touch with how hard the two
    /// pressed in all, where each particle was when the tick began, and
    /// each particle's place in that list.
    var struck = [DeformableStrike]()
    var rubs = [(strike: DeformableStrike, press: Double)]()
    var began = [D3](), held = [Int32]()
    /// The velocity of what the particles touched this tick, summed over
    /// every touch, and the number of touches.
    var under = D3.zero, contacts = 0

    init(_ rig: DeformableRig, _ settings: Deformable, state: DeformableState) {
        self.rig = rig
        self.settings = settings
        x = state.points
        v = state.velocities
    }

    mutating func step(_ frame: inout DeformableFrame) {
        let n = rig.count, steps = frame.substeps, h = Game.timeStep / Double(steps)
        weight = rig.inverseMass
        touched = [Int32](repeating: Self.untouched, count: n)
        under = .zero
        contacts = 0
        rubs.removeAll(keepingCapacity: true)
        began = frame.masses.isEmpty ? [] : x
        held = frame.masses.isEmpty ? [] : [Int32](repeating: -1, count: n)
        var starts = [D3]()
        for pin in frame.pins {
            weight[pin.particle] = 0
            starts.append(x[pin.particle])
        }
        for tie in frame.attachments where tie.carried { weight[tie.particle] = 0 }
        prior = x
        for _ in 0..<4 { for i in frame.tethers.indices { limit(&frame, i) } }
        blow(frame)
        sampleGround(frame)
        let keep = max(0, 1 - settings.resolvedDamping * h)
        let stretch = settings.resolvedStretch / (h * h), bend = settings.resolvedBend / (h * h)
        let pull = frame.gravity * h
        for step in 1...steps {
            let back = Game.timeStep - Double(step) * h
            if frame.forceFields.isEmpty {
                for i in 0..<n where weight[i] > 0 {
                    v[i] = (v[i] + pull) * keep
                    prior[i] = x[i]
                    x[i] += v[i] * h
                }
            } else {
                let fieldTime = frame.time + Double(step - 1) * h
                for i in 0..<n where weight[i] > 0 {
                    let mass = 1.0 / weight[i]
                    let f = ForceField.netForce(frame.forceFields, at: x[i], velocity: v[i],
                                                mass: mass, time: fieldTime, dt: h)
                    let dv = f * (weight[i] * h)
                    v[i] = (v[i] + pull + dv) * keep
                    prior[i] = x[i]
                    x[i] += v[i] * h
                }
            }
            for (k, pin) in frame.pins.enumerated() {
                prior[pin.particle] = x[pin.particle]
                x[pin.particle] = starts[k] + (pin.target - starts[k]) * (Double(step) / Double(steps))
            }
            for i in frame.colliders.indices { frame.colliders[i].place(back, masses: frame.masses) }
            for tie in frame.attachments where tie.carried {
                prior[tie.particle] = x[tie.particle]
                x[tie.particle] = anchor(tie, frame.masses[tie.mass], back: back).point
            }
            solve(rig.stretch, compliance: stretch, back: rig.kind == .rope)
            for span in frame.spans { reach(span) }
            solve(rig.bend, compliance: bend)
            if rig.kind == .soft { holdShape(h: h, steps: steps) }
            for i in frame.attachments.indices where !frame.attachments[i].carried { attach(&frame, i, back: back, h: h) }
            if settings.collisions != false { collide(&frame, h: h) }
            if settings.selfCollision == true { separate() }
            for i in 0..<n { v[i] = (x[i] - prior[i]) / h }
            if !frame.masses.isEmpty { exchange(&frame, h: h) }
        }
        // The body is where the rigid step put it, not where the ties
        // wanted it: the last link takes up the difference, out of sight.
        for tie in frame.attachments { x[tie.particle] = frame.masses[tie.mass].body.position + tie.arm }
        rub(&frame)
        if rig.kind == .soft { calmWobble(&frame) }
        settle(&frame, starts: starts)
    }

    /// The impulse one metre of correction in a substep is worth to a body
    /// of inverse mass `wb` from a particle of `wp`. A heavy body takes the
    /// particle's change of momentum. A light one is only asked to close
    /// the gap over the next tick: more would throw it past the particle.
    static func transfer(_ wp: Double, _ wb: Double, h: Double) -> Double {
        wb > 0 ? min(1 / (h * (wp + wb)), 1 / (wb * Game.timeStep)) : 0
    }

    /// One pass over distance constraints: C = |a − b| − rest. With `back`,
    /// a second pass the other way: a pull at the far end of a rope reaches
    /// the near end in that same substep instead of one link a pass.
    mutating func solve(_ links: [DeformableRig.Link], compliance: Double, back: Bool = false) {
        func pull(_ link: DeformableRig.Link) {
            let a = Int(link.a), b = Int(link.b), wa = weight[a], wb = weight[b], sum = wa + wb
            guard sum > 0 else { return }
            let d = x[a] - x[b], length = (d * d).sum().squareRoot()
            guard length > 1e-12 else { return }
            let step = d * ((length - link.rest) / (length * (sum + compliance)))
            x[a] -= step * wa
            x[b] += step * wb
        }
        for link in links { pull(link) }
        if back { for k in stride(from: links.count - 1, through: 0, by: -1) { pull(links[k]) } }
    }

    /// Air on the surface, once a tick: each triangle is pushed along its
    /// normal by the air moving through it, and each rope particle by the
    /// air moving across it. Still air is a drag.
    private mutating func blow(_ frame: DeformableFrame) {
        let response = settings.windResponse ?? 1
        guard response > 0, frame.airDensity > 0 else { return }
        let dt = Game.timeStep, drag = 0.5 * frame.airDensity * 1.2 * response
        if rig.kind == .rope {
            let side = 2 * settings.resolvedThickness * rig.spacing
            // Only the air that crosses a rope pushes it: air along it slips by.
            let last = rig.count - 1
            for i in 0...last where weight[i] > 0 {
                var air = frame.wind - v[i]
                let along = x[min(last, i + 1)] - x[max(0, i - 1)], length = (along * along).sum()
                if length > 1e-18 { air -= along * ((air * along).sum() / length) }
                v[i] += air * min(1, drag * side * air.norm * dt * weight[i])
            }
            return
        }
        // A closed body shows the wind half its faces.
        let facing = rig.kind == .soft ? 0.5 : 1.0
        let t = rig.triangles
        for k in stride(from: 0, to: t.count, by: 3) {
            let a = Int(t[k]), b = Int(t[k + 1]), c = Int(t[k + 2])
            let cross = (x[b] - x[a]).crossed(with: x[c] - x[a]), doubled = cross.norm
            guard doubled > 1e-12 else { continue }
            let normal = cross / doubled
            let through = ((frame.wind - (v[a] + v[b] + v[c]) / 3) * normal).sum()
            let force = drag * facing * doubled * 0.5 * abs(through) * dt / 3
            for i in [a, b, c] where weight[i] > 0 { v[i] += normal * (through * min(1, force * weight[i])) }
        }
    }
}
