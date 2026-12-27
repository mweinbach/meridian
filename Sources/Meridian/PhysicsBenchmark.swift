import Foundation
import Dispatch

/// Fixed rigid-body workloads for measuring the solver. Every scene is built
/// from integers and a fixed seed, so two runs with the same settings agree
/// to the last bit on every platform. Only the wall time differs.
public enum PhysicsBenchmark: String, CaseIterable, Codable, Sendable {
    /// Ten unit boxes dropped two centimetres onto one another.
    case stack
    /// A square pyramid of 55 boxes, five levels high, each box on four.
    case pyramid
    /// Twenty one-kilogram links on rigid rods, released from horizontal.
    case chain
    /// Two hundred mixed boxes and spheres dropped onto generated terrain
    /// inside a walled pen nine metres square.
    case pile
    /// The pile again with two hundred boxes, balls, capsules, cylinders
    /// and eight-cornered hulls in equal shares.
    case shapes
    /// The same two hundred bodies and pen on a dish of 4,608 uneven
    /// triangles, 24 m across, in place of the terrain.
    case landscape
    /// 2,500 of them spread three metres apart over a flat sheet of 20,000
    /// triangles among 625 fixed posts: a load on the broad phase.
    case scatter
    /// Thirty hinged planks hung between two posts under six heavy crates.
    case bridge
    /// Eight limp eleven-body figures on cone-twist and hinge joints, heaped on a floor.
    case ragdolls
    /// A sprung four-wheeled cart driven across generated terrain.
    case cart
    /// A hundred separate walls of six boxes on one floor: a hundred islands.
    case piles
    /// 392 mixed bodies heaped in one pen on a flat floor: one island.
    case mound
    /// 1,600 crates asleep on a floor and one heavy ball rolling through them.
    case field
    /// Thirty-two of the limp figures laid out apart, each coming to rest alone.
    case crowd
    /// Fourteen thin blades on motors, each meeting a thin fixed post.
    case mill
    /// Forty balls, capsules and cylinders rolling and spinning to rest on
    /// two cloths with rolling and spin coefficients, and on two ramps.
    case rollers
    /// Thirty-six thin plates, blades, slabs and chain links that springs
    /// from soft to far too stiff push at thin walls, posts, floors and rails.
    case sprung
    /// Twenty-eight balls and drums of four materials rolling to rest on a
    /// rubber mat, light and heavy, and two boards carried on balls.
    case loaded

    public struct Result: Codable, Sendable, Equatable {
        public var scene: PhysicsBenchmark
        public var bodies, ticks: Int
        /// First tick at which nothing was left to solve. Nil if never.
        public var restTick: Int?
        public var awakeTicks: Int
        /// Deepest overlap the narrow phase found in the last five solved
        /// ticks, in metres. It includes one slice of free fall.
        public var penetration: Double
        /// Stack and pyramid: largest distance of a box from where it should
        /// rest. Chain: largest rod length error at any tick. Bridge, ragdolls
        /// and cart: largest error of any six-axis joint at any tick. Every
        /// other scene: largest distance any body moved in the final second. Metres.
        public var drift: Double
        /// Joules of motion left at the end, and the change in kinetic plus
        /// gravitational energy since the start.
        public var kineticEnergy, energyChange: Double
        /// Bodies still faster than a centimetre per second at the end.
        public var moving: Int
        /// Means per solved slice.
        public var rows, velocityIterations, positionIterations: Double
        public var slices: Int
        /// Fraction of solver rows that began from a kept load.
        public var resumed: Double
        /// Islands per solved slice, the most bodies any island held, the
        /// bodies awake per tick over the whole run, and those asleep at the end.
        public var islands: Double
        public var largestIsland: Int
        public var awakeBodies: Double
        public var sleeping: Int
        /// FNV-1a over every final position, for comparing runs and platforms.
        public var checksum: String
        /// Wall time of a whole `Game.step` over the ticks that solved
        /// contacts. Nil when not timed. Not part of equality.
        public var millisecondsPerTick: Double?

        public static func == (a: Result, b: Result) -> Bool {
            var a = a, b = b
            a.millisecondsPerTick = nil
            b.millisecondsPerTick = nil
            return a.fields == b.fields
        }

        private var fields: [Double] {
            [Double(bodies), Double(ticks), Double(restTick ?? -1), Double(awakeTicks), Double(moving), penetration, drift,
             kineticEnergy, energyChange, rows, velocityIterations, positionIterations, Double(slices), resumed,
             islands, Double(largestIsland), awakeBodies, Double(sleeping),
             Double(UInt64(checksum, radix: 16) ?? 0)]
        }
    }

    /// The broad phase: a sweep along one axis that hands over to the bounds
    /// tree when too many boxes overlap along it, or one of the two alone.
    public enum PairSearch: String, CaseIterable, Sendable { case automatic, sweep, tree }

    public static let defaultTicks = 600
    public static let ticks = 1...3600

    /// SplitMix64 of an index. A fixed table would not survive adding a body.
    static func unit(_ index: Int, _ salt: UInt64) -> Double {
        var z = UInt64(index) &* 0x9e37_79b9_7f4a_7c15 &+ salt
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }

    /// The scene and, where one exists, the pose each body should come to.
    /// `capsuleLimbs` gives the figures of `ragdolls` and `crowd` capsule
    /// arms and legs in place of the boxes their checksums were taken with.
    public func build(capsuleLimbs: Bool = false) throws -> (game: Game, rest: [String: D3]) {
        let game = Game(seed: 7, terrain: self == .pile || self == .shapes || self == .cart)
        var rest = [String: D3]()
        func name(_ n: Int) -> String { n < 10 ? "b00\(n)" : n < 100 ? "b0\(n)" : "b\(n)" }
        if self == .stack || self == .pyramid {
            try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(40, 1, 40), solid: true))
        }
        switch self {
        case .stack:
            for i in 0..<10 {
                let y = Double(i) + 0.5
                try game.upsert(Entity(id: name(i), position: D3(0, y + 0.02 * Double(i + 1), 0), body: Body(restitution: 0)))
                rest[name(i)] = D3(0, y, 0)
            }
        case .pyramid:
            var n = 0
            for level in 0..<5 {
                let side = 5 - level, y = Double(level) + 0.5
                for i in 0..<side {
                    for k in 0..<side {
                        // A millimetre of clearance keeps neighbours from
                        // starting in contact through rounding alone.
                        let p = D3((Double(i) - Double(side - 1) * 0.5) * 1.001, y, (Double(k) - Double(side - 1) * 0.5) * 1.001)
                        try game.upsert(Entity(id: name(n), position: p + D3(0, 0.01 * Double(level + 1), 0),
                                               body: Body(restitution: 0)))
                        rest[name(n)] = p
                        n += 1
                    }
                }
            }
        case .chain:
            for i in 0..<20 {
                try game.upsert(Entity(id: name(i), position: D3(0.5 * Double(i + 1), 12, 0), scale: V3(repeating: 0.2),
                                       body: Body()))
                let joint = i == 0 ? DistanceJoint(a: name(0), anchorB: D3(0, 12, 0), length: 0.5)
                                   : DistanceJoint(a: name(i), b: name(i - 1), length: 0.5)
                try game.setJoint(joint, named: "rod" + name(i))
            }
        case .pile, .shapes:
            if self == .shapes { game.register(mesh: Self.gem, as: "gem") }
            var top = -Double.infinity
            for i in 0..<5 {
                for k in 0..<5 {
                    top = max(top, game.groundHeight(x: Double(i - 2) * 1.4, z: Double(k - 2) * 1.4) ?? 0)
                }
            }
            // Without walls one sphere that rolls off downhill decides the
            // result, and the run measures the hill instead of the pile.
            for (n, side) in [D3(1, 0, 0), D3(-1, 0, 0), D3(0, 0, 1), D3(0, 0, -1)].enumerated() {
                try game.upsert(Entity(id: "wall\(n)", position: D3(side.x * 5, top + 4, side.z * 5),
                                       scale: side.x != 0 ? V3(1, 24, 11) : V3(11, 24, 1), solid: true))
            }
            for n in 0..<200 {
                let p = D3(Double(n % 5 - 2) * 1.4 + 0.2 * (Self.unit(n, 1) - 0.5), top + 1.5 + Double(n / 25) * 1.4,
                           Double(n / 5 % 5 - 2) * 1.4 + 0.2 * (Self.unit(n, 2) - 0.5))
                guard self == .pile else {
                    try game.upsert(Self.mixed(n, named: name(n), at: p))
                    continue
                }
                let sphere = Self.unit(n, 3) < 0.5
                let size = sphere ? V3(repeating: Float(0.6 + 0.4 * Self.unit(n, 4)))
                                  : V3(Float(0.6 + 0.4 * Self.unit(n, 4)), Float(0.6 + 0.4 * Self.unit(n, 5)),
                                       Float(0.6 + 0.4 * Self.unit(n, 6)))
                let body = Body(mass: 0, restitution: 0.1, shape: sphere ? .sphere : .box)
                var entity = Entity(id: name(n), mesh: sphere ? "sphere" : "cube", position: p, scale: size, body: body)
                entity.body?.mass = Float(400 * body.volume(scale: size))
                try game.upsert(entity)
            }
        case .landscape, .scatter: try buildShapes(game, name: name)
        case .bridge, .ragdolls, .cart: try buildJoints(game, capsules: capsuleLimbs)
        case .piles, .mound, .field, .crowd: try buildIslands(game, capsules: capsuleLimbs)
        case .mill, .rollers: try buildTurning(game)
        case .sprung: try buildSprung(game)
        case .loaded: try buildLoaded(game)
        }
        return (game, rest)
    }

    /// Step the scene and measure it. `warm` false solves every slice from
    /// zero, which is how the solver worked before it kept its loads.
    /// `pairs` chooses how overlapping colliders are found. Every way finds
    /// the same pairs in the same order, so only the time differs.
    /// `direct` false solves six-axis joints one row at a time, without the
    /// block solve or the inertia floor: the baseline they are measured against.
    /// `together` iterates every island until the last has settled, as the
    /// solver did before it divided a scene into islands. `before` also
    /// leaves every body where the slice carried it and keeps jointed
    /// bodies awake: the solver as it was, to the last bit. `threads` limits
    /// collider intersections and then island solving. The result is the same for any number.
    /// `turning` false sweeps by how the centres travel alone, as `before` does.
    /// `without` leaves out corrections made since, one by one.
    public func run(physics: WorldPhysics = WorldPhysics(), ticks: Int = defaultTicks, warm: Bool = true,
                    timed: Bool = true, pairs: PairSearch = .automatic, direct: Bool = true,
                    together: Bool = false, before: Bool = false, threads: Int = 1,
                    capsuleLimbs: Bool = false, turning: Bool = true,
                    without: Set<PhysicsChange> = []) throws -> Result {
        guard physics.isValid else { throw SceneError.invalidSnapshot(reason: "The benchmark's physics settings are out of range") }
        guard Self.ticks.contains(ticks) else { throw SceneError.invalidSnapshot(reason: "The benchmark runs \(Self.ticks) ticks; \(ticks) is outside that") }
        let (game, rest) = try build(capsuleLimbs: capsuleLimbs)
        game.physics = physics
        game.physicsWorld.warmStarts = warm
        if pairs != .automatic { game.physicsWorld.sweepLimit = pairs == .sweep ? .max : 0 }
        game.physicsWorld.inStep = together || before
        game.physicsWorld.holds = !before
        game.physicsWorld.jointsRest = !before
        game.physicsWorld.followsTurning = turning && !before
        game.physicsWorld.changes = PhysicsChanges(without: before ? Set(PhysicsChange.allCases) : without)
        game.physicsWorld.threads = max(1, threads)
        game.physicsWorld.mechanism.direct = direct
        game.physicsWorld.mechanism.stiffness.enabled = direct
        let ids = game.entities.keys.filter { game.entities[$0]?.body?.kind == .dynamic }.sorted()
        let rods = game.joints.keys.sorted().map { game.joints[$0]! }
        func energy() -> (kinetic: Double, total: Double) {
            ids.reduce(into: (0.0, 0.0)) { sum, id in
                guard let report = game.bodyReport(id) else { return }
                sum.0 += report.kineticEnergy
                sum.1 += report.kineticEnergy + report.potentialEnergy
            }
        }
        let start = energy().total
        var result = Result(scene: self, bodies: ids.count, ticks: ticks, restTick: nil, awakeTicks: 0, penetration: 0,
                            drift: 0, kineticEnergy: 0, energyChange: 0, moving: 0, rows: 0, velocityIterations: 0,
                            positionIterations: 0, slices: 0, resumed: 0, islands: 0, largestIsland: 0, awakeBodies: 0,
                            sleeping: 0, checksum: "", millisecondsPerTick: nil)
        var depths = [Double](), rows = 0, resumed = 0, velocity = 0, position = 0, nanoseconds: UInt64 = 0
        var islands = 0, awakeBodies = 0
        var earlier = [String: D3]()
        for tick in 0..<ticks {
            if tick == max(0, ticks - 60) { for id in ids { earlier[id] = game.entities[id]!.position } }
            let awake = !game.physicsSleeping
            let began = timed ? DispatchTime.now().uptimeNanoseconds : 0
            game.step()
            if timed && awake { nanoseconds += DispatchTime.now().uptimeNanoseconds - began }
            for rod in rods {
                guard let a = game.entities[rod.a]?.position else { continue }
                let b = rod.b.flatMap { game.entities[$0]?.position } ?? .zero
                result.drift = max(result.drift, abs((a + rod.anchorA - b - rod.anchorB).norm - rod.length))
            }
            if jointed { result.drift = max(result.drift, game.jointError.linear) }
            if !game.physicsSleeping { awakeBodies += ids.count - game.sleepingBodyCount }
            guard awake else { continue }
            if game.physicsSleeping, result.restTick == nil { result.restTick = tick + 1 }
            let work = game.physicsWorld.work
            guard work.slices > 0 else { continue }
            result.awakeTicks += 1
            result.slices += work.slices
            rows += work.rows
            resumed += work.resumed
            velocity += work.velocityIterations
            position += work.positionIterations
            islands += work.islands
            result.largestIsland = max(result.largestIsland, work.largestIsland)
            depths.append(work.depth)
        }
        let slices = Double(max(1, result.slices))
        result.rows = Double(rows) / slices
        result.velocityIterations = Double(velocity) / slices
        result.positionIterations = Double(position) / slices
        result.resumed = Double(resumed) / Double(max(1, rows))
        result.islands = Double(islands) / slices
        result.awakeBodies = Double(awakeBodies) / Double(ticks)
        result.sleeping = game.physicsSleeping ? ids.count : game.sleepingBodyCount
        result.penetration = depths.suffix(5).max() ?? 0
        let end = energy()
        result.kineticEnergy = end.kinetic
        result.energyChange = end.total - start
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for id in ids {
            let p = game.entities[id]!.position
            if game.entities[id]!.velocity.norm > 0.01 { result.moving += 1 }
            if let ideal = rest[id] { result.drift = max(result.drift, (p - ideal).norm) }
            else if rods.isEmpty, !jointed, let before = earlier[id] { result.drift = max(result.drift, (p - before).norm) }
            for value in [p.x, p.y, p.z] {
                for shift in stride(from: 0, to: 64, by: 8) {
                    hash = (hash ^ (value.bitPattern >> UInt64(shift) & 0xff)) &* 0x100_0000_01b3
                }
            }
        }
        result.checksum = String(hash, radix: 16)
        if timed, result.awakeTicks > 0 { result.millisecondsPerTick = Double(nanoseconds) / 1e6 / Double(result.awakeTicks) }
        return result
    }
}
