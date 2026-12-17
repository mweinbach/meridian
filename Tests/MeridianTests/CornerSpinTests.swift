import XCTest
@testable import Meridian

/// Two bodies that neither roll, touching at one point: a corner. With
/// `corners` the corner is taken as rounded on the thinner body, as the
/// relief of the pair flattens it, and resists spin as a ball of that size
/// would, within what sliding friction allows.
final class CornerSpinTests: XCTestCase {
    /// The turn that carries `from` onto `to`, both of unit length.
    static func turn(_ from: D3, onto to: D3) -> Quaternion {
        let axis = D3(from.y * to.z - from.z * to.y, from.z * to.x - from.x * to.z, from.x * to.y - from.y * to.x)
        return Quaternion(axis: axis / axis.norm, angle: acos(max(-1, min(1, (from * to).sum()))))
    }

    /// A stone cube balanced on one corner on a stone floor, its long
    /// diagonal upright, spinning about it. Its weight bears on the corner
    /// alone, so the spin falls at the same rate every tick, by the arm the
    /// corner gives times the weight over the cube's moment, m s² / 6.
    /// Without `corners` nothing resists it.
    func testACubeSpinningOnItsCornerSlowsByTheFrictionOfThatCorner() throws {
        let side = 0.5, spin = 3.0, ticks = 60
        let pair = ContactMaterial(.preset(.stone), .preset(.stone))
        let size = side / 2, slope = pair.roughness > 0 ? min(0.25, (pair.roughness / size).squareRoot()) : 0
        let arm = size * min(pair.friction, pair.spin ?? slope * pair.friction * 2 / 3)
        XCTAssertGreaterThan(arm, 0)
        XCTAssertLessThanOrEqual(arm, size * pair.friction)
        let fall = arm * RollingLoadTests.gravity * 6 / (side * side) * Game.timeStep
        for left in [Set<PhysicsChange>(), [.corners]] {
            let game = try RollingLoadTests.stage(without: left)
            var cube = Entity(id: "cube", position: D3(0, side * 3.0.squareRoot() / 2 + 0.001, 0),
                              scale: V3(repeating: Float(side)),
                              body: Body(mass: Float(400 * side * side * side), restitution: 0,
                                         angularVelocity: V3(0, Float(spin), 0), shape: .box))
            cube.rotation = Self.turn(D3(1, 1, 1) / 3.0.squareRoot(), onto: D3(0, -1, 0))
            cube.physicalMaterial = "stone"
            try game.upsert(cube)
            for _ in 0..<ticks { game.step() }
            let now = try XCTUnwrap(game.entities["cube"])
            let turning = D3(try XCTUnwrap(now.body?.angularVelocity))
            XCTAssertEqual(now.position.x, 0, accuracy: 0.001)
            XCTAssertEqual(now.position.z, 0, accuracy: 0.001)
            XCTAssertEqual(turning.x, 0, accuracy: 0.001)
            XCTAssertEqual(turning.z, 0, accuracy: 0.001)
            if left.isEmpty {
                XCTAssertEqual(spin - turning.y, Double(ticks) * fall, accuracy: 0.02 * Double(ticks) * fall)
            } else {
                XCTAssertEqual(turning.y, spin, accuracy: 0.001)
            }
        }
    }

    /// With `shared`, a corner spinning on a flat floor shares one friction
    /// budget between sliding and spin: `(slide / μN)² + (spin / arm N)² ≤ 1`.
    /// When the corner slides fast enough to saturate sliding friction, spin
    /// gets none left; at rest, or without `shared`, it gets the full torque.
    func testACornerSpinningAndSlidingSharesOneFrictionBudget() throws {
        let side = 0.5, spin = 3.0, slideSpeed = 2.0
        let pair = ContactMaterial(.preset(.stone), .preset(.stone))
        let size = side / 2, slope = pair.roughness > 0 ? min(0.25, (pair.roughness / size).squareRoot()) : 0
        let arm = size * min(pair.friction, pair.spin ?? slope * pair.friction * 2 / 3)
        let mass = 400 * side * side * side
        let inertia = mass * side * side / 6
        let fall = arm * mass * RollingLoadTests.gravity / inertia * Game.timeStep
        func spinLoss(speed: Double, without left: Set<PhysicsChange>) throws -> Double {
            let game = try RollingLoadTests.stage(without: left)
            var cube = Entity(id: "cube", position: D3(0, side * 3.0.squareRoot() / 2, 0),
                              scale: V3(repeating: Float(side)),
                              velocity: D3(speed, 0, 0),
                              body: Body(mass: Float(mass), restitution: 0,
                                         angularVelocity: V3(0, Float(spin), 0), shape: .box))
            cube.rotation = Self.turn(D3(1, 1, 1) / 3.0.squareRoot(), onto: D3(0, -1, 0))
            cube.physicalMaterial = "stone"
            try game.upsert(cube)
            // One tick keeps the sliding corner strictly in slip before pitching
            // tilts its lever arm out of the vertical or stops the foot.
            game.step()
            XCTAssertEqual(game.contacts.count, 1)
            let turning = D3(try XCTUnwrap(game.entities["cube"]?.body?.angularVelocity))
            return spin - turning.y
        }
        let resting = try spinLoss(speed: 0, without: [])
        let slidingShared = try spinLoss(speed: slideSpeed, without: [])
        let slidingUnshared = try spinLoss(speed: slideSpeed, without: [.shared])
        XCTAssertEqual(resting, fall, accuracy: 0.02 * fall, "at rest, shared keeps the full spin budget")
        XCTAssertLessThan(abs(slidingShared), 0.02 * fall, "saturated slide leaves no spin friction")
        XCTAssertGreaterThan(slidingUnshared, 0.9 * fall, "without shared, spin keeps its own budget")
    }

    /// `RigidBody.flat(along:)` recognises box and hull faces, and rejects
    /// edges, corners and round bodies.
    func testFlatAlongIdentifiesFacesAndNotCornersOrEdges() throws {
        let box = RigidBody(Entity(id: "box", position: .zero, scale: V3(1, 1, 1),
                                   body: Body(mass: 1, shape: .box)))
        XCTAssertTrue(box.flat(along: D3(0, -1, 0)))
        XCTAssertTrue(box.flat(along: D3(1, 0, 0)))
        XCTAssertFalse(box.flat(along: D3(1, 1, 0) / 2.0.squareRoot()))
        XCTAssertFalse(box.flat(along: D3(1, 1, 1) / 3.0.squareRoot()))

        var tiltedEntity = Entity(id: "tilted", position: .zero, scale: V3(1, 1, 1),
                                  body: Body(mass: 1, shape: .box))
        tiltedEntity.rotation = Quaternion(axis: D3(0, 0, 1), angle: .pi / 4)
        let tilted = RigidBody(tiltedEntity)
        XCTAssertTrue(tilted.flat(along: D3(1, 1, 0) / 2.0.squareRoot()))
        XCTAssertFalse(tilted.flat(along: D3(0, 1, 0)))

        let ball = RigidBody(Entity(id: "ball", position: .zero, scale: V3(1, 1, 1),
                                    body: Body(mass: 1, shape: .sphere)))
        XCTAssertFalse(ball.flat(along: D3(0, -1, 0)))

        let game = Game(terrain: false)
        game.register(mesh: Mesh.cube(), as: "cube")
        try game.upsert(Entity(id: "hull", mesh: "cube", position: .zero, scale: V3(1, 1, 1),
                               body: Body(mass: 1, shape: .hull)))
        game.step()
        let hullBody = try XCTUnwrap(game.physicsWorld.bodies.first { $0.id == "hull" })
        XCTAssertTrue(hullBody.flat(along: D3(0, -1, 0)))
        XCTAssertFalse(hullBody.flat(along: D3(1, 1, 0) / 2.0.squareRoot()))
        XCTAssertFalse(hullBody.flat(along: D3(1, 1, 1) / 3.0.squareRoot()))
    }

    /// A box resting flat on its face on a mesh peak gets no spin resistance
    /// with `meshCorners` on (the single contact sits on the box's flat face).
    /// A box balanced on its corner on a triangle of a mesh resists spin with
    /// `meshCorners` on, and does not without it.
    func testABoxFaceOnAMeshPeakHasNoExtraSpinResistanceAndACornerDoes() throws {
        let side = 0.5, spin = 3.0, ticks = 30
        let pair = ContactMaterial(.preset(.stone), .preset(.stone))
        let size = side / 2, slope = pair.roughness > 0 ? min(0.25, (pair.roughness / size).squareRoot()) : 0
        let arm = size * min(pair.friction, pair.spin ?? slope * pair.friction * 2 / 3)
        let fall = arm * RollingLoadTests.gravity * 6 / (side * side) * Game.timeStep
        let peakMesh = gridMesh(cells: 2) { x, z in -0.5 * (abs(x) + abs(z)) }
        let flatMesh = gridMesh(cells: 2) { _, _ in 0 }

        func runMesh(_ mesh: Mesh, at xz: (Double, Double), onCorner: Bool, without: Set<PhysicsChange>) throws -> Double {
            let game = Game(terrain: false)
            game.physicsWorld.changes = PhysicsChanges(without: without)
            game.register(mesh: mesh, as: "surface")
            var surface = Entity(id: "surface", mesh: "surface", position: .zero, scale: V3(4, 1, 4),
                                 body: Body(kind: .kinematic, shape: .mesh))
            surface.physicalMaterial = "stone"
            try game.upsert(surface)
            let height = onCorner ? side * 3.0.squareRoot() / 2 + 0.001 : side / 2 + 0.001
            var cube = Entity(id: "cube", position: D3(xz.0, height, xz.1),
                              scale: V3(repeating: Float(side)),
                              body: Body(mass: Float(400 * side * side * side), restitution: 0,
                                         angularVelocity: V3(0, Float(spin), 0), shape: .box))
            if onCorner { cube.rotation = Self.turn(D3(1, 1, 1) / 3.0.squareRoot(), onto: D3(0, -1, 0)) }
            cube.physicalMaterial = "stone"
            try game.upsert(cube)
            for _ in 0..<ticks { game.step() }
            XCTAssertEqual(game.physicsWorld.constraints.count, 1)
            return D3(try XCTUnwrap(game.entities["cube"]?.body?.angularVelocity)).y
        }

        // Face resting on a mesh peak: identical with or without meshCorners, no spin slowing.
        let faceWith = try runMesh(peakMesh, at: (0, 0), onCorner: false, without: [])
        let faceWithout = try runMesh(peakMesh, at: (0, 0), onCorner: false, without: [.meshCorners])
        XCTAssertEqual(faceWith, spin, accuracy: 0.001)
        XCTAssertEqual(faceWith, faceWithout, accuracy: 1e-9)

        // Corner resting on a flat mesh triangle: slows with meshCorners, keeps spinning without.
        let cornerWith = try runMesh(flatMesh, at: (0.5, 0.5), onCorner: true, without: [])
        let cornerWithout = try runMesh(flatMesh, at: (0.5, 0.5), onCorner: true, without: [.meshCorners])
        XCTAssertEqual(spin - cornerWith, Double(ticks) * fall, accuracy: 0.05 * Double(ticks) * fall)
        XCTAssertEqual(cornerWithout, spin, accuracy: 0.001)
    }

    /// A landscape run with both `shared` and `meshCorners` on keeps every
    /// body above the ground mesh and comes to rest.
    func testLandscapeWithSharedAndMeshCornersStaysAboveGroundAndSleeps() throws {
        let (game, _) = try PhysicsBenchmark.landscape.build()
        let ids = game.entities.compactMap { $0.value.body?.kind == .dynamic ? $0.key : nil }.sorted()
        var surface: TriangleMesh?
        var restTick: Int?
        var deepestBelow = 0.0
        // Landscape is a chaotic 200-body stone-dish heap whose post-`downslope`
        // median exceeds 600 ticks (665.5 on 487199f, 618.5 without `paired`,
        // 629.0 pooled on k=0..479 with all 21 switches). Even without `paired`
        // (`rolled` + `downslope` + `stacked`), `k = 0` rests at 755 (sphere `b128` rolling downhill into the heap);
        // with all 21 switches on it rests at 677 (sphere `b176` rolling off
        // `b076` onto `b001`/`b102`, monotonically losing 132.6 J).
        for tick in 1...1200 {
            game.step()
            if surface == nil { surface = game.physicsWorld.bodies.compactMap(\.mesh).first }
            if let surface, tick % 20 == 0 {
                for id in ids {
                    let p = try XCTUnwrap(game.entities[id]).position
                    deepestBelow = max(deepestBelow, -UnclaimedContactTests.height(of: p, over: surface))
                }
            }
            if game.physicsSleeping { restTick = tick; break }
        }
        XCTAssertNotNil(restTick, "landscape should sleep within 1200 ticks with shared and meshCorners")
        XCTAssertLessThan(deepestBelow, 0.01, "no body center below the ground mesh")
    }
}
