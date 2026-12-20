import Foundation
import Dispatch

/// What solving one island took.
struct IslandWork {
    var velocityIterations = 0, positionIterations = 0
}

/// One slice laid open so that every island can be solved by itself.
///
/// An island reads the poses and masses of the bodies, which nothing
/// changes while islands are being solved, and writes the motions of its
/// own bodies, its own rows and its own contact reports. No two islands
/// write the same entry, so the result is the same whether they are solved
/// one after another or at once, and in whatever order they finish.
struct IslandSolver: @unchecked Sendable {
    let bodies: UnsafeBufferPointer<RigidBody>
    let velocities, shifts: Motions
    let constraints: UnsafeMutableBufferPointer<PhysicsConstraint>
    let joints: UnsafeMutableBufferPointer<JointConstraint>
    let contacts: UnsafeMutableBufferPointer<Contact>
    let thrusts: UnsafeMutableBufferPointer<D3>
    let spent: UnsafeMutableBufferPointer<IslandWork>
    let mechanism: MechanismRows?
    let islands: SolverIslands
    let duration: Double
    let velocityIterations, positionIterations: Int
    let holds: Bool
    var boundsDrives = true
    /// Whether what a spring pushes is stopped as what a motor drives is.
    var boundsSprings = true
    /// Whether a zero-`maxForce` (`slack`) spring is ignored when excluding
    /// sprung bodies from `hold`.
    var holdsSlack = true
    /// The largest change of speed in an iteration, in metres or radians a
    /// second, below which the contacts and locks have settled among
    /// themselves. A body left slower than this stays within the hundredth
    /// of a millimetre by which a resting pair overlaps.
    static let settled = 1e-5
    /// The change of speed a spring or a motor would still make, were it
    /// solved once more, above which it and a contact have not agreed.
    static let contested = 1e-4

    /// The whole solve of one island: resume the kept loads, iterate
    /// velocities until they settle, report what the contacts did, then
    /// iterate positions.
    func solve(_ island: Int) {
        let lists = Lists(islands, island)
        resume(lists)
        var work = IslandWork(), error = 0.0
        let first = boundsSprings && !lists.rows.isEmpty && pushes(lists)
        for _ in 0..<velocityIterations {
            work.velocityIterations += 1
            error = step(lists, first ? .first : .all)
            if error < 1e-7 { break }
        }
        if boundsSprings, error >= IslandSolver.settled { work.velocityIterations += settle(lists) }
        report(lists.rows)
        mechanism?.lead(groups: lists.groups, couplings: lists.tied, shifts)
        if holds { hold(island, lists) }
        if boundsDrives || boundsSprings { boundDriven(lists) }
        for _ in 0..<positionIterations {
            work.positionIterations += 1
            if project(lists) < 1e-8 { break }
        }
        spent[island] = work
    }

    /// Every island iterated together until the last has settled, which is
    /// how the whole scene was solved before it was divided. Measurement only.
    func solveInStep() {
        let all = (0..<islands.count).map { Lists(islands, $0) }
        var work = IslandWork()
        for lists in all { resume(lists) }
        for _ in 0..<velocityIterations {
            work.velocityIterations += 1
            if all.reduce(0, { max($0, step($1)) }) < 1e-7 { break }
        }
        if boundsSprings { for lists in all { work.velocityIterations += settle(lists) } }
        for (island, lists) in all.enumerated() {
            report(lists.rows)
            mechanism?.lead(groups: lists.groups, couplings: lists.tied, shifts)
            if holds { hold(island, lists) }
            if boundsDrives || boundsSprings { boundDriven(lists) }
        }
        for _ in 0..<positionIterations {
            work.positionIterations += 1
            if all.reduce(0, { max($0, project($1)) }) < 1e-8 { break }
        }
        for n in all.indices { spent[n] = work }
    }

    /// The rows of one island: contacts, distance joints, mechanisms and
    /// coupling rows, each in the order of the whole slice.
    struct Lists {
        let rows, links, groups, tied: ArraySlice<Int32>

        init(_ islands: SolverIslands, _ island: Int) {
            rows = islands.contacts.items[islands.contacts.range(island)]
            links = islands.joints.items[islands.joints.range(island)]
            groups = islands.groups.items[islands.groups.range(island)]
            tied = islands.couplings.items[islands.couplings.range(island)]
        }
    }

    /// Start from the loads kept from the last solve. Every row captured
    /// its incident velocity when it was built, so a resumed load cannot be
    /// mistaken for part of the approach.
    private func resume(_ lists: Lists) {
        let v = velocities
        for item in lists.rows {
            let k = Int(item), i = constraints[k].i, j = constraints[k].j
            var a = v[i], b = v[j]
            constraints[k].warmStart(&a, &b, duration: duration)
            if constraints[k].movesA { v[i] = a }
            if constraints[k].movesB { v[j] = b }
        }
        for item in lists.links {
            let k = Int(item), i = joints[k].link.i, j = joints[k].link.j
            var a = v[i], b = v[j]
            joints[k].warmStart(&a, &b)
            if joints[k].massA > 0 { v[i] = a }
            if joints[k].massB > 0 { v[j] = b }
        }
        mechanism?.warmStart(groups: lists.groups, couplings: lists.tied, v)
    }

    /// The order of one velocity iteration: every row in the order of the
    /// slice; the rows that push first and then the rest; or the rest alone.
    enum Order { case all, first, held }

    /// One velocity iteration. Returns the largest speed change of any row.
    func step(_ lists: Lists, _ order: Order = .all) -> Double {
        let v = velocities
        var error = 0.0
        if order == .first {
            for item in lists.links where joints[Int(item)].softness > 0 {
                let k = Int(item), i = joints[k].link.i, j = joints[k].link.j
                var a = v[i], b = v[j]
                error = max(error, joints[k].solve(&a, &b))
                if joints[k].massA > 0 { v[i] = a }
                if joints[k].massB > 0 { v[j] = b }
            }
            if let mechanism {
                error = max(error, mechanism.solve(groups: lists.groups, couplings: lists.tied, v, part: .pushes))
            }
        }
        for item in lists.rows {
            let k = Int(item), i = constraints[k].i, j = constraints[k].j
            var a = v[i], b = v[j]
            error = max(error, constraints[k].solve(&a, &b))
            if constraints[k].movesA { v[i] = a }
            if constraints[k].movesB { v[j] = b }
        }
        for item in lists.links where order == .all || joints[Int(item)].softness == 0 {
            let k = Int(item), i = joints[k].link.i, j = joints[k].link.j
            var a = v[i], b = v[j]
            error = max(error, joints[k].solve(&a, &b))
            if joints[k].massA > 0 { v[i] = a }
            if joints[k].massB > 0 { v[j] = b }
        }
        if let mechanism {
            error = max(error, mechanism.solve(groups: lists.groups, couplings: lists.tied, v,
                                               part: order == .all ? .all : .holds))
        }
        return error
    }

    /// One position iteration. Returns the largest shift of any row.
    private func project(_ lists: Lists) -> Double {
        let s = shifts
        var error = 0.0
        for item in lists.rows {
            let k = Int(item), i = constraints[k].i, j = constraints[k].j
            var a = s[i], b = s[j]
            error = max(error, constraints[k].project(&a, &b))
            if constraints[k].movesA { s[i] = a }
            if constraints[k].movesB { s[j] = b }
        }
        for item in lists.links where !joints[Int(item)].broken {
            let k = Int(item), i = joints[k].link.i, j = joints[k].link.j
            var a = s[i], b = s[j]
            error = max(error, joints[k].project(&a, &b))
            if joints[k].massA > 0 { s[i] = a }
            if joints[k].massB > 0 { s[j] = b }
        }
        if let mechanism { error = max(error, mechanism.project(groups: lists.groups, couplings: lists.tied, s)) }
        return error
    }
}

/// Hands out the islands of a slice to whichever thread asks next.
private final class IslandQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0
    private let count: Int

    init(_ count: Int) { self.count = count }

    func take() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard next < count else { return nil }
        next += 1
        return next - 1
    }
}

extension PhysicsWorld {
    /// Rows a slice must hold outside its largest island before more than
    /// one thread is used. Below this, waking the threads costs more than
    /// they save. It changes time and nothing else.
    static let parallelRows = 1500

    /// Solve one slice island by island and keep the loads it found.
    mutating func solve(_ duration: Double, sustained: Bool, activeSlots: [Int]? = nil, includeMechanisms: Bool = true) {
        islands.partition(bodies: bodies, constraints: constraints, joints: joints, mechanism: mechanism,
                          reports: contacts.count, includeMechanisms: includeMechanisms)
        let count = islands.count
        if velocities.count != bodies.count { velocities = Array(repeating: RigidMotion(), count: bodies.count) }
        if shifts.isEmpty { shifts = Array(repeating: RigidMotion(), count: bodies.count) }
        // The rows read the motion of both their bodies, movable or not.
        for row in constraints {
            velocities[row.i] = bodies[row.i].motion
            velocities[row.j] = bodies[row.j].motion
        }
        for row in joints {
            velocities[row.link.i] = bodies[row.link.i].motion
            velocities[row.link.j] = bodies[row.link.j].motion
        }
        if includeMechanisms {
            for (index, link) in mechanism.links.enumerated() where !mechanism.still[index] {
                velocities[link.i] = bodies[link.i].motion
                velocities[link.j] = bodies[link.j].motion
            }
        }
        spent.removeAll(keepingCapacity: true)
        spent.append(contentsOf: repeatElement(IslandWork(), count: count))
        let mechRows = includeMechanisms ? mechanism.rowCount : 0
        let rows = constraints.count + joints.count + mechRows
        var largest = 0
        for n in 0..<count where threads > 1 {
            largest = max(largest, islands.contacts.range(n).count + islands.joints.range(n).count)
        }
        let workers = threads > 1 && count > 1 && rows - largest >= Self.parallelRows ? min(threads, count) : 1
        let islands = islands, settings = settings, jointed = mechRows > 0, inStep = inStep, holds = holds
        let drives = changes.drives, springs = changes.springs, slack = changes.slack
        func run(_ rows: MechanismRows?) {
            bodies.withUnsafeBufferPointer { bodies in
                velocities.withUnsafeMutableBufferPointer { velocities in
                    shifts.withUnsafeMutableBufferPointer { shifts in
                        constraints.withUnsafeMutableBufferPointer { constraints in
                            joints.withUnsafeMutableBufferPointer { joints in
                                contacts.withUnsafeMutableBufferPointer { contacts in
                                    thrusts.withUnsafeMutableBufferPointer { thrusts in
                                        spent.withUnsafeMutableBufferPointer { spent in
                                            var solver = IslandSolver(
                                                bodies: bodies, velocities: velocities.baseAddress!, shifts: shifts.baseAddress!,
                                                constraints: constraints, joints: joints, contacts: contacts, thrusts: thrusts,
                                                spent: spent,
                                                mechanism: rows, islands: islands, duration: duration,
                                                velocityIterations: settings.velocityIterations,
                                                positionIterations: settings.positionIterations, holds: holds)
                                            solver.boundsDrives = drives
                                            solver.boundsSprings = springs
                                            solver.holdsSlack = slack
                                            if inStep { return solver.solveInStep() }
                                            guard workers > 1 else {
                                                for n in 0..<count { solver.solve(n) }
                                                return
                                            }
                                            let queue = IslandQueue(count), shared = solver
                                            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                                                while let n = queue.take() { shared.solve(n) }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if jointed { mechanism.withRows { run($0) } } else { run(nil) }
        for slot in islands.members { bodies[Int(slot)].motion = velocities[Int(slot)] }
        work.slices += 1
        work.rows += rows
        work.islands += count
        work.largestIsland = max(work.largestIsland, islands.largest)
        // The slowest island sets the figure, as it did when the whole
        // scene iterated until its last row had settled.
        work.velocityIterations += spent.reduce(0) { max($0, $1.velocityIterations) }
        work.positionIterations += spent.reduce(0) { max($0, $1.positionIterations) }
        for n in 0..<count {
            let size = islands.contacts.range(n).count + islands.joints.range(n).count
            work.rowIterations += size * spent[n].velocityIterations
        }
        keepLoads(duration, sustained: sustained, includeMechanisms: includeMechanisms)
        if changes.springs && includeMechanisms { sweepShifts() }
        if let activeSlots {
            for i in activeSlots where bodies[i].inverseMass > 0 && !bodies[i].sleeping {
                bodies[i].position += shifts[i].linear
                bodies[i].rotate(shifts[i].angular)
                shifts[i] = RigidMotion()
            }
        } else {
            for i in 1..<bodies.count where bodies[i].inverseMass > 0 && !bodies[i].sleeping {
                bodies[i].position += shifts[i].linear
                bodies[i].rotate(shifts[i].angular)
                shifts[i] = RigidMotion()
            }
        }
    }

    /// After the islands are solved: retire what broke and keep every
    /// load for the next slice, in the order of the whole scene's rows.
    private mutating func keepLoads(_ duration: Double, sustained: Bool, includeMechanisms: Bool) {
        if includeMechanisms && mechanism.rowCount > 0 {
            mechanism.gatherBroken()
            if !mechanism.fresh.isEmpty { retireBrokenMechanisms() }
        }
        for row in joints where row.broken {
            broken.insert(row.link.name)
            linkLoads[row.link.row] = nil
            guard let key = filter(row.link.joint) else { continue }
            if !links.contains(where: { !broken.contains($0.name) && filter($0.joint) == key }), !mechanismHolds(key) {
                suppressed.remove(key)
            }
        }
        solved.removeAll()
        let carry = changes.carried
        // An island whose springs or motors stayed contested (requiring `settle`)
        // holds a transient, patience-clamped spring impulse rather than a steady
        // carried load; keep it on the original `steady` rule so 1-substep stiff
        // chains do not carry spike impulses across slices.
        var contested = [Bool]()
        if carry, spent.contains(where: { $0.velocityIterations > settings.velocityIterations }) {
            contested = Array(repeating: false, count: constraints.count)
            for n in 0..<islands.count where spent[n].velocityIterations > settings.velocityIterations {
                for item in islands.contacts.items[islands.contacts.range(n)] { contested[Int(item)] = true }
            }
        }
        for (k, row) in constraints.enumerated() {
            let allow = carry && (contested.isEmpty || !contested[k])
            if let load = row.load(over: duration, sustained: sustained, a: bodies[row.i].motion, b: bodies[row.j].motion, carry: allow) {
                solved.append(load, to: row.shapes)
            }
        }
        solved.close()
        swap(&manifolds, &solved)
        if sustained {
            for row in joints where !row.broken { linkLoads[row.link.row] = row.force }
        }
        if includeMechanisms && mechanism.rowCount > 0 { mechanism.keep(sustained: sustained) }
    }
}
