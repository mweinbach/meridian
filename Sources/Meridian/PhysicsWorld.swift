import Foundation

private struct Bounds {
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

private struct ContactKey: Hashable {
    let a, b: String

    init(a: String, b: String) {
        self.a = min(a,b)
        self.b = max(a,b)
    }
}

/// A rigid attachment contributes collision geometry and a contact
/// material. The root owns the single mass, inertia and velocity state.
private struct Fixture {
    let index, owner: Int
    let offset: D3
    let axes: Basis
}

struct PhysicsWorld {
    let settings: WorldPhysics
    var basins: [BasinDomain]
    var dragWork: [String: WaterDragWork] = [:]
    var surfaces = ContactSurfaces()

    init(settings: WorldPhysics = WorldPhysics(), basins: [BasinDomain] = []) {
        self.settings = settings
        self.basins = basins
    }

    // Slot zero represents the immovable terrain. All other slots retain stable
    // scene order; sorting proxies never changes contact orientation or writeback.
    var bodies = [RigidBody(Entity(id: "", position: .zero))]
    private(set) var contacts = [Contact]()
    private var reports = [ContactKey: Int]()
    private var bounds = [Bounds]()
    private var pairs = [(Int, Int)]()
    private var patch = ContactPatch()
    private var constraints = [PhysicsConstraint]()
    private var shifts = [RigidMotion]()
    private var links: [JointLink] = []
    private var joints: [JointConstraint] = []
    private var fixtures: [Fixture] = []
    private var suppressed = Set<ContactKey>()
    private(set) var broken = Set<String>()
    private(set) var wake: String?

    private func slot(_ i: Int) -> Int { bodies[i].owner ?? i }

    mutating func bind(_ children: [(Int, String)]) {
        guard !children.isEmpty else { return }
        var slots = [String: Int]()
        for i in bodies.indices where bodies[i].inverseMass > 0 { slots[bodies[i].id] = i }
        fixtures.reserveCapacity(children.count)
        for (index, id) in children {
            guard let owner = slots[id] else { continue }
            let parent = bodies[owner], child = bodies[index]
            let offset = parent.basis.inverse(child.position - parent.position)
            let axes = Basis(x: parent.basis.inverse(child.basis.x), y: parent.basis.inverse(child.basis.y),
                             z: parent.basis.inverse(child.basis.z))
            fixtures.append(Fixture(index: index, owner: owner, offset: offset, axes: axes))
            bodies[index].owner = owner
            bodies[index].orbitRadius = offset.norm
            bodies[index].sleeping = parent.sleeping
        }
    }

    private mutating func poseFixtures() {
        for fixture in fixtures {
            let p = bodies[fixture.owner]
            let arm = p.basis.rotate(fixture.offset)
            let basis = Basis(x: p.basis.rotate(fixture.axes.x), y: p.basis.rotate(fixture.axes.y),
                              z: p.basis.rotate(fixture.axes.z))
            bodies[fixture.index].position = p.position + arm
            bodies[fixture.index].basis = basis
            bodies[fixture.index].motion = RigidMotion(linear: p.motion.velocity(at: arm), angular: p.motion.angular)
        }
    }

    private func anchor(_ offset: D3, on index: Int) -> D3 {
        guard let owner = bodies[index].owner else { return offset }
        let shape = bodies[index], root = bodies[owner]
        return root.basis.inverse((shape.position - root.position) + shape.basis.rotate(offset))
    }

    mutating func connect(_ definitions: [String: DistanceJoint]) {
        guard !definitions.isEmpty else { return }
        var slots = [String: Int]()
        for i in bodies.indices { slots[bodies[i].id] = i }
        for name in definitions.keys.sorted() {
            var joint = definitions[name]!
            guard let i = slots[joint.a], let j = slots[joint.b ?? ""] else { continue }
            joint.anchorA = anchor(joint.anchorA, on: i)
            joint.anchorB = anchor(joint.anchorB, on: j)
            links.append(JointLink(name: name, joint: joint, i: slot(i), j: slot(j)))
            if j != 0 && !joint.collideConnected {
                // Filter just the named endpoint shapes. A pendulum
                // attached to a frame can still strike its side walls.
                suppressed.insert(ContactKey(a: joint.a, b: joint.b!))
            }
        }
    }

    mutating func simulate(ground: TerrainStream?, ocean: Ocean? = nil, seconds: Double = 0, beds: BreakerBeds = [:]) {
        guard bodies.count > 1 else { return }
        let dt = Game.timeStep / Double(settings.substeps)
        bounds.reserveCapacity(bodies.count - 1)
        for step in 0..<settings.substeps {
            var remaining = dt
            for i in 1..<bodies.count where bodies[i].inverseMass > 0 && !bodies[i].sleeping {
                let acceleration = settings.gravity * Double(bodies[i].material.gravity)
                let before = bodies[i].motion
                bodies[i].motion.linear.y -= acceleration * dt
                bodies[i].external.linear.y = -acceleration * dt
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
            for link in links where link.joint.swingDamping != nil && !broken.contains(link.name) {
                link.dampSwing(&bodies, dt: dt)
            }
            // Split at successive times of impact. Recompute the sweep after
            // each solve so a rebound can hit another object in this same tick.
            // Bound work in jams; never advance blindly through an unsolved hit.
            for _ in 0..<16 {
                if remaining <= 0 { break }
                poseFixtures()
                let duration = timeToContact(remaining, dt: dt, ground: ground)
                for i in 1..<bodies.count where bodies[i].owner == nil && !bodies[i].sleeping {
                    bodies[i].advance(duration)
                }
                poseFixtures()
                constraints.removeAll(keepingCapacity: true)
                if let ground {
                    for i in 1..<bodies.count where bodies[i].respondsToTerrain && !bodies[i].sleeping {
                        patch.terrain(bodies[i], ground)
                        if !patch.hits.isEmpty { register(i, 0, duration: duration) }
                    }
                }
                for (i, j) in pairs {
                    patch.intersect(bodies[i], bodies[j])
                    guard !patch.hits.isEmpty else { continue }
                    if (bodies[i].sleeping || bodies[j].sleeping) &&
                        bodies[i].material.kind != .trigger && bodies[j].material.kind != .trigger {
                        wake = bodies[slot(bodies[i].sleeping ? i : j)].id
                        return
                    }
                    register(i, j, duration: duration)
                }
                if !links.isEmpty {
                    joints.removeAll(keepingCapacity: true)
                    for link in links where !broken.contains(link.name) {
                        joints.append(JointConstraint(link, bodies[link.i], bodies[link.j], duration: max(dt / 64, duration)))
                    }
                }
                if !constraints.isEmpty || !joints.isEmpty { solve() }
                remaining -= duration
            }
        }
        for i in contacts.indices { contacts[i].finishWork() }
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
            bounds.append(Bounds(bodies[i], index: i, duration: duration))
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
        for index in bounds.indices {
            let one = bounds[index]
            for k in (index + 1)..<bounds.count {
                let two = bounds[k]
                if two.low[x] > one.high[x] { break }
                if two.low[y] > one.high[y] || two.high[y] < one.low[y]
                    || two.low[z] > one.high[z] || two.high[z] < one.low[z] { continue }
                let i = min(one.index, two.index), j = max(one.index, two.index)
                let a = bodies[i], b = bodies[j]
                let left = a.owner ?? i, right = b.owner ?? j
                if left == right { continue }
                if !suppressed.isEmpty && suppressed.contains(ContactKey(a: a.id, b: b.id)) { continue }
                let trigger = a.material.kind == .trigger || b.material.kind == .trigger
                if !trigger && bodies[left].inverseMass == 0 && bodies[right].inverseMass == 0 { continue }
                if !trigger && (a.sleeping || (bodies[left].inverseMass == 0 && !a.moving)) &&
                    (b.sleeping || (bodies[right].inverseMass == 0 && !b.moving)) { continue }
                if trigger && reports[ContactKey(a: a.id, b: b.id)] != nil { continue }
                pairs.append((i, j))
                fraction = min(fraction, physicsSweep(a, b, duration: duration))
            }
        }
        return duration * fraction
    }

    private mutating func register(_ i: Int, _ j: Int, duration: Double) {
        let a = bodies[i], b = bodies[j]
        let key = ContactKey(a: a.id, b: b.id)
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
            if let owner = a.owner { contacts[report].ownerA = bodies[owner].id }
            if let owner = b.owner { contacts[report].ownerB = bodies[owner].id }
        }
        if trigger { return }
        let left = slot(i), right = slot(j)
        let origin = a.position - bodies[left].position
        // A manifold stores the midpoint of the overlapping faces. Probe
        // the interface after separating them in inverse-mass proportion.
        // Otherwise even a shallow overlap can put the probe below a bed.
        // Terrain hits start on the moving face, not the midpoint.
        let ma = bodies[left].inverseMass, mb = bodies[right].inverseMass
        let correction = j == 0 ? 1 : 0.5 * (ma - mb) / (ma + mb)
        let start = constraints.count
        var mean: ContactSurface?
        var mixed = false
        for hit in patch.hits {
            // A face can straddle the edge of a pool or sheltered ground.
            // Each constraint gets the material and film under its own arm.
            let probe = a.position + (hit.arm + hit.normal * (correction * hit.depth))
            let surface = surfaces.contact(a: a, b: b, at: probe, basins: basins)
            if hit.meanSupport {
                mean = surface
            } else if let mean, mean.wetness != surface.wetness || (mean.water == nil) != (surface.water == nil) {
                mixed = true
            }
            let offset = PhysicsHit(normal: hit.normal, arm: origin + hit.arm, depth: hit.depth)
            // Preserve both actual material coordinates. The arithmetic
            // midpoint can be inside both objects during a finite step.
            let halfGap = j == 0 ? D3.zero : hit.normal * (0.5 * hit.depth)
            let localA = V3(a.basis.inverse(hit.arm - halfGap))
            let localB = j == 0 ? nil : V3(b.basis.inverse((a.position - b.position) + (hit.arm + halfGap)))
            constraints.append(PhysicsConstraint(left, right, report: report, a: bodies[left], b: bodies[right],
                                                 hit: offset, point: probe, surface: surface, localA: localA, localB: localB,
                                                 duration: duration))
        }
        // The optional centroid row stabilizes uniform stacks. Giving it
        // a dry rebound across a wet edge would suppress the edge's load
        // and the resulting torque. Let the real corners carry this face.
        if mixed { constraints.remove(at: start) }
    }

    private mutating func solve() {
        for _ in 0..<settings.velocityIterations {
            var error = 0.0
            for k in constraints.indices {
                let i = constraints[k].i, j = constraints[k].j
                var motion = bodies[i].motion
                error = max(error, constraints[k].solve(&motion, &bodies[j].motion))
                bodies[i].motion = motion
            }
            for k in joints.indices {
                let i = joints[k].link.i, j = joints[k].link.j
                var motion = bodies[i].motion
                error = max(error, joints[k].solve(&motion, &bodies[j].motion))
                bodies[i].motion = motion
            }
            if error < 1e-7 { break }
        }
        for row in joints where row.broken {
            broken.insert(row.link.name)
            guard !row.link.joint.collideConnected, let b = row.link.joint.b else { continue }
            let key = ContactKey(a: row.link.joint.a, b: b)
            if !links.contains(where: { link in
                guard !broken.contains(link.name), !link.joint.collideConnected, let other = link.joint.b else { return false }
                return ContactKey(a: link.joint.a, b: other) == key
            }) { suppressed.remove(key) }
        }
        // register() appends all rows of one pair contiguously. Keep the
        // effective mass from the same integration slice as the peak speed.
        var k = 0
        while k < constraints.count {
            let start = k, c = constraints[k]
            let a = bodies[c.i], b = bodies[c.j]
            let previous = contacts[c.report].closingSpeed
            var load = PhysicsConstraint.PatchLoad()
            repeat {
                let row = constraints[k]
                if row.impulse > 0 {
                    row.accumulate(in: &contacts[c.report], a: a.motion, b: b.motion, load: &load)
                }
                k += 1
            } while k < constraints.count && constraints[k].report == c.report
            if k > start + 1 && contacts[c.report].closingSpeed > previous {
                contacts[c.report].effectiveMass = load.mass(a, b)
            }
        }
        if shifts.isEmpty { shifts = Array(repeating: RigidMotion(), count: bodies.count) }
        for _ in 0..<settings.positionIterations {
            var error = 0.0
            for k in constraints.indices {
                let i = constraints[k].i, j = constraints[k].j
                var shift = shifts[i]
                error = max(error, constraints[k].project(&shift, &shifts[j]))
                shifts[i] = shift
            }
            for k in joints.indices where !broken.contains(joints[k].link.name) {
                let i = joints[k].link.i, j = joints[k].link.j
                var shift = shifts[i]
                error = max(error, joints[k].project(&shift, &shifts[j]))
                shifts[i] = shift
            }
            if error < 1e-8 { break }
        }
        for i in 1..<bodies.count where bodies[i].inverseMass > 0 && !bodies[i].sleeping {
            bodies[i].position += shifts[i].linear
            bodies[i].rotate(shifts[i].angular)
            shifts[i] = RigidMotion()
        }
    }
}

private extension TerrainStream {
    /// For fast motion sample the path, not just its far endpoint. Refine the
    /// first crossing so a rebound can use the remaining time in the tick.
    func timeToImpact(_ body: RigidBody, _ duration: Double) -> Double {
        let travel = body.motion.linear * duration
        let step = max(0.05, min(0.5, body.half.min()))
        if travel.absolute.max() <= step { return duration }
        let arm: D3
        if body.radius > 0 {
            arm = D3(0, -body.radius, 0)
        } else {
            let n = body.basis.inverse(D3(0, -1, 0))
            let a = n.absolute
            let i = a.x >= max(a.y, a.z) ? 0 : (a.y >= a.z ? 1 : 2)
            arm = body.basis[i] * copysign(body.half[i], n[i])
        }
        let origin = body.position + arm
        func above(_ t: Double) -> Bool {
            let p = origin + travel * t
            return p.y > height(x: p.x, z: p.z)
        }
        guard above(0) else { return duration }
        let count = Int(min(32, max(1, ceil(hypot(travel.x, travel.z) / step))))
        var start = 0.0
        for sample in 1...count {
            var end = Double(sample) / Double(count)
            if !above(end) {
                for _ in 0..<14 {
                    let mid = (start + end) * 0.5
                    if above(mid) { start = mid } else { end = mid }
                }
                return duration * end
            }
            start = end
        }
        return duration
    }
}

private extension ContactPatch {
    mutating func terrain(_ body: RigidBody, _ ground: TerrainStream) {
        hits.removeAll(keepingCapacity: true)
        func normal(at p: D3) -> D3 {
            let step = 0.05
            let dx = ground.height(x: p.x - step, z: p.z) - ground.height(x: p.x + step, z: p.z)
            let dz = ground.height(x: p.x, z: p.z - step) - ground.height(x: p.x, z: p.z + step)
            let n = D3(dx, 2 * step, dz)
            return n / n.norm
        }
        if body.radius > 0 {
            let n = normal(at: body.position)
            let arm = -n * body.radius
            let p = body.position + arm
            let depth = ground.height(x: p.x, z: p.z) - p.y
            if depth >= 0 { hits.append(PhysicsHit(normal: n, arm: arm, depth: depth * n.y)) }
            return
        }
        // Solve the downward face centers before the corners, just as for
        // a box manifold. On flat ground the normal load can then pass
        // through the center without transient corner torques each tick.
        for sample in 0..<11 {
            let i = sample < 3 ? sample + 8 : sample - 3
            let arm: D3
            if i < 8 {
                let signs = D3(i & 1 == 0 ? -1 : 1, i & 2 == 0 ? -1 : 1, i & 4 == 0 ? -1 : 1)
                arm = body.basis.rotate(signs * body.half)
            } else {
                let axis = body.basis[i - 8]
                if abs(axis.y) < 1e-6 { continue }
                arm = axis * -copysign(body.half[i - 8], axis.y)
            }
            let p = body.position + arm
            let depth = ground.height(x: p.x, z: p.z) - p.y
            if depth >= 0 {
                let n = normal(at: p)
                hits.append(PhysicsHit(normal: n, arm: arm, depth: depth * n.y))
            }
        }
    }
}
