import Foundation

/// Everything besides distance joints that ties bodies together: six-axis
/// joints, couplings between them, and groups of colliders that never touch
/// one another, such as the bones of one ragdoll.
struct Mechanisms {
    var joints: [String: Joint] = [:]
    var bondNames = Set<String>()
    var couplings: [String: JointCoupling] = [:]
    var groups: [String: [String]] = [:]
    /// Motion of driven kinematic colliders over this tick, turning included.
    var prescribed: [String: RigidMotion] = [:]

    var isEmpty: Bool { joints.isEmpty && couplings.isEmpty && groups.isEmpty }

    /// Joints and couplings share one namespace with distance joints,
    /// because a kept load is filed under the name alone.
    func names(_ name: String) -> Bool { joints[name] != nil || couplings[name] != nil }

    /// The colliders a named joint or coupling acts on.
    func endpoints(_ name: String) -> [String]? {
        if let joint = joints[name] { return joint.endpoints }
        guard let coupling = couplings[name] else { return nil }
        return (joints[coupling.a]?.endpoints ?? []) + (joints[coupling.b]?.endpoints ?? [])
    }

    /// Dynamic bodies held by any joint. They stay awake with their island.
    func attach(_ attached: inout Set<String>, in entities: [String: Entity]) {
        for joint in joints.values where !joint.separated {
            for id in joint.endpoints {
                if let entity = entities[id], let owner = Physics.dynamicOwner(entity, in: entities) { attached.insert(owner) }
            }
        }
    }
}

/// The joints of one tick and the working storage of their solve.
struct MechanismState {
    /// Measurement only. False leaves every lock to the row-by-row iteration.
    var direct = true
    var stiffness = JointStiffness()
    private(set) var links: [MechanismLink] = []
    private(set) var couplings: [CouplingLink] = []
    /// Loads in newtons or newton-metres per slot of each link, resumed by
    /// the next slice. A gear keeps its load and then its accumulated slip.
    var loads: [[Double]] = []
    var couplingLoads: [[Double]] = []
    var rows: [JointRow] = []
    var couplingRows: [CouplingRow] = []
    /// Links that broke in the latest solve, for the world to retire.
    var fresh: [Int] = []
    /// Pairs of colliders in one group, which never touch.
    var grouped = Set<UInt64>()
    private var names: [String] = [], couplingNames: [String] = []
    /// Links outwards from an anchor, mechanism after mechanism, and the
    /// mechanism of each link. The island solve reads these and those below.
    var order: [Int] = [], islands: [Range<Int>] = [], island: [Int] = []
    private var signature: [Int] = []
    /// Whether a joint holds the body in each slot.
    private var jointed: [Bool] = []
    var dead: [Bool] = [], retired: [Bool] = []
    /// Mechanisms whose bodies are asleep, and the same by link. They have
    /// no rows, and the loads they went to sleep with are left alone.
    var idle: [Bool] = []
    var still: [Bool] = []
    var spans: [Range<Int>] = [], extent: [Range<Int>] = []
    var blocks: [JointBlock] = []
    private var seen: [Int] = []
    var breakable: [Int] = []
    private var progressive: [(link: Int, force: Double?, torque: Double?)] = []
    /// Normalized peak for progressive bonds across all solver slices of this tick.
    var bondPeaks = [String: Double]()
    /// The breakable links of each mechanism. Empty when nothing can break.
    var fragile: [[Int]] = []
    var step = 0.0
    /// Seconds by which the resumed loads lead the positions of this slice.
    var ahead = 0.0
    /// Whether a joint's locks answer each of its other rows at once. See `MechanismRows.answer`.
    var answers = true
    /// Measurement only. False gives a spring the whole of its step in every
    /// slice, however short the slice. See `JointRow.oscillator`.
    var paces = true
    /// With `paired`: speculative rigid stops (`gap >= 0`) also project in the
    /// position pass. See `JointRow.limit`.
    var projectsStops = true
    private var scratch: [Double] = []

    var isEmpty: Bool { links.isEmpty }
    var rowCount: Int { rows.count + couplingRows.count }

    mutating func reset() {
        let direct = self.direct, stiffens = stiffness.enabled
        self = MechanismState()
        self.direct = direct
        stiffness.enabled = stiffens
    }

    func alive(_ index: Int) -> Bool { !dead[index] }
    func binds(_ body: Int) -> Bool { body < jointed.count && jointed[body] }

    /// Bind the definitions to this tick's bodies. `resolve` returns the two
    /// body slots and the joint with its frames moved onto them, or nil when
    /// an end has no collider or nothing in it can move.
    mutating func bind(_ definitions: Mechanisms, kept: [String: [Double]],
                       resolve: (Joint) -> (i: Int, j: Int, freeA: Bool, freeB: Bool, joint: Joint)?) {
        if names.count != definitions.joints.count || !names.allSatisfy({ definitions.joints[$0] != nil }) {
            names = definitions.joints.keys.sorted()
        }
        if couplingNames.count != definitions.couplings.count || !couplingNames.allSatisfy({ definitions.couplings[$0] != nil }) {
            couplingNames = definitions.couplings.keys.sorted()
        }
        links.removeAll(keepingCapacity: true)
        loads.removeAll(keepingCapacity: true)
        breakable.removeAll(keepingCapacity: true)
        progressive.removeAll(keepingCapacity: true)
        // Rows belong to one slice of the links they were built from.
        rows.removeAll(keepingCapacity: true)
        couplingRows.removeAll(keepingCapacity: true)
        var mark = [Int]()
        mark.reserveCapacity(names.count * 2)
        var position = [String: Int]()
        for name in names {
            let definition = definitions.joints[name]!
            guard !definition.separated, var bound = resolve(definition.deformed) else { continue }
            // Progressive bonds release between ticks. Keep their full reaction for
            // damage measurement and bypass the instantaneous impulse limiter.
            if bound.joint.bond != nil {
                progressive.append((links.count, bound.joint.breakForce, bound.joint.breakTorque))
                bound.joint.breakForce = nil
                bound.joint.breakTorque = nil
                bound.joint.bond = nil
            }
            let slots = bound.joint.slots
            if bound.joint.breakForce != nil || bound.joint.breakTorque != nil { breakable.append(links.count) }
            if !couplingNames.isEmpty { position[name] = links.count }
            links.append(MechanismLink(name: name, joint: bound.joint, i: bound.i, j: bound.j, freeA: bound.freeA,
                                       freeB: bound.freeB, slots: slots))
            let old = kept[name]
            loads.append(old?.count == slots.count ? old! : Array(repeating: 0, count: slots.count))
            mark.append(bound.freeA ? bound.i : -1)
            mark.append(bound.freeB ? bound.j : -1)
        }
        dead = Array(repeating: false, count: links.count)
        retired = dead
        still = dead
        if mark != signature {
            signature = mark
            arrange()
        }
        idle = Array(repeating: false, count: islands.count)
        fragile.removeAll(keepingCapacity: true)
        if !breakable.isEmpty {
            fragile = Array(repeating: [], count: islands.count)
            for index in breakable { fragile[island[index]].append(index) }
        }
        couplings.removeAll(keepingCapacity: true)
        couplingLoads.removeAll(keepingCapacity: true)
        for name in couplingNames {
            let coupling = definitions.couplings[name]!
            guard let a = position[coupling.a], let b = position[coupling.b],
                  let axisA = Joint.axisNames.firstIndex(of: coupling.axisA),
                  let axisB = Joint.axisNames.firstIndex(of: coupling.axisB) else { continue }
            couplings.append(CouplingLink(name: name, coupling: coupling, a: a, b: b, axisA: axisA, axisB: axisB))
            let old = kept[name]
            couplingLoads.append(old?.count == 2 ? old! : [0, 0])
        }
    }

    /// Group links into islands joined through moving bodies and order each
    /// outwards from a link anchored to something static, breadth first.
    /// That order keeps the factor's envelope narrow, and it is also the
    /// order in which the iteration carries a load from the anchor outwards.
    private mutating func arrange() {
        var touching = [Int: [Int]]()
        var anchored = [Bool]()
        for (n, link) in links.enumerated() {
            anchored.append(!link.freeA || !link.freeB)
            if link.freeA { touching[link.i, default: []].append(n) }
            if link.freeB { touching[link.j, default: []].append(n) }
        }
        order.removeAll(keepingCapacity: true)
        islands.removeAll(keepingCapacity: true)
        island = Array(repeating: 0, count: links.count)
        jointed = Array(repeating: false, count: (signature.max() ?? -1) + 1)
        for body in signature where body >= 0 { jointed[body] = true }
        var visited = Array(repeating: false, count: links.count)
        func grow(from seed: Int) {
            let start = order.count
            visited[seed] = true
            order.append(seed)
            var head = start
            while head < order.count {
                let link = links[order[head]]
                head += 1
                for body in [link.freeA ? link.i : -1, link.freeB ? link.j : -1] where body >= 0 {
                    for next in touching[body]! where !visited[next] {
                        visited[next] = true
                        order.append(next)
                    }
                }
            }
            for position in start..<order.count { island[order[position]] = islands.count }
            islands.append(start..<order.count)
        }
        for n in links.indices where anchored[n] && !visited[n] { grow(from: n) }
        for n in links.indices where !visited[n] { grow(from: n) }
        blocks = Array(repeating: JointBlock(), count: islands.count)
        extent = Array(repeating: 0..<0, count: islands.count)
    }

    /// Take the joints' poses for the slice about to be solved, and give the
    /// bodies the inertia it is solved with. Contacts are built after this,
    /// so every row of the slice sees the same body.
    mutating func stiffen(_ bodies: inout [RigidBody], substep: Double, warm: Bool) {
        stiffness.prepare(links, loads: loads, dead: dead, still: still, &bodies, substep: substep, warm: warm)
    }

    mutating func relax(_ bodies: inout [RigidBody]) { stiffness.restore(&bodies) }

    /// Build every row of a slice from the poses `stiffen` took.
    mutating func build(_ bodies: [RigidBody], dt: Double, duration: Double, substep: Double, first: Bool,
                        warm: Bool) -> Int {
        step = dt
        ahead = first ? duration * substep / dt : 0
        rows.removeAll(keepingCapacity: true)
        if spans.count != links.count { spans = Array(repeating: 0..<0, count: links.count) }
        if seen.count != bodies.count { seen = Array(repeating: -1, count: bodies.count) }
        for n in islands.indices {
            let start = rows.count
            blocks[n].clear()
            for position in islands[n] {
                let index = order[position], link = links[index], first = rows.count
                if !dead[index] && !idle[n] {
                    link.build(index: index, bodies[link.i], bodies[link.j], stiffness.poses[index], dt: dt,
                               loads: warm ? loads[index] : nil, answers: answers,
                               span: paces ? SliceSpan(substep: substep, elapsed: duration) : nil,
                               projectsStops: projectsStops, into: &rows, scratch: &scratch)
                }
                spans[index] = first..<rows.count
            }
            extent[n] = start..<rows.count
            guard direct, !idle[n] else { continue }
            for r in extent[n] where rows[r].block { blocks[n].rows.append(r) }
            blocks[n].factor(rows, seen: &seen)
            guard blocks[n].factored else { continue }
            for r in extent[n] where !rows[r].block { rows[r].k = rows[r].reduced }
        }
        var resumed = 0
        for row in rows where row.impulse != 0 { resumed += 1 }
        couplingRows.removeAll(keepingCapacity: true)
        for (n, bound) in couplings.enumerated() where !dead[bound.a] && !dead[bound.b] && !still[bound.a] && !still[bound.b] {
            let one = links[bound.a], two = links[bound.b], coupling = bound.coupling
            let a = bodies[one.i], b = bodies[one.j], c = bodies[two.i], d = bodies[two.j]
            let poseA = stiffness.poses[bound.a], poseB = stiffness.poses[bound.b]
            guard var row = CouplingRow(link: n, one.row(bound.axisA, slot: 0, index: bound.a, a, b, poseA),
                                        two.row(bound.axisB, slot: 0, index: bound.b, c, d, poseB), ratio: coupling.ratio)
            else { continue }
            switch coupling.kind {
            case .gear:
                // Angles wrap, so the slip between two gears cannot be read
                // from the pose. It is what the rates failed to cancel,
                // summed over time, and a fifth of it is taken back per substep.
                couplingLoads[n][1] += row.speed(bodies) * duration
                row.bias = 0.2 * couplingLoads[n][1] / substep
            case .pulley:
                let gap = (coupling.length ?? 0) - (poseA.coordinate(bound.axisA) + coupling.ratio * poseB.coordinate(bound.axisB))
                guard gap <= max(0.02, 2 * abs(row.speed(bodies)) * dt) else { continue }
                row.upper = 0
                row.bias = -max(gap, 0) / dt
                if gap < 0 {
                    row.projects = true
                    row.correction = 0.92 * gap
                }
            }
            if warm {
                row.impulse = min(row.upper, max(row.lower, couplingLoads[n][0] * dt))
                row.resumed = row.impulse
                if row.impulse != 0 { resumed += 1 }
            }
            couplingRows.append(row)
        }
        return resumed
    }

    /// Keep the loads to resume from. A slice cut short by an impact
    /// measures an impulse and not a steady force, so it may lower an
    /// estimate but never raise it, the rule contact points follow.
    mutating func keep(sustained: Bool) {
        for bond in progressive where !still[bond.link] {
            let impulse = JointRow.transmitted(rows[spans[bond.link]])
            let force = bond.force.map { impulse.force.norm / (step * $0) } ?? 0
            let torque = bond.torque.map { impulse.torque.norm / (step * $0) } ?? 0
            let name = links[bond.link].name
            bondPeaks[name] = max(bondPeaks[name] ?? 0, force, torque)
        }
        for index in links.indices where !dead[index] && !still[index] {
            if sustained { for n in loads[index].indices { loads[index][n] = 0 } }
            var torque = D3.zero, turning = false
            for r in spans[index] {
                let force = rows[r].impulse / step, slot = rows[r].slot
                if rows[r].vector {
                    torque += rows[r].angularA * force
                    turning = true
                } else if sustained || abs(force) < abs(loads[index][slot]) { loads[index][slot] = force }
            }
            guard turning else { continue }
            let base = loads[index].count - 3
            let old = D3(loads[index][base], loads[index][base + 1], loads[index][base + 2])
            if sustained || torque.norm < old.norm { for k in 0..<3 { loads[index][base + k] = torque[k] } }
        }
        var emitted = Array(repeating: false, count: sustained ? couplings.count : 0)
        for row in couplingRows {
            let force = row.impulse / step
            if sustained { emitted[row.link] = true }
            if sustained || abs(force) < abs(couplingLoads[row.link][0]) { couplingLoads[row.link][0] = force }
        }
        for n in emitted.indices where !emitted[n] && !still[couplings[n].a] { couplingLoads[n][0] = 0 }
    }
}
