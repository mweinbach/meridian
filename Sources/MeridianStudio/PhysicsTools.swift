#if os(macOS)
import Meridian

/// What the viewport shows of the physics setup: the collider overlay and the
/// joint whose handles are drawn. A view setting only, never saved with the
/// scene and never seen by the simulation.
struct PhysicsTools: Equatable {
    /// Draw the collision shape of the selected bodies as wireframe.
    var showColliders = false
    /// The six-axis joint whose anchor, axis and limits the viewport draws.
    var joint: String?
    /// The cloth, rope or soft body whose particles are being picked for
    /// pins. Clicks in the viewport pick its particles instead of objects.
    var pinning: String?
    /// Picked particles of the deformable in pin mode.
    var picked = Set<Int>()
    /// Shared caches. A reference, so filling them does not publish a change.
    let memory = PhysicsMemory()

    static func == (a: PhysicsTools, b: PhysicsTools) -> Bool {
        a.showColliders == b.showColliders && a.joint == b.joint && a.pinning == b.pinning && a.picked == b.picked
            && a.memory === b.memory
    }
}

/// Built wireframes, and the joints the scene had before Play, which is how
/// the joint panel knows that one missing while playing has broken.
final class PhysicsMemory {
    var wires = ColliderWireCache()
    private(set) var authored: [String: Joint] = [:]
    /// Tick at which each joint broke during this Play, from the step reports.
    private(set) var broken: [String: Int] = [:]

    /// Called once a frame. Outside Play it remembers the authored joints;
    /// during Play it collects what the last step broke.
    func observe(_ game: Game, playing: Bool) {
        guard playing else {
            if !broken.isEmpty { broken = [:] }
            if authored != game.bodyJoints { authored = game.bodyJoints }
            return
        }
        for name in game.brokenJoints where broken[name] == nil && game.bodyJoints[name] == nil { broken[name] = game.tick }
    }

    /// Joints of the entity that were in the scene before Play and are gone now.
    func brokenJoints(of id: String, in game: Game, playing: Bool) -> [String] {
        guard playing else { return [] }
        let gone = authored.filter { ($0.value.a == id || $0.value.b == id) && game.bodyJoints[$0.key] == nil }.keys
        return Set(gone).union(broken.keys.filter { name in authored[name].map { $0.a == id || $0.b == id } ?? false }).sorted()
    }
}
#endif
