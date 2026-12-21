import Foundation

/// Items filed by island, each island's in the order they were added. The
/// solver walks one island's rows in the order the whole scene's rows were
/// built, so a scene that is one island is solved exactly as before.
struct IslandList {
    /// Where each island's items begin in `items`, with one entry past the end.
    private(set) var start: [Int32] = [0]
    private(set) var items: [Int32] = []
    private var keys: [Int32] = []

    mutating func removeAll() { keys.removeAll(keepingCapacity: true) }

    /// File the next item under an island, or under none with −1.
    mutating func append(_ island: Int32) { keys.append(island) }

    /// A stable counting sort of the items by island.
    mutating func close(islands: Int) {
        start.removeAll(keepingCapacity: true)
        start.append(contentsOf: repeatElement(0, count: islands + 1))
        var filed = 0
        for key in keys where key >= 0 {
            start[Int(key) + 1] += 1
            filed += 1
        }
        for n in 0..<islands { start[n + 1] += start[n] }
        items.removeAll(keepingCapacity: true)
        items.append(contentsOf: repeatElement(0, count: filed))
        for (item, key) in keys.enumerated() where key >= 0 {
            items[Int(start[Int(key)])] = Int32(item)
            start[Int(key)] += 1
        }
        // Filling advanced every start to the next island's; step them back.
        var n = islands
        while n > 0 {
            start[n] = start[n - 1]
            n -= 1
        }
        start[0] = 0
    }

    func range(_ island: Int) -> Range<Int> { Int(start[island])..<Int(start[island + 1]) }
}

/// The bodies one slice can move, grouped by what holds them together.
///
/// Two bodies share an island when a contact, a distance joint, a six-axis
/// joint or a coupling acts on both. A body that cannot move, such as the
/// ground, a wall or a driven collider, joins nothing: two piles on one
/// floor are two islands. Nothing in one island can change anything in
/// another during a slice, so each is solved by itself, stops iterating
/// when it has converged, and may be solved on another thread.
///
/// Islands are numbered by their lowest body slot, and a slot depends only
/// on which colliders exist. The order in which rows were found never
/// reaches the numbering.
struct SolverIslands {
    private(set) var count = 0
    /// Island of each body slot this slice, −1 for a body no row can move.
    private(set) var island: [Int32] = []
    private var parent: [Int32] = []
    /// Slots that are in some island, in ascending order once partitioned.
    private(set) var members: [Int32] = []
    private(set) var contacts = IslandList(), joints = IslandList()
    /// Mechanisms, each the joints tied through moving bodies, and coupling rows.
    private(set) var groups = IslandList(), couplings = IslandList()
    /// Each island's bodies, as places in `members`.
    private(set) var bodies = IslandList()
    private var sizes: [Int] = []
    /// The first body a contact report was filed under this slice.
    private var reported: [Int32] = []
    /// The most bodies in any island of the latest partition.
    private(set) var largest = 0

    private mutating func find(_ slot: Int) -> Int {
        var node = slot
        while Int(parent[node]) != node {
            let next = Int(parent[node])
            parent[node] = parent[next]
            node = next
        }
        return node
    }

    /// Make a moving body a member of an island of its own.
    private mutating func admit(_ slot: Int) {
        if island[slot] == -2 { return }
        island[slot] = -2
        parent[slot] = Int32(slot)
        members.append(Int32(slot))
    }

    /// Put two moving bodies in one island. The lower slot leads, so the
    /// leader of an island is its lowest slot however the rows were ordered.
    mutating func join(_ one: Int, _ two: Int) {
        admit(one)
        admit(two)
        let a = find(one), b = find(two)
        if a < b { parent[b] = Int32(a) } else if b < a { parent[a] = Int32(b) }
    }

    mutating func include(_ slot: Int) { admit(slot) }

    /// Group the rows of one slice. A row's body counts when the row can
    /// move it: it has mass, and a body asleep has no rows at all.
    mutating func partition(bodies all: [RigidBody], constraints: [PhysicsConstraint], joints rows: [JointConstraint],
                            mechanism: MechanismState, reports: Int, includeMechanisms: Bool = true) {
        if island.count != all.count {
            island = Array(repeating: -1, count: all.count)
            parent = Array(repeating: 0, count: all.count)
            members.removeAll(keepingCapacity: true)
        }
        for slot in members { island[Int(slot)] = -1 }
        members.removeAll(keepingCapacity: true)
        if reported.count < reports { reported.append(contentsOf: repeatElement(-1, count: reports - reported.count)) }
        for row in constraints {
            let a = row.movesA, b = row.movesB
            if a && b { join(row.i, row.j) } else if a { admit(row.i) } else if b { admit(row.j) }
            // Every row of one report is solved in one island, because the
            // report gathers what its rows did.
            let body = a ? row.i : row.j
            if reported[row.report] < 0 { reported[row.report] = Int32(body) }
            else if Int(reported[row.report]) != body { join(Int(reported[row.report]), body) }
        }
        for row in constraints { reported[row.report] = -1 }
        for row in rows {
            let a = row.massA > 0, b = row.massB > 0
            if a && b { join(row.link.i, row.link.j) } else if a { admit(row.link.i) } else if b { admit(row.link.j) }
        }
        if includeMechanisms && !mechanism.isEmpty { mechanism.tie(&self) }
        // Number the islands by their lowest slot.
        members.sort()
        count = 0
        for slot in members where Int(parent[Int(slot)]) == Int(slot) {
            island[Int(slot)] = Int32(count)
            count += 1
        }
        for slot in members {
            let leader = find(Int(slot))
            island[Int(slot)] = island[leader]
        }
        sizes.removeAll(keepingCapacity: true)
        sizes.append(contentsOf: repeatElement(0, count: count))
        for slot in members { sizes[Int(island[Int(slot)])] += 1 }
        largest = sizes.max() ?? 0
        bodies.removeAll()
        for slot in members { bodies.append(island[Int(slot)]) }
        bodies.close(islands: count)
        contacts.removeAll()
        for row in constraints { contacts.append(island[row.movesA ? row.i : row.j]) }
        contacts.close(islands: count)
        joints.removeAll()
        for row in rows { joints.append(row.massA > 0 ? island[row.link.i] : row.massB > 0 ? island[row.link.j] : -1) }
        joints.close(islands: count)
        groups.removeAll()
        couplings.removeAll()
        if includeMechanisms && !mechanism.isEmpty { mechanism.file(groups: &groups, couplings: &couplings, island: island) }
        groups.close(islands: count)
        couplings.close(islands: count)
    }
}
