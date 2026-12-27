import Foundation

struct SweptBounds {
    let index: Int
    let low, high: D3

    init(_ body: RigidBody, index: Int, duration: Double) {
        self.index = index
        let travel = body.motion.linear * (duration * 0.5)
        let center = body.position + travel
        var padding = 0.0
        if body.motion.angular != .zero && (body.radius == 0 || body.orbitRadius > 0) {
            let angle = body.motion.angular.norm * duration
            if body.radius == 0 { padding = min(2, angle) * body.half.norm }
            // A rotating off-center shape departs from its tangent by
            // at most half the centripetal acceleration times dt².
            padding += 0.5 * body.orbitRadius * angle * angle
        }
        let radius = body.extent + travel.absolute + D3(repeating: padding)
        low = center - radius
        high = center + radius
    }
}

/// A rigid attachment contributes collision geometry and a contact
/// material. The root owns the single mass, inertia and velocity state.
struct Fixture {
    let index, owner: Int
    let offset: D3
    let rotation: Quaternion
}

/// What the solver spent on one tick and the deepest overlap it was handed.
/// Reported by the benchmark, never fed back into the simulation.
struct SolverWork: Equatable {
    var slices = 0, rows = 0, resumed = 0, velocityIterations = 0, positionIterations = 0
    var depth = 0.0
    /// Islands solved, summed over the slices, the most bodies any one of
    /// them held, and rows times the iterations their own island took.
    var islands = 0, largestIsland = 0, rowIterations = 0
    /// Per-island TOI splitting diagnostics for the latest tick.
    var toiSplits = 0, toiFastSubsteps = 0, toiCalmSubsteps = 0
    var toiFastBodyAdvances = 0, toiCalmBodyAdvances = 0
    var toiFallbacks = 0, maxTOISubsteps = 0
}

/// The rigid-body world lives as long as its scene. Pose and velocity are
/// read from the scene every tick, because the scene is what tools edit and
/// what a save records. Everything the solver accumulates stays here: the
/// handles, the loads of every touching manifold and joint, and the working
/// storage of each phase.
struct PhysicsWorld {
    var settings = WorldPhysics()
    var basins: [BasinDomain] = []
    var forceFields: [EvaluatedForceField] = []
    var dragWork: [String: WaterDragWork] = [:]
    var surfaces = ContactSurfaces()

    // Slot zero represents the immovable terrain. All other slots retain stable
    // scene order; sorting proxies never changes contact orientation or writeback.
    var bodies = [RigidBody(Entity(id: "", position: .zero))]
    var layout = PhysicsLayout()
    /// World-space rigid targets, including both endpoints of the tick.
    /// The TOI solver may split each interval further or retry it on wake.
    var keyedSweeps: [String: [ColliderSweepPose]] = [:]
    /// Loads solved in the latest slice. They are the first guess of the
    /// next one, whether that is the next substep or the next tick.
    var manifolds = ManifoldCache()
    var jointLoads: [String: [Double]] = [:]
    /// The same loads by link while a tick runs, so that a slice neither
    /// hashes a name nor allocates. Written back by name when the tick ends.
    var linkLoads: [Double?] = []
    /// A loaded cache waits here until the first tick assigns handles.
    var pending: PhysicsCache?
    var forgotten = Set<String>()
    /// Measurement only. A cold world solves every slice from zero, as the
    /// solver did before loads were kept.
    var warmStarts = true
    var work = SolverWork()
    var solved = ManifoldCache()
    var contacts = [Contact]()
    /// For each contact, the whole impulse its rows gave A over the tick,
    /// friction included. See `PhysicsRest.settle`.
    var thrusts = [D3]()
    /// The two body slots of each contact report, fixtures by their owner.
    var touching = [(Int, Int)]()
    /// Velocities at the start of the tick, kept while joints exist or `downslope`
    /// is on: a body on a joint is at rest only when its velocity has stopped
    /// changing, and a free body on a slope must not keep accelerating downhill.
    var started = [RigidMotion]()
    /// Distance joints with nothing awake to act on, by link.
    var linkStill = [Bool]()
    var reports = [UInt64: Int]()
    var bounds = [SweptBounds]()
    var pairs = [(Int, Int)]()
    /// The broad phase of a crowded world: a tree over every box, the boxes
    /// by collider, each collider's place in the sorted order, and whether
    /// it can start a pair.
    var tree = BoundsTree(), planted = false
    var lows = [D3](), highs = [D3](), rank = [Int32](), live = [Bool]()
    var overlapping = [UInt64]()
    /// Per-island TOI partitioning state, untouched when no split occurs.
    var splitTOI = true
    var toi = TOIScratch()
    var lastTOISubsteps: Int { work.maxTOISubsteps }
    var patch = ContactPatch()
    var constraints = [PhysicsConstraint]()
    var shifts = [RigidMotion]()
    /// The bodies of the slice being solved, grouped by what ties them,
    /// their velocities by slot, and what each island's solve took.
    var islands = SolverIslands()
    var velocities = [RigidMotion]()
    var spent = [IslandWork]()
    /// Threads that may solve islands at once. One solves them in order on
    /// the calling thread. The result is the same for any number.
    var threads = 1
    /// Measurement only. True iterates every island until the last has
    /// settled, as the whole scene was solved before it was divided.
    var inStep = false
    /// Measurement only. False keeps every body held by a joint awake, as
    /// it was before a jointed island could go to sleep.
    var jointsRest = true
    /// Measurement only. False leaves a body where the slice carried it
    /// before its contacts stopped it, which let a body held by friction
    /// creep, and leaves a quiet island to die away unaided.
    var holds = true
    /// Measurement only. False sweeps every pair by how its centres travel
    /// and leaves a touching pair to its rows only when a joint holds one of
    /// the two, as it was before a sweep followed turning.
    var followsTurning = true
    /// Measurement only. Records which pairs are followed and how deep
    /// pairs overlap. See `SweepProbe`.
    var probe: SweepProbe?
    /// Pairs for which a slice of this substep was cut to nothing because
    /// they closed where they already touched. See `TurningSweep.fraction`.
    var answered = Set<UInt64>()
    /// Measurement only. The corrections in force. See `PhysicsChange`.
    var changes = PhysicsChanges() {
        didSet {
            patch.convex.bounded = changes.depths
            patch.convex.exact = changes.parted
            patch.claims = changes.claimed
        }
    }
    var calms: Bool { holds }
    var links: [JointLink] = []
    /// Six-axis joints and couplings: their links, rows and kept loads.
    var mechanism = MechanismState()
    var joints: [JointConstraint] = []
    var fixtures: [Fixture] = []
    var suppressed = Set<UInt64>()
    var jointOrder: [String] = []
    var spans: [Int32] = []
    var owners: [(Int, String)] = []
    var broken = Set<String>()
    var wake: String?

    func slot(_ i: Int) -> Int { bodies[i].owner ?? i }

    /// Unordered pair of colliders. Every run of a fractured wall shares it.
    func pairKey(_ i: Int, _ j: Int) -> UInt64 {
        let a = layout.group[i], b = layout.group[j]
        return ManifoldCache.key(min(a, b), max(a, b))
    }

    /// Clear what one tick reports. Handles and loads carry over.
    mutating func begin(settings: WorldPhysics, basins: [BasinDomain], surfaces: ContactSurfaces) {
        self.settings = settings
        self.basins = basins
        self.surfaces = surfaces
        self.surfaces.resists = changes.spin
        self.surfaces.grows = changes.rollingLoad
        self.surfaces.catches = changes.held
        self.surfaces.corners = changes.corners
        self.surfaces.shared = changes.shared
        self.surfaces.meshCorners = changes.meshCorners
        mechanism.answers = changes.stops
        mechanism.paces = changes.springs
        mechanism.projectsStops = changes.paired
        dragWork.removeAll(keepingCapacity: true)
        contacts.removeAll(keepingCapacity: true)
        thrusts.removeAll(keepingCapacity: true)
        touching.removeAll(keepingCapacity: true)
        reports.removeAll(keepingCapacity: true)
        broken.removeAll(keepingCapacity: true)
        wake = nil
        work = SolverWork()
        planted = false
        // Working storage is sized by the bodies and joints of one tick.
        shifts.removeAll(keepingCapacity: true)
        joints.removeAll(keepingCapacity: true)
    }

    mutating func poseFixtures() {
        for fixture in fixtures {
            let p = bodies[fixture.owner]
            let arm = p.basis.rotate(fixture.offset)
            bodies[fixture.index].position = p.position + arm
            bodies[fixture.index].orient(p.orientation * fixture.rotation)
            bodies[fixture.index].motion = RigidMotion(linear: p.motion.velocity(at: arm), angular: p.motion.angular)
        }
    }

    mutating func simulate(ground: TerrainStream?, ocean: Ocean? = nil, seconds: Double = 0, beds: BreakerBeds = [:]) {
        guard bodies.count > 1 else { return manifolds.removeAll() }
        // Seating found a sleeping body that a joint ties to a moving one.
        if wake != nil { return }
        let dt = Game.timeStep / Double(settings.substeps)
        bounds.reserveCapacity(bodies.count - 1)
        for step in 0..<settings.substeps {
            for (id, path) in keyedSweeps {
                guard let slot = layout.first[id] else { continue }
                bodies[slot].follow(path, step: step, dt: dt)
            }
            for i in 1..<bodies.count where bodies[i].inverseMass > 0 && !bodies[i].sleeping {
                let acceleration = settings.gravity * Double(bodies[i].material.gravity)
                let before = bodies[i].motion
                bodies[i].motion.linear.y -= acceleration * dt
                bodies[i].external.linear = D3(0, -acceleration * dt, 0)
                if !forceFields.isEmpty {
                    let mass = 1.0 / bodies[i].inverseMass
                    let fieldTime = seconds + Double(step) * dt
                    let f = ForceField.netForce(forceFields, at: bodies[i].position,
                                                velocity: bodies[i].motion.linear,
                                                mass: mass, time: fieldTime, dt: dt)
                    let dv = f * (bodies[i].inverseMass * dt)
                    bodies[i].motion.linear += dv
                    bodies[i].external.linear = D3(dv.x, -acceleration * dt + dv.y, dv.z)
                }
                guard bodies[i].material.displacesWater else { continue }
                var immersed = false
                for k in basins.indices {
                    if let wet = basins[k].contact(bodies[i]) {
                        let loss = basins[k].exchange(with: &bodies[i], contact: wet, settings: settings, dt: dt)
                        if loss.dissipated > 0 || loss.viscousHeat > 0 {
                            dragWork[bodies[i].id, default: WaterDragWork()].add(loss, wet.immersion, body: bodies[i])
                        }
                        immersed = true
                        break
                    }
                }
                if let load=ocean?.field3D?.report.bodies[bodies[i].id], !immersed {
                    // One pressure solve per fluid step. Distribute its
                    // accepted impulse across contact substeps exactly once.
                    let scale=1/Double(settings.substeps)
                    bodies[i].motion.linear += load.impulse * (bodies[i].inverseMass*scale)
                    bodies[i].motion.angular += bodies[i].inverseInertia(load.angularImpulse)*scale
                } else if let ocean, !immersed,
                   let (wet, loss) = bodies[i].displaceWater(ocean, seconds: seconds + Double(step) * dt,
                                                            dt: dt, beds: beds, settings: settings),
                   loss.dissipated > 0 || loss.viscousHeat > 0 || loss.waveWork > 0 {
                    dragWork[bodies[i].id, default: WaterDragWork()].add(loss, wet, body: bodies[i], ocean: true)
                }
                let after = bodies[i].motion
                bodies[i].external = RigidMotion(linear: after.linear - before.linear,
                                                  angular: after.angular - before.angular)
            }
            // Integrate the bearing once per physical substep, independent
            // of the number of collision splits or solver iterations.
            for link in links where link.joint.swingDamping != nil && !linkStill[link.row] && !broken.contains(link.name) {
                link.dampSwing(&bodies, dt: dt)
            }
            // Split at successive times of impact. Recompute the sweep after
            // each solve so a rebound can hit another object in this same tick.
            // Bound work in jams; never advance blindly through an unsolved hit.
            answered.removeAll(keepingCapacity: true)
            if !inStep && splitTOI && changes.islandTOI {
                simulateSubstepPerIsland(dt: dt, ground: ground)
                if wake != nil { return }
            } else {
                simulateSubstepGlobal(dt: dt, ground: ground)
                if wake != nil { return }
            }
        }
        for link in links {
            if let load = linkLoads[link.row] { jointLoads[link.name] = [load] } else { jointLoads[link.name] = nil }
        }
        if !mechanism.isEmpty { storeMechanismLoads() }
        for i in contacts.indices { contacts[i].finishWork() }
    }

    mutating func simulateSubstepGlobal(dt: Double, ground: TerrainStream?) {
        var remaining = dt
        var taken = 0
        for _ in 0..<16 {
            if remaining <= 0 { break }
            poseFixtures()
            let duration = timeToContact(remaining, dt: dt, ground: ground)
            executeGlobalSlice(duration: duration, dt: dt, first: remaining == dt, ground: ground)
            if wake != nil { return }
            taken += 1
            remaining -= duration
        }
        work.maxTOISubsteps = max(work.maxTOISubsteps, taken)
    }

    mutating func executeGlobalSlice(duration: Double, dt: Double, first: Bool, ground: TerrainStream?) {
        for i in 1..<bodies.count where bodies[i].owner == nil && !bodies[i].sleeping {
            bodies[i].advance(duration)
        }
        poseFixtures()
        if !mechanism.isEmpty { mechanism.stiffen(&bodies, substep: dt, warm: warmStarts) }
        constraints.removeAll(keepingCapacity: true)
        if let ground {
            for i in 1..<bodies.count where bodies[i].respondsToTerrain && !bodies[i].sleeping {
                patch.terrain(bodies[i], ground)
                if !patch.hits.isEmpty { register(i, 0, duration: duration) }
            }
        }
        for (i, j) in pairs {
            let isBoxBox = bodies[i].shape == nil && bodies[j].shape == nil && bodies[i].radius == 0 && bodies[j].radius == 0
            let canPair = changes.paired && !bodies[i].sleeping && !bodies[j].sleeping
                && bodies[slot(i)].inverseMass > 0 && bodies[slot(j)].inverseMass > 0
                && (isBoxBox || ((bodies[i].shape != nil || bodies[j].shape != nil) && bodies[i].mesh == nil && bodies[j].mesh == nil))
            let canKeepFace = changes.stacked && isBoxBox
            let lookedUp = (canPair || canKeepFace) && !manifolds.isEmpty
            let prior: ArraySlice<ContactLoad> = lookedUp ? manifolds.loads(ManifoldCache.key(i, j)) : []
            let wasPaired = canPair && !prior.isEmpty
            let previousFace = canKeepFace ? prior.first.flatMap { ContactPatch.boxReferenceFace(of: $0.feature) } : nil
            patch.intersect(bodies[i], bodies[j], paired: wasPaired, previousFace: previousFace)
            guard !patch.hits.isEmpty else { continue }
            if (bodies[i].sleeping || bodies[j].sleeping) &&
                bodies[i].material.kind != .trigger && bodies[j].material.kind != .trigger {
                if holds, grazes(i, j, duration) { continue }
                wake = bodies[slot(bodies[i].sleeping ? i : j)].id
                return
            }
            register(i, j, duration: duration, kept: lookedUp ? prior : nil)
        }
        if !links.isEmpty {
            joints.removeAll(keepingCapacity: true)
            for link in links where !linkStill[link.row] && !broken.contains(link.name) {
                let warm = warmStarts ? linkLoads[link.row] : nil
                joints.append(JointConstraint(link, bodies[link.i], bodies[link.j], duration: max(dt / 64, duration),
                                              warm: warm ?? 0))
                if warm != nil { work.resumed += 1 }
            }
        }
        // A slice shorter than a quarter substep exists only because
        // something is about to strike. Its impulses are not loads.
        if !mechanism.isEmpty {
            work.resumed += mechanism.build(bodies, dt: max(dt / 64, duration), duration: duration, substep: dt,
                                            first: first, warm: warmStarts)
        }
        if !constraints.isEmpty || !joints.isEmpty || mechanism.rowCount > 0 {
            solve(duration, sustained: duration >= dt * 0.25)
        }
        else { manifolds.removeAll() }
        if !mechanism.isEmpty { mechanism.relax(&bodies) }
    }

    private mutating func timeToContact(_ remaining: Double, dt: Double, ground: TerrainStream?) -> Double {
        var duration = remaining
        // Bound angular sweep in addition to the continuous linear casts below.
        for body in bodies where (body.radius == 0 || body.orbitRadius > 0) && body.motion.angular != .zero {
            var radians = max(0.02, min(0.15, 0.5 * body.half.min() / body.half.norm))
            if body.orbitRadius > 0 {
                radians = min(radians, sqrt(0.25 * body.half.min() / body.orbitRadius))
            }
            duration = min(duration, max(dt / 8, radians / body.motion.angular.norm))
        }
        if let ground {
            for body in bodies where body.respondsToTerrain && !body.sleeping {
                duration = ground.timeToImpact(body, duration)
            }
        }
        bounds.removeAll(keepingCapacity: true)
        pairs.removeAll(keepingCapacity: true)
        var low = bodies[1].position, high = low
        for i in 1..<bodies.count {
            bounds.append(SweptBounds(bodies[i], index: i, duration: duration))
            for axis in 0..<3 {
                low[axis] = min(low[axis], bodies[i].position[axis])
                high[axis] = max(high[axis], bodies[i].position[axis])
            }
        }
        let spread = high - low
        let x = spread.x >= max(spread.y, spread.z) ? 0 : (spread.y >= spread.z ? 1 : 2)
        let y = (x + 1) % 3, z = (x + 2) % 3
        bounds.sort { $0.low[x] < $1.low[x] }
        var fraction = 1.0
        if !sweep(x, y, z) { overlaps() }
        for key in overlapping {
            fraction = min(fraction, admit(bounds[Int(key >> 32)].index, bounds[Int(key & 0xffff_ffff)].index,
                                           duration: duration, substep: dt))
        }
        return duration * fraction
    }

    /// How many boxes the sweep along one axis may compare per collider
    /// before the bounds tree takes over. Scattered bodies overlap few
    /// others along the axis and the sweep finds their pairs several times
    /// faster than the tree. Long walls and floors overlap everything along
    /// it, the sweep compares each with every collider, and past a few
    /// hundred comparisons each the tree is faster, tenfold among 1,600
    /// walls. Both find the same pairs in the same order, so the limit
    /// changes speed and nothing else.
    var sweepLimit = 256

    /// Pairs of boxes that overlap, as two positions in the sorted `bounds`
    /// in ascending order, by walking the boxes along the axis they are
    /// sorted on. False when that took more comparisons than allowed.
    mutating func sweep(_ x: Int, _ y: Int, _ z: Int) -> Bool {
        let (product, overflow) = sweepLimit.multipliedReportingOverflow(by: bounds.count)
        let allowed = overflow ? Int.max : product
        var checks = 0
        overlapping.removeAll(keepingCapacity: true)
        for index in bounds.indices {
            let one = bounds[index]
            for k in (index + 1)..<bounds.count {
                let two = bounds[k]
                if two.low[x] > one.high[x] { break }
                checks += 1
                if two.low[y] > one.high[y] || two.high[y] < one.low[y]
                    || two.low[z] > one.high[z] || two.high[z] < one.low[z] { continue }
                overlapping.append(UInt64(index) << 32 | UInt64(k))
            }
            if checks > allowed { return false }
        }
        return true
    }

    /// Every pair of overlapping boxes in which something can happen, as
    /// two positions in the sorted `bounds`, in ascending order: exactly the
    /// order in which the sweep along one axis visits them, and so the order
    /// of the solver's rows whichever of the two found the pairs.
    mutating func overlaps() {
        let count = bounds.count
        if lows.count != count {
            lows = Array(repeating: .zero, count: count)
            highs = lows
            rank = Array(repeating: 0, count: count)
            live = Array(repeating: false, count: count)
            planted = false
        }
        for (place, box) in bounds.enumerated() {
            let body = bodies[box.index]
            lows[box.index - 1] = box.low
            highs[box.index - 1] = box.high
            rank[box.index - 1] = Int32(place)
            // Two colliders that are both asleep or both fixed never make a
            // pair, so only the others need to look for partners.
            live[place] = body.material.kind == .trigger
                || !(body.sleeping || (bodies[body.owner ?? box.index].inverseMass == 0 && !body.moving))
        }
        // One tree per tick. Within a tick the boxes shift a little from
        // slice to slice, and fitting the same tree around them again is
        // much cheaper than sorting them into a new one.
        if planted { tree.refit(low: lows, high: highs) } else { tree = BoundsTree(low: lows, high: highs) }
        planted = true
        var found = [UInt64]()
        swap(&found, &overlapping)
        found.removeAll(keepingCapacity: true)
        let tree = tree, rank = rank, live = live, bounds = bounds
        for place in 0..<count where live[place] {
            let one = bounds[place]
            tree.overlapping(one.low, one.high) { item in
                let other = Int(rank[item])
                // A pair of two live colliders is found from its earlier one.
                if other == place || (other < place && live[other]) { return }
                let two = bounds[other]
                guard two.low.x <= one.high.x, two.high.x >= one.low.x, two.low.y <= one.high.y, two.high.y >= one.low.y,
                      two.low.z <= one.high.z, two.high.z >= one.low.z else { return }
                found.append(UInt64(min(place, other)) << 32 | UInt64(max(place, other)))
            }
        }
        found.sort()
        swap(&found, &overlapping)
    }

    /// Keep a pair of overlapping boxes if contact between them could
    /// matter, and return how far the slice may run before they touch.
    mutating func admit(_ one: Int, _ two: Int, duration: Double, substep: Double) -> Double {
        let i = min(one, two), j = max(one, two)
        let a = bodies[i], b = bodies[j]
        let left = a.owner ?? i, right = b.owner ?? j
        if left == right { return 1 }
        if !suppressed.isEmpty && suppressed.contains(pairKey(i, j)) { return 1 }
        let trigger = a.material.kind == .trigger || b.material.kind == .trigger
        if !trigger && bodies[left].inverseMass == 0 && bodies[right].inverseMass == 0 { return 1 }
        if !trigger && (a.sleeping || (bodies[left].inverseMass == 0 && !a.moving)) &&
            (b.sleeping || (bodies[right].inverseMass == 0 && !b.moving)) { return 1 }
        if trigger && reports[pairKey(i, j)] != nil { return 1 }
        pairs.append((i, j))
        // Fast turning is followed, and judges a pair that touches by the
        // points that touch.
        if followsTurning, let turned = TurningSweep.fraction(
            a, b, carriers: (a.owner.map { bodies[$0] }, b.owner.map { bodies[$0] }), duration: duration,
            substep: substep, answered: changes.stalls && answered.contains(pairKey(i, j)),
            shortest: changes.springs ? 64 : 8, claims: changes.claimed) {
            probe?.follow(a, b, duration: duration, fraction: turned)
            // A slice cut to nothing is the solver's one chance at this pair.
            if turned <= TurningSweep.instant { answered.insert(pairKey(i, j)) }
            return turned
        }
        let sweep = physicsSweep(a, b, duration: duration, claims: changes.claimed)
        guard sweep < 1, reports[pairKey(i, j)] != nil || !manifolds.loads(ManifoldCache.key(i, j)).isEmpty else {
            return sweep
        }
        // The sweeps of boxes and balls see only how the centres travel. A
        // body that pivots about its contact approaches by that measure for
        // as long as it turns, and would stop time. A pair already in
        // contact is held by its rows, unless it closes where it touches.
        if followsTurning { return a.shape == nil && b.shape == nil && !patch.closes(a, b, duration: duration) ? 1 : sweep }
        return !mechanism.isEmpty && (mechanism.binds(left) || mechanism.binds(right)) ? 1 : sweep
    }

    mutating func register(_ i: Int, _ j: Int, duration: Double, kept preloaded: ArraySlice<ContactLoad>? = nil) {
        let a = bodies[i], b = bodies[j]
        let key = pairKey(i, j)
        let trigger = a.material.kind == .trigger || b.material.kind == .trigger
        let report: Int
        if let index = reports[key] {
            report = index
        } else {
            report = contacts.count
            reports[key] = report
            let center = patch.hits.reduce(D3.zero) { $0 + $1.arm } / Double(patch.hits.count)
            contacts.append(Contact(a: a.id, b: b.id, normal: V3(patch.hits[0].normal),
                                    trigger: trigger, impulse: 0, point: a.position + center))
            thrusts.append(.zero)
            touching.append((slot(i), slot(j)))
            if let owner = a.owner { contacts[report].ownerA = bodies[owner].id }
            if let owner = b.owner { contacts[report].ownerB = bodies[owner].id }
        }
        if trigger { return }
        if let probe { probe.touch(a, b, depth: patch.hits.reduce(0) { max($0, $1.depth) }) }
        let left = slot(i), right = slot(j)
        let origin = a.position - bodies[left].position
        // A manifold stores the midpoint of the overlapping faces. Probe
        // the interface after separating them in inverse-mass proportion.
        // Otherwise even a shallow overlap can put the probe below a bed.
        // Terrain hits start on the moving face, not the midpoint.
        let ma = bodies[left].inverseMass, mb = bodies[right].inverseMass
        let correction = j == 0 ? 1 : 0.5 * (ma - mb) / (ma + mb)
        let start = constraints.count
        let shapes = ManifoldCache.key(i, j), kept = preloaded ?? manifolds.loads(shapes), cached = warmStarts ? kept : []
        let borne = kept.reduce(0) { $0 + $1.normal }
        let face = patch.hits.contains(where: \.meanSupport)
        var mean: ContactSurface?
        var mixed = false
        for hit in patch.hits {
            // A face can straddle the edge of a pool or sheltered ground.
            // Each constraint gets the material and film under its own arm.
            let probe = a.position + (hit.arm + hit.normal * (correction * hit.depth))
            let surface = surfaces.contact(a: a, b: b, at: probe, basins: basins, normal: hit.normal, load: borne,
                                           rows: patch.hits.count)
            if hit.meanSupport {
                mean = surface
            } else if let mean, mean.wetness != surface.wetness || (mean.water == nil) != (surface.water == nil) {
                mixed = true
            }
            let offset = PhysicsHit(normal: hit.normal, arm: origin + hit.arm, depth: hit.depth, feature: hit.feature)
            // Preserve both actual material coordinates. The arithmetic
            // midpoint can be inside both objects during a finite step.
            let halfGap = j == 0 ? D3.zero : hit.normal * (0.5 * hit.depth)
            let localA = V3(a.basis.inverse(hit.arm - halfGap))
            let localB = j == 0 ? nil : V3(b.basis.inverse((a.position - b.position) + (hit.arm + halfGap)))
            // Only the very same pair of features resumes. Sharing a departed
            // point's load among new ones was measured: it launches bodies
            // out of a settling pile.
            let warm = cached.first { $0.feature == hit.feature }
            constraints.append(PhysicsConstraint(left, right, report: report, a: bodies[left], b: bodies[right],
                                                 hit: offset, point: probe, surface: surface, localA: localA, localB: localB,
                                                 duration: duration, shapes: shapes, warm: warm, holds: holds, face: face,
                                                 stacked: changes.stacked))
            work.depth = max(work.depth, hit.depth)
            if warm != nil { work.resumed += 1 }
        }
        // The optional centroid row stabilizes uniform stacks. Giving it
        // a dry rebound across a wet edge would suppress the edge's load
        // and the resulting torque. Let the real corners carry this face.
        if mixed { constraints.remove(at: start) }
    }
}
