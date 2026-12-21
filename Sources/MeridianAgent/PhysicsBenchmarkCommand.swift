import Foundation
import Meridian

extension Catalog {
    static let benchmarkCommands: [String: Operation] = [
        "physicsBenchmark": Operation("Measure the rigid-body solver on fixed workloads: a 10-box stack, a 5-level pyramid of 55 boxes, a 20-link rod chain, 200 mixed boxes and spheres penned on terrain (pile), the same pile of boxes, balls, capsules, cylinders and hulls (shapes), the same on a triangle-mesh dish (landscape), 2,500 scattered over a flat mesh among posts (scatter), a 30-plank hinged bridge under six crates (bridge), eight limp jointed figures in a heap (ragdolls), a four-wheeled cart driving on sprung axles (cart), a hundred separate six-box walls (piles), 392 mixed bodies in one pen (mound), 1,600 sleeping crates with one ball rolling through (field), 32 limp figures laid out apart (crowd), fourteen centimetre-thin blades on 400 N·m motors each meeting a thin fixed post, which sleeps once every blade has stopped at its post (mill, hardest at one substep), forty balls, capsules and cylinders rolling and spinning to rest on cloths with rolling and spin coefficients (rollers), 36 thin plates, blades, slabs and chain links that springs from soft to far too stiff push at thin walls, posts, floors and rails, which sleeps once each lies against what stopped it (sprung) and 28 balls and drums of stone, wood, metal and rubber rolling to rest on a rubber mat, light and heavy, with two boards carried on balls (loaded). Reports rest tick, residual penetration, drift (the largest joint error for the jointed scenes) and energy in SI units, solver work per slice, islands per slice and the largest island, bodies awake per tick and asleep at the end, and wall milliseconds per solved tick. Everything but the time is identical on every run and for any number of threads. Does not touch the open scene.", [
            "scene": PhysicsBenchmark.allCases.map(\.rawValue).joined(separator: " | ") + ". Default runs all",
            "ticks": "ticks per scene, default \(PhysicsBenchmark.defaultTicks)",
            "start": "warm (default) resumes kept contact and joint loads | cold solves every slice from zero | both",
            "broadphase": "automatic (default) sweeps one axis and turns to the bounds tree when too many boxes overlap along it | sweep | tree. Same pairs, same result; only the time differs",
            "islands": "split (default) solves each island by itself and stops iterating it when it has settled | together iterates every island until the last has settled | before is the solver as it was before islands: together, bodies left where each slice carried them, jointed bodies never asleep. Comparisons only",
            "threads": "1...64 threads that may solve islands at once, default 1. Same result for any number; only the time differs",
            "sweeps": "turning (default) follows a body that turns fast enough to carry a point through the thinnest thing it meets | travel sweeps every pair by how its centres travel, as before sweeps followed rotation: every checksum from before then stands. Comparisons only",
            "limbs": "box (default) keeps the box arms and legs the figures of ragdolls and crowd were first measured with, so their checksums stand | capsule gives them capsule limbs, as the ragdoll preset now fits them. Only those two scenes take it",
            "without": "corrections to leave out, by name and separated by commas, or all: " + PhysicsChange.allCases.map(\.rawValue).joined(separator: " | ") + ". drives bounds how far the position pass may turn a body a motor drives; depths keeps every point of a contact patch no deeper than its pair; spin is friction about the contact normal, the hold against starting to roll and the rolling and spin coefficients of materials; squeezed lets a body held between two others sleep; stops has a joint's locks answer its stops, motors and friction at once; stalls gives a turning pair that closes where it already touches one slice of no length in a substep and then leaves it to its rows; parted takes away the millimetre by which depths still let a point be deeper than its pair, so that the position pass cannot part a pair that touches; springs stops a body that a spring, a soft stop, an unbounded motor or a gear pushes at what it touches, as drives does one on a motor; rollingLoad resists rolling by the travel of the point of contact, so not a turn that makes none, and sizes the patch by the load it bears as well as by relief; held holds a point that travels slower than one substep of its loads would carry it against starting to roll about the loads' axis, not about the travel it has left; claimed keeps a contact on a ridge or a peak of a triangle mesh that no triangle around it rises above, where a ball fell through the ground; corners gives a point where two bodies that do not roll touch alone friction against spin, as a corner rounded by the relief of the pair, except against a triangle mesh but by meshCorners; wedged lets a body sleep whose contacts together lift half its weight, friction included; shared gives a corner only the friction against spin that its sliding friction leaves of one budget; meshCorners applies corners against a triangle mesh where the other body meets it with a corner or an edge rather than a face; carried keeps a contact's solved load on a sustained slice when it was already touching at the start of the slice (under each body's own inward normal drive), closes below 0.5 m/s, and still leaves closing speed past slop / timeStep (or past slop / duration on a flat face patch with a centroid row) after the velocity solve, excluding contested islands where IslandSolver.settle ran; slack ignores zero-maxForce springs (such as a limp ragdoll's slack drive) in IslandSolver.hold and PhysicsRest.settle so they are not treated as active springs; rolled measures a sphere, capsule or cylinder's turning speed in PhysicsRest.settle from its exact furthest surface speed about the angular-velocity axis instead of its bounding-box half-diagonal; downslope refuses to sleep a free body on a sloped contact whose post-atRest velocity changes strictly downhill for at least six consecutive quiet ticks, preventing bodies from freezing at a shallow turnaround apex when the slope exceeds what rolling resistance or friction can hold; stacked gives a hovering row (depth < 0) on an already-touching, slow-closing flat face patch from ContactPatch.general (a.shape != nil || b.shape != nil) or on a coarse-slice primitive box-box flat face patch (drive * drive > 0.005) the speculative velocity target depth / duration instead of 0 so hovering corners and the centroid row cannot catch a tilting face in mid-air and pry the touching corner off, and keeps a primitive box-box pair's prior cached meanSupport reference face in ContactPatch.faceContacts while its axis stays within 0.01 cosine of the SAT normal and the clipped patch still holds at least three corners plus its centroid row; paired projects speculative rigid joint stops (gap >= 0) in the position pass so a contact shift cannot roll a resting limb past its stop on alternate substeps, and keeps a min(0.0001 m, 0.5 * margin) persistence skin in BoxTest.overlaps and ContactPatch.general for awake dynamic-dynamic box-box and non-mesh convex pairs that already hold a kept contact load so transient position-pass separation does not drop their warm-start load; islandTOI partitions awake dynamic bodies into deterministic connected TOI groups when a substep splits so only fast groups sub-step up to 16 times while calm separated groups advance once across the substep. With all left out every checksum from before them stands. Comparisons only",
            "joints": "block (default) solves each mechanism's locked rows together over an inertia floor | rows solves six-axis joints one row at a time, the baseline",
            "substeps": "1...16, default from the open scene",
            "velocityIterations": "1...64, default from the open scene",
            "positionIterations": "1...48, default from the open scene"
        ]),
        "physicsIslands": Operation("List the islands of dynamic bodies as the latest tick left them. Bodies share an island when they touch or when a joint or a coupling ties them; the ground, walls and driven colliders join nothing, so two piles on one floor are two islands. An island is solved by itself, sleeps when every body in it has been still for the settling interval, and wakes as one. Returns count, awake, sleeping, largest and islands [{bodies, sleeping}] in order of each one's first body. Read a single body's own state with bodyReport.", [
            "name": "return only the island that holds this dynamic body or attached collider"
        ]),
        "physicsThreads": Operation("Read or set how many threads may solve islands at once. One, the default, solves them in order on the calling thread. The result of a step is the same to the last bit for any number, so this changes time and nothing else, and it is not saved with the scene. More than one is used only when a slice holds enough rows outside its largest island to repay waking the threads. Returns threads and the processors available.", [
            "threads": "1...64. Omit to read"
        ])
    ]
}

struct PhysicsIslandsReport: Encodable {
    let count, awake, sleeping, largest: Int
    let islands: [BodyIsland]
}

struct PhysicsBenchmarkReport: Encodable {
    let substeps, velocityIterations, positionIterations: Int
    var threads = 1
    /// Present only when the figures were given capsule limbs.
    var limbs: String?
    /// Present only when turning was not followed.
    var sweeps: String?
    /// The corrections left out, present only when some were.
    var without: [String]?
    var warm, cold: [PhysicsBenchmark.Result]?
}

extension AgentSession {
    /// The solver's own operations: its benchmark, its islands and its threads.
    func solverCommand(_ op: String, _ a: Arguments) throws -> any Encodable {
        // The benchmark builds its own scenes; the other two read the open one.
        if op != "physicsBenchmark", let pendingProject { try openProject(pendingProject.path) }
        switch op {
        case "physicsIslands":
            var islands = game.bodyIslands
            if let name = try a.optionalString("name") {
                guard let island = game.bodyIsland(of: name) else { throw Fault("\(name) is not a dynamic body") }
                islands = [island]
            }
            let asleep = islands.filter(\.sleeping).count
            return PhysicsIslandsReport(count: islands.count, awake: islands.count - asleep, sleeping: asleep,
                                        largest: islands.map(\.bodies.count).max() ?? 0, islands: islands)
        case "physicsThreads":
            if a.fields["threads"] != nil {
                let threads = try a.integer("threads", default: 1)
                guard (1...64).contains(threads) else { throw Fault("Use 1...64 threads") }
                game.physicsThreads = threads
            }
            return ["threads": game.physicsThreads, "processors": ProcessInfo.processInfo.activeProcessorCount]
        default: return try physicsBenchmark(a)
        }
    }

    func physicsBenchmark(_ a: Arguments) throws -> any Encodable {
        var physics = game.physics
        physics.substeps = try a.integer("substeps", default: physics.substeps)
        physics.velocityIterations = try a.integer("velocityIterations", default: physics.velocityIterations)
        physics.positionIterations = try a.integer("positionIterations", default: physics.positionIterations)
        guard physics.isValid else { throw Fault("Use 1...16 substeps, 1...64 velocity and 1...48 position iterations") }
        let ticks = try a.integer("ticks", default: PhysicsBenchmark.defaultTicks)
        guard PhysicsBenchmark.ticks.contains(ticks) else { throw Fault("Use 1...3600 ticks") }
        let scenes: [PhysicsBenchmark]
        if let name = try a.optionalString("scene") {
            guard let scene = PhysicsBenchmark(rawValue: name) else {
                throw Fault("scene must be one of " + PhysicsBenchmark.allCases.map(\.rawValue).joined(separator: ", "))
            }
            scenes = [scene]
        } else { scenes = PhysicsBenchmark.allCases }
        let start = try a.optionalString("start") ?? "warm"
        guard ["warm", "cold", "both"].contains(start) else { throw Fault("start must be warm, cold or both") }
        let joints = try a.optionalString("joints") ?? "block"
        guard ["block", "rows"].contains(joints) else { throw Fault("joints must be block or rows") }
        let direct = joints == "block"
        var report = PhysicsBenchmarkReport(substeps: physics.substeps, velocityIterations: physics.velocityIterations,
                                            positionIterations: physics.positionIterations)
        guard let pairs = try PhysicsBenchmark.PairSearch(rawValue: a.optionalString("broadphase") ?? "automatic") else {
            throw Fault("broadphase must be automatic, sweep or tree")
        }
        let islands = try a.optionalString("islands") ?? "split"
        guard ["split", "together", "before"].contains(islands) else { throw Fault("islands must be split, together or before") }
        let threads = try a.integer("threads", default: 1)
        guard (1...64).contains(threads) else { throw Fault("Use 1...64 threads") }
        report.threads = threads
        let limbs = try a.optionalString("limbs") ?? "box"
        guard ["box", "capsule"].contains(limbs) else { throw Fault("limbs must be box or capsule") }
        if limbs == "capsule" {
            guard scenes.contains(where: { $0 == .ragdolls || $0 == .crowd }) else { throw Fault("limbs applies to the ragdolls and crowd scenes") }
            report.limbs = limbs
        }
        let sweeps = try a.optionalString("sweeps") ?? "turning"
        guard ["turning", "travel"].contains(sweeps) else { throw Fault("sweeps must be turning or travel") }
        if sweeps == "travel" { report.sweeps = sweeps }
        var without = Set<PhysicsChange>()
        for name in (try a.optionalString("without") ?? "").split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if name == "all" { without = Set(PhysicsChange.allCases) } else if let change = PhysicsChange(rawValue: name) { without.insert(change) }
            else { throw Fault("without takes all or any of " + PhysicsChange.allCases.map(\.rawValue).joined(separator: ", ")) }
        }
        if !without.isEmpty { report.without = without.map(\.rawValue).sorted() }
        func run(_ scene: PhysicsBenchmark, warm: Bool) throws -> PhysicsBenchmark.Result {
            try scene.run(physics: physics, ticks: ticks, warm: warm, pairs: pairs, direct: direct,
                          together: islands == "together", before: islands == "before", threads: threads,
                          capsuleLimbs: limbs == "capsule", turning: sweeps == "turning", without: without)
        }
        if start != "cold" { report.warm = try scenes.map { try run($0, warm: true) } }
        if start != "warm" { report.cold = try scenes.map { try run($0, warm: false) } }
        return report
    }
}
