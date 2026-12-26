import Foundation
import Meridian

extension Catalog {
    static let bakeMotionCommand = Operation("""
        Run the simulation for a number of ticks in a fork, from the current state, and write what happened as ordinary keys. \
        Rigid bodies become position and rotation tracks; a ragdoll becomes a pose clip on its actor's skeleton, plus the \
        actor's position and rotation tracks if it moved. This game is not stepped. With release (default true) the baked \
        bodies stop simulating and lose their colliders so the keys drive them and the take replays exactly; a released \
        ragdoll is removed and its clip keyed on the actor in the sequence. Cloth, rope and soft bodies are recorded with bakeCache.
        """, required: ["ticks"], [
        "sequence": "sequence for the tracks; its duration grows to fit the take", "loop": "scene loop for the tracks, instead of sequence",
        "at": "sequence or loop tick where the take starts, default 0", "ticks": "ticks to simulate, 1...36000",
        "bodies": "entity ids of dynamic bodies; default every dynamic body that is not a ragdoll bone, or none when ragdoll is given",
        "ragdoll": "actor whose ragdoll becomes a pose clip", "clip": "pose clip name, default <actor>.baked",
        "fit": "keyFit for the transform tracks: bezier (default), linear or tick for one key per tick",
        "tolerance": "poseTolerance for the ragdoll clip's key reduction",
        "release": "true (default) removes baked colliders; false keeps rigid bodies and joints, keys physics.kinematic for the take and returns them to simulation on its final tick"
    ])
}

extension AgentSession {
    func bakeMotion(_ a: Arguments) throws -> BakedMotion {
        let place: TrackPlace
        switch (a.fields["sequence"], a.fields["loop"]) {
        case (.string(let name), nil): place = .sequence(name)
        case (nil, .string(let name)): place = .loop(name, duration: nil)
        default: throw Fault("Give exactly one of sequence or loop")
        }
        var bodies: [String]?
        if a.fields["bodies"] != nil {
            bodies = try a.array("bodies").map { guard case .string(let s) = $0 else { throw Fault("bodies must be strings") }; return s }
        } else if a.fields["ragdoll"] != nil {
            bodies = []
        }
        let fit: KeyFit = try a.fields["fit"].map { try Catalog.decodeGenerator($0, "keyFit", at: "fit") } ?? KeyFit()
        let request = MotionBake(place: place, at: try a.integer("at", default: 0), ticks: try a.integer("ticks", default: 0),
                                 bodies: bodies, ragdoll: try a.optionalString("ragdoll"), clip: try a.optionalString("clip"),
                                 fit: fit, tolerance: try generatorTolerance(a), release: try a.bool("release", default: true))
        do { return try game.bakeMotion(request) } catch let error as RecipeError { throw Fault(error.message) }
    }

    /// A pose tolerance where every field is optional.
    func generatorTolerance(_ a: Arguments) throws -> PoseTolerance {
        guard let value = a.fields["tolerance"] else { return PoseTolerance() }
        let given: GivenTolerance = try Catalog.decodePose(value, "poseTolerance", at: "tolerance")
        let d = PoseTolerance()
        return PoseTolerance(rotation: given.rotation ?? d.rotation, translation: given.translation ?? d.translation,
                             scale: given.scale ?? d.scale, weight: given.weight ?? d.weight)
    }
}

private struct GivenTolerance: Decodable { var rotation, translation, scale, weight: Double? }
