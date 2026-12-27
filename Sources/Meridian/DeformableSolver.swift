import Foundation

/// A dynamic rigid body that a deformable touches or is tied to, as the
/// rigid step left it at the end of the tick. The solver moves a copy of it
/// with its real mass and reports what it took to do so; the game turns
/// that into an impulse. Only swept contact can trim already integrated travel.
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
    /// Positional share of a fast impact, independent of the attachment solve.
    var sweepShift = D3.zero

    /// Only undo normal travel that actually occurred. In particular a
    /// static overlap cannot move a dynamic body through its other supports.
    mutating func reconcile(_ depth: Double, normal: D3, motion: D3, skin: Double) -> Double {
        let travel = (motion * normal).sum()
        guard travel > skin * 0.5, depth > 0 else { return depth }
        let clip = min(travel, depth)
        sweepShift -= normal * clip
        return depth - clip
    }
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
    /// Ordered support points sampled from the saved links each tick.
    struct Guide {
        let point: D3
        let collider: Int
    }
    var guides = [Guide]()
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
    var contactWork = DeformableContactWork()
    var contactIndex = DeformableContactIndex()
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
    /// Face-vs-rigid dynamic contacts for the current substep and tick friction.
    var faceStruck = [DeformableFaceStrike]()
    var faceRubs = [(strike: DeformableFaceStrike, press: Double)]()
    var faceRubIndex = [DeformableFaceKey: Int]()
    /// Scratch storage for triangle broadphase on dense deformables.
    var faceTree = BoundsTree()
    var particleTree = DeformableParticleTree()
    /// Broad-phase work counts for offline profiling and regression tests.
    var faceVisits = 0, particleVisits = 0
    var faceLows = [D3](), faceHighs = [D3]()
    /// Per-collider particle hit stamps for the current substep (populated in `collide`).
    var faceColliderStamp = [UInt32](), faceColliderGen: UInt32 = 0
    /// The velocity of what the particles touched this tick, summed over
    /// every touch, and the number of touches.
    var under = D3.zero, contacts = 0
    /// Active torn cloth topology; nil while intact.
    var topology: DeformableTopology?
    /// Active constraints and triangle indices (COW copies of `rig` when intact).
    var stretch: [DeformableRig.Link]
    var bend: [DeformableRig.Link]
    var triangles: [Int32]
    var inverseMass: [Double]
    /// Per-link broken flags for torn ropes; empty while intact.
    var brokenStretch = [Bool]()
    var brokenBend = [Bool]()
    /// Mutated rest shape, mass-weighted centre and clamped volume for plastic soft bodies.
    var plasticRest: [D3]?
    var plasticRestCenter: D3?
    var plasticRestVolume: Double?
    var plasticActive = false
    var topologyChanged = false
    var plasticChanged = false

    init(_ rig: DeformableRig, _ settings: Deformable, state: DeformableState,
         topology: DeformableTopology? = nil) {
        self.rig = rig
        self.settings = settings
        self.topology = topology
        x = state.points
        v = state.velocities
        if let topology {
            stretch = topology.stretch
            bend = topology.bend
            triangles = topology.triangles
            inverseMass = topology.inverseMass
        } else {
            stretch = rig.stretch
            bend = rig.bend
            triangles = rig.triangles
            inverseMass = rig.inverseMass
        }
        if let tornLinks = state.tornLinks, !tornLinks.isEmpty {
            brokenStretch = [Bool](repeating: false, count: stretch.count)
            brokenBend = [Bool](repeating: false, count: bend.count)
            for k in tornLinks where k < brokenStretch.count {
                brokenStretch[k] = true
                if k < brokenBend.count { brokenBend[k] = true }
                if k > 0, k - 1 < brokenBend.count { brokenBend[k - 1] = true }
            }
        }
        if let savedStretch = state.stretchRest, savedStretch.count == stretch.count {
            for i in savedStretch.indices { stretch[i].rest = savedStretch[i] }
            plasticActive = true
        }
        if let savedBend = state.bendRest, savedBend.count == bend.count {
            for i in savedBend.indices { bend[i].rest = savedBend[i] }
            plasticActive = true
        }
        if rig.kind == .soft, let savedRest = state.restShape, savedRest.count == rig.count {
            let metrics = Self.softRestMetrics(rest: savedRest, inverseMass: rig.inverseMass, triangles: rig.triangles)
            let limit = settings.resolvedPlasticLimit
            let minScale = max(0.1, 1.0 - limit)
            let minVol = max(0.1 * rig.volume, minScale * rig.volume)
            let maxVol = (1.0 + limit) * rig.volume
            plasticRest = savedRest
            plasticRestCenter = metrics.center
            plasticRestVolume = metrics.volume > 0 ? min(maxVol, max(minVol, metrics.volume)) : rig.volume
            plasticActive = true
        }
    }

    func writeBack(into state: inout DeformableState) {
        if plasticActive {
            state.stretchRest = stretch.map(\.rest)
            state.bendRest = bend.isEmpty ? nil : bend.map(\.rest)
            state.restShape = plasticRest
        }
        if rig.kind == .rope && !brokenStretch.isEmpty {
            let torn = brokenStretch.indices.filter { brokenStretch[$0] }
            state.tornLinks = torn.isEmpty ? nil : torn
        }
        if let topology, !topology.splits.isEmpty {
            state.splits = topology.splits
        }
    }

    struct TickContext {
        let steps: Int
        let h, keep, stretch, bend: Double
        let pull: D3
        let starts: [D3]
    }

    mutating func step(_ frame: inout DeformableFrame) {
        let context = beginTick(&frame, steps: frame.substeps)
        for step in 1...context.steps {
            predictAndSolve(&frame, step: step, context: context)
            collideAndSeparate(&frame, h: context.h)
            finishSubstep(&frame, h: context.h, steps: context.steps)
        }
        endTick(&frame, starts: context.starts)
    }

    mutating func beginTick(_ frame: inout DeformableFrame, steps: Int) -> TickContext {
        contactWork = DeformableContactWork()
        let n = x.count, h = Game.timeStep / Double(steps)
        weight = inverseMass
        touched = [Int32](repeating: Self.untouched, count: n)
        under = .zero
        contacts = 0
        rubs.removeAll(keepingCapacity: true)
        faceStruck.removeAll(keepingCapacity: true)
        faceRubs.removeAll(keepingCapacity: true)
        faceRubIndex.removeAll(keepingCapacity: true)
        began = frame.masses.isEmpty ? [] : x
        held = frame.masses.isEmpty ? [] : [Int32](repeating: -1, count: n)
        var starts = [D3]()
        for pin in frame.pins {
            weight[pin.particle] = 0
            starts.append(x[pin.particle])
        }
        for tie in frame.attachments where tie.carried { weight[tie.particle] = 0 }
        prior = x
        if !frame.tethers.isEmpty { routeTethers(&frame) }
        for _ in 0..<4 { for i in frame.tethers.indices { limit(&frame, i) } }
        blow(frame)
        sampleGround(frame)
        let keep = max(0, 1 - settings.resolvedDamping * h)
        let stretch = settings.resolvedStretch / (h * h), bend = settings.resolvedBend / (h * h)
        let pull = frame.gravity * h
        return TickContext(steps: steps, h: h, keep: keep, stretch: stretch, bend: bend, pull: pull, starts: starts)
    }

    mutating func predictAndSolve(_ frame: inout DeformableFrame, step: Int, context: TickContext) {
        let n = x.count, steps = context.steps, h = context.h
        let keep = context.keep, pull = context.pull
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
            x[pin.particle] = context.starts[k] + (pin.target - context.starts[k]) * (Double(step) / Double(steps))
        }
        if step > 1 {
            // Only the remaining slices feel a kick from an earlier impact.
            for i in frame.masses.indices where frame.masses[i].sweepShift != .zero {
                let change = frame.masses[i].kick * h
                frame.masses[i].sweepShift += change
            }
        }
        for i in frame.colliders.indices { frame.colliders[i].place(back, masses: frame.masses) }
        for tie in frame.attachments where tie.carried {
            prior[tie.particle] = x[tie.particle]
            x[tie.particle] = anchor(tie, frame.masses[tie.mass], back: back).point
        }
        let sLinks = stretch, bLinks = bend, sBroken = brokenStretch, bBroken = brokenBend
        solve(sLinks, broken: sBroken, compliance: context.stretch, back: rig.kind == .rope)
        for span in frame.spans { reach(span) }
        solve(bLinks, broken: bBroken, compliance: context.bend)
        if rig.kind == .soft { holdShape(h: h, steps: steps) }
        for i in frame.attachments.indices where !frame.attachments[i].carried { attach(&frame, i, back: back, h: h) }
    }

    mutating func collideAndSeparate(_ frame: inout DeformableFrame, h: Double) {
        if settings.collisions != false { collide(&frame, h: h) }
        if settings.selfCollision == true { separate() }
    }

    mutating func finishSubstep(_ frame: inout DeformableFrame, h: Double, steps: Int) {
        for i in 0..<x.count { v[i] = (x[i] - prior[i]) / h }
        if !frame.masses.isEmpty {
            exchange(&frame, h: h)
            exchangeFaces(&frame, h: h)
        }
        if settings.tearStrain != nil { applyTearing(&frame) }
        if settings.plasticYield != nil { applyPlasticity(steps: steps) }
    }

    mutating func endTick(_ frame: inout DeformableFrame, starts: [D3]) {
        // The body is where the rigid step put it, not where the ties
        // wanted it: the last link takes up the difference, out of sight.
        for tie in frame.attachments {
            let owner = frame.masses[tie.mass]
            x[tie.particle] = owner.body.position + owner.sweepShift + tie.arm
        }
        rub(&frame)
        rubFaces(&frame)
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
    mutating func solve(_ links: [DeformableRig.Link], broken: [Bool] = [], compliance: Double, back: Bool = false) {
        func pull(_ link: DeformableRig.Link) {
            let a = Int(link.a), b = Int(link.b), wa = weight[a], wb = weight[b], sum = wa + wb
            guard sum > 0 else { return }
            let d = x[a] - x[b], length = (d * d).sum().squareRoot()
            guard length > 1e-12 else { return }
            let step = d * ((length - link.rest) / (length * (sum + compliance)))
            x[a] -= step * wa
            x[b] += step * wb
        }
        if broken.isEmpty {
            for link in links { pull(link) }
            if back { for k in stride(from: links.count - 1, through: 0, by: -1) { pull(links[k]) } }
        } else {
            for k in links.indices where !broken[k] { pull(links[k]) }
            if back { for k in stride(from: links.count - 1, through: 0, by: -1) where !broken[k] { pull(links[k]) } }
        }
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
            let last = x.count - 1
            for i in 0...last where weight[i] > 0 {
                var air = frame.wind - v[i]
                let prev = (i > 0 && (brokenStretch.isEmpty || !brokenStretch[i - 1])) ? i - 1 : i
                let next = (i < last && (brokenStretch.isEmpty || !brokenStretch[i])) ? i + 1 : i
                let along = x[next] - x[prev], length = (along * along).sum()
                if length > 1e-18 { air -= along * ((air * along).sum() / length) }
                v[i] += air * min(1, drag * side * air.norm * dt * weight[i])
            }
            return
        }
        // A closed body shows the wind half its faces.
        let facing = rig.kind == .soft ? 0.5 : 1.0
        let t = triangles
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
