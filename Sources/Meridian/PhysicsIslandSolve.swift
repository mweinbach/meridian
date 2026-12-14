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
struct IslandSolver {
    let bodies: UnsafeBufferPointer<RigidBody>
    let velocities, shifts: Motions
    let constraints: UnsafeMutableBufferPointer<PhysicsConstraint>
    let joints: UnsafeMutableBufferPointer<JointConstraint>
    let contacts: UnsafeMutableBufferPointer<Contact>
    let spent: UnsafeMutableBufferPointer<IslandWork>
    let mechanism: MechanismRows?
    let islands: SolverIslands
    let duration: Double
    let velocityIterations, positionIterations: Int

    /// The whole solve of one island: resume the kept loads, iterate
    /// velocities until they settle, report what the contacts did, then
    /// iterate positions.
    func solve(_ island: Int) {
        let lists = Lists(islands, island)
        resume(lists)
        var work = IslandWork()
        for _ in 0..<velocityIterations {
            work.velocityIterations += 1
            if step(lists) < 1e-7 { break }
        }
        report(lists.rows)
        mechanism?.lead(groups: lists.groups, couplings: lists.tied, shifts)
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
        for lists in all {
            report(lists.rows)
            mechanism?.lead(groups: lists.groups, couplings: lists.tied, shifts)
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

    /// One velocity iteration. Returns the largest speed change of any row.
    private func step(_ lists: Lists) -> Double {
        let v = velocities
        var error = 0.0
        for item in lists.rows {
            let k = Int(item), i = constraints[k].i, j = constraints[k].j
            var a = v[i], b = v[j]
            error = max(error, constraints[k].solve(&a, &b))
            if constraints[k].movesA { v[i] = a }
            if constraints[k].movesB { v[j] = b }
        }
        for item in lists.links {
            let k = Int(item), i = joints[k].link.i, j = joints[k].link.j
            var a = v[i], b = v[j]
            error = max(error, joints[k].solve(&a, &b))
            if joints[k].massA > 0 { v[i] = a }
            if joints[k].massB > 0 { v[j] = b }
        }
        if let mechanism { error = max(error, mechanism.solve(groups: lists.groups, couplings: lists.tied, v)) }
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

    /// Gather what the rows of each pair did into the pair's report. Rows
    /// built together for one pair are neighbours in the slice. Keep the
    /// effective mass from the same slice as the peak closing speed.
    private func report(_ rows: ArraySlice<Int32>) {
        var m = rows.startIndex
        while m < rows.endIndex {
            let first = m, head = Int(rows[m]), report = constraints[head].report
            let i = constraints[head].i, j = constraints[head].j
            let previous = contacts[report].closingSpeed
            var load = PhysicsConstraint.PatchLoad()
            var k = head
            repeat {
                k = Int(rows[m])
                if constraints[k].impulse > 0 {
                    constraints[k].accumulate(in: &contacts[report], a: velocities[i], b: velocities[j], load: &load)
                }
                m += 1
            } while m < rows.endIndex && Int(rows[m]) == k + 1 && constraints[k + 1].report == report
            if m > first + 1 && contacts[report].closingSpeed > previous {
                contacts[report].effectiveMass = load.mass(bodies[i], bodies[j])
            }
        }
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
    mutating func solve(_ duration: Double, sustained: Bool) {
        islands.partition(bodies: bodies, constraints: constraints, joints: joints, mechanism: mechanism,
                          reports: contacts.count)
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
        for (index, link) in mechanism.links.enumerated() where !mechanism.still[index] {
            velocities[link.i] = bodies[link.i].motion
            velocities[link.j] = bodies[link.j].motion
        }
        spent.removeAll(keepingCapacity: true)
        spent.append(contentsOf: repeatElement(IslandWork(), count: count))
        let rows = constraints.count + joints.count + mechanism.rowCount
        var largest = 0
        for n in 0..<count where threads > 1 {
            largest = max(largest, islands.contacts.range(n).count + islands.joints.range(n).count)
        }
        let workers = threads > 1 && count > 1 && rows - largest >= Self.parallelRows ? min(threads, count) : 1
        let islands = islands, settings = settings, jointed = mechanism.rowCount > 0, inStep = inStep
        func run(_ rows: MechanismRows?) {
            bodies.withUnsafeBufferPointer { bodies in
                velocities.withUnsafeMutableBufferPointer { velocities in
                    shifts.withUnsafeMutableBufferPointer { shifts in
                        constraints.withUnsafeMutableBufferPointer { constraints in
                            joints.withUnsafeMutableBufferPointer { joints in
                                contacts.withUnsafeMutableBufferPointer { contacts in
                                    spent.withUnsafeMutableBufferPointer { spent in
                                        let solver = IslandSolver(
                                            bodies: bodies, velocities: velocities.baseAddress!, shifts: shifts.baseAddress!,
                                            constraints: constraints, joints: joints, contacts: contacts, spent: spent,
                                            mechanism: rows, islands: islands, duration: duration,
                                            velocityIterations: settings.velocityIterations,
                                            positionIterations: settings.positionIterations)
                                        if inStep { return solver.solveInStep() }
                                        guard workers > 1 else {
                                            for n in 0..<count { solver.solve(n) }
                                            return
                                        }
                                        let queue = IslandQueue(count)
                                        DispatchQueue.concurrentPerform(iterations: workers) { _ in
                                            while let n = queue.take() { solver.solve(n) }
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
        keepLoads(duration, sustained: sustained)
        for i in 1..<bodies.count where bodies[i].inverseMass > 0 && !bodies[i].sleeping {
            bodies[i].position += shifts[i].linear
            bodies[i].rotate(shifts[i].angular)
            shifts[i] = RigidMotion()
        }
    }

    /// After the islands are solved: retire what broke and keep every
    /// load for the next slice, in the order of the whole scene's rows.
    private mutating func keepLoads(_ duration: Double, sustained: Bool) {
        if mechanism.rowCount > 0 {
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
        for row in constraints {
            if let load = row.load(over: duration, sustained: sustained) { solved.append(load, to: row.shapes) }
        }
        solved.close()
        swap(&manifolds, &solved)
        if sustained {
            for row in joints where !row.broken { linkLoads[row.link.row] = row.force }
        }
        if mechanism.rowCount > 0 { mechanism.keep(sustained: sustained) }
    }
}
