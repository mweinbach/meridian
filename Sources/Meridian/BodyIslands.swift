import Foundation

/// Dynamic bodies that touch one another or that a joint or a coupling
/// ties together, with whether they are asleep. An island sleeps and
/// wakes as one. It also counts as asleep while nothing in the scene is
/// left to solve, as when its bodies float where no weight acts on them.
public struct BodyIsland: Codable, Sendable, Equatable {
    /// In ascending order of name.
    public let bodies: [String]
    public let sleeping: Bool
}

extension Game {
    /// The islands as the latest tick left them, in order of each one's
    /// first body. A body that touches nothing that moves is an island of
    /// one. Static and kinematic colliders join nothing: two piles on one
    /// floor are two islands.
    public var bodyIslands: [BodyIsland] {
        let ids = entities.keys.filter { id in
            entities[id].map { $0.body?.kind == .dynamic && Physics.dynamicOwner($0, in: entities) == id } ?? false
        }.sorted()
        var index = [String: Int](minimumCapacity: ids.count)
        for (n, id) in ids.enumerated() { index[id] = n }
        var parent = Array(ids.indices)
        func find(_ start: Int) -> Int {
            var node = start
            while parent[node] != node {
                parent[node] = parent[parent[node]]
                node = parent[node]
            }
            return node
        }
        func join(_ one: String, _ two: String) {
            guard let a = index[one].map(find), let b = index[two].map(find), a != b else { return }
            parent[max(a, b)] = min(a, b)
        }
        for contact in contacts where !contact.trigger { join(contact.participantA, contact.participantB) }
        for contact in physicsRest.contacts where !contact.trigger { join(contact.participantA, contact.participantB) }
        for (a, b) in PhysicsRest.ties(joints, mechanisms, in: entities) { join(a, b) }
        var members = [Int: [String]]()
        for (n, id) in ids.enumerated() { members[find(n), default: []].append(id) }
        return members.keys.sorted().map { leader in
            let bodies = members[leader]!
            return BodyIsland(bodies: bodies, sleeping: physicsSleeping || bodies.allSatisfy { physicsRest.sleeping($0) })
        }
    }

    /// The island that holds a body, or nil when it is not a dynamic body.
    public func bodyIsland(of id: String) -> BodyIsland? {
        guard let owner = entities[id].flatMap({ Physics.dynamicOwner($0, in: entities) }) else { return nil }
        return bodyIslands.first { $0.bodies.contains(owner) }
    }

    /// Thread limit for collider intersections and island solving. With one,
    /// the default, both run on the calling thread. The result is the same
    /// to the last bit for any number. It describes the machine and is not
    /// saved with the scene.
    public var physicsThreads: Int {
        get { physicsWorld.threads }
        set { physicsWorld.threads = max(1, min(64, newValue)) }
    }
}
