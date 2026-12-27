import Foundation
import XCTest
@testable import Meridian

final class DeformableSurfaceTests: XCTestCase {
    private func collider(_ game: Game, _ item: Entity, mass: Int? = nil) throws -> DeformableCollider {
        try game.upsert(item)
        let body = game.rigidBody(try XCTUnwrap(game.worldEntity(item.id)))
        return DeformableCollider(id: item.id, body: body, motion: RigidMotion(), friction: 0, mass: mass, exempt: nil)
    }

    private func plate(_ game: Game) throws -> DeformableCollider {
        game.register(mesh: gridMesh(cells: 1), as: "plate")
        let item = Entity(id: "prop", mesh: "plate", position: D3(0.17, 0, 0.04),
                          scale: V3(0.08, 1, 0.08), body: Body(kind: .kinematic, shape: .mesh))
        let result = try collider(game, item)
        XCTAssertNotNil(result.body.triangleSurface)
        return result
    }

    /// Travel 40 cm in one pass. All corners clear the 8 cm surface.
    /// Only the moving triangle interior can see the obstacle.
    func testThinFastMeshCrossingInsideClothAndSoftFaces() throws {
        for kind in [Deformable.Kind.cloth, .soft] {
            let game = Game(terrain: false)
            let obstacle = try plate(game)
            let settings = Deformable(kind: kind, thickness: 0.005)
            game.register(mesh: gridMesh(cells: 1), as: "quad")
            var item = Entity(id: "sheet", mesh: kind == .cloth ? "quad" : "cube",
                              position: D3(0, kind == .cloth ? 0.2 : 0.7, 0))
            item.deformable = settings
            try game.upsert(item)
            let rig = try XCTUnwrap(game.deformableRig(item, settings))
            let initial = game.deformableState(item.id, rig, settings, at: item)
            func run() -> [D3] {
                var solver = DeformableSolver(rig, settings, state: initial)
                var frame = DeformableFrame()
                frame.colliders = [obstacle]
                _ = solver.beginTick(&frame, steps: 1)
                for i in solver.x.indices { solver.x[i].y -= 0.4 }
                let predicted = solver.x
                solver.collide(&frame, h: Game.timeStep)
                XCTAssertGreaterThan(solver.contacts, 0)
                let shifts = zip(solver.x, predicted).map { $0.0.y - $0.1.y }
                XCTAssertGreaterThan(shifts.max() ?? 0, 0.19)
                XCTAssertTrue(solver.x.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
                return solver.x
            }
            XCTAssertEqual(run(), run())
        }
    }

    func testSweptLinkInteriorAgainstMeshAndConvexPostSkipsTornLinks() throws {
        let game = Game(terrain: false)
        let mesh = try plate(game)
        let post = try collider(game, Entity(id: "post", position: .zero, scale: V3(0.06, 0.08, 0.08), solid: true))
        let path = DeformableRope(points: [D3(-1, 0.3, 0.04), D3(1, 0.3, 0.04)], segments: 1)
        let settings = Deformable(kind: .rope, rope: path)
        let rig = DeformableRig(rope: settings, path: path, scale: V3(repeating: 1))
        for obstacle in [mesh, post] {
            for torn in [false, true] {
                let points = [D3(-1, 0.3, 0.04), D3(1, 0.3, 0.04)]
                let state = DeformableState(points: points, velocities: [.zero, .zero], tornLinks: torn ? [0] : nil)
                var solver = DeformableSolver(rig, settings, state: state)
                var frame = DeformableFrame()
                frame.colliders = [obstacle]
                _ = solver.beginTick(&frame, steps: 1)
                solver.x = points.map { $0 - D3(0, 0.6, 0) }
                solver.collide(&frame, h: Game.timeStep)
                if torn {
                    XCTAssertEqual(solver.contacts, 0)
                    XCTAssertEqual(solver.x[0].y, -0.3, accuracy: 1e-12)
                } else {
                    XCTAssertGreaterThan(solver.contacts, 0)
                    XCTAssertGreaterThan((solver.x[0].y + solver.x[1].y) * 0.5, -0.06)
                }
            }
        }
    }

    func testMovingKinematicSceneryCrossesAStationaryLinkBetweenTicks() throws {
        let game = Game(terrain: false)
        game.register(mesh: gridMesh(cells: 1), as: "movingPlate")
        var prop = Entity(id: "prop", mesh: "movingPlate", position: D3(0, 0.35, 0),
                          scale: V3(0.1, 1, 0.1), body: Body(kind: .kinematic, shape: .mesh))
        prop.velocity = D3(0, 0.7 / Game.timeStep, 0)
        try game.upsert(prop)
        let points = [D3(-1, 0, 0), D3(1, 0, 0)]
        let path = DeformableRope(points: points, segments: 1)
        let settings = Deformable(kind: .rope, substeps: 1, rope: path)
        var line = Entity(id: "line", position: .zero)
        line.deformable = settings
        try game.upsert(line)
        let rig = try XCTUnwrap(game.deformableRig(line, settings))
        let state = game.deformableState(line.id, rig, settings, at: line)
        var frame = game.deformableFrame(line, settings, rig, state)
        XCTAssertEqual(frame.colliders.map(\.id), ["prop"])
        var solver = DeformableSolver(rig, settings, state: state)
        _ = solver.beginTick(&frame, steps: 1)
        solver.collide(&frame, h: Game.timeStep)
        XCTAssertGreaterThan(solver.contacts, 0)
        XCTAssertGreaterThan((solver.x[0].y + solver.x[1].y) * 0.5, 0.30)
    }

    func testDynamicPostReceivesLinkInteriorImpulseAndTorque() throws {
        let game = Game(terrain: false)
        let post = try collider(game, Entity(id: "offset", position: D3(0, 0, -0.1),
                                             scale: V3(0.12, 0.06, 0.5), body: Body(mass: 2, gravity: 0)), mass: 0)
        let points = [D3(-1, 0.12, 0), D3(1, 0.12, 0)]
        let path = DeformableRope(points: points, segments: 1)
        let settings = Deformable(kind: .rope, density: 1, rope: path)
        let rig = DeformableRig(rope: settings, path: path, scale: V3(repeating: 1))
        let state = DeformableState(points: points, velocities: [.zero, .zero])
        var solver = DeformableSolver(rig, settings, state: state)
        var frame = DeformableFrame()
        frame.colliders = [post]
        frame.masses = [DeformableMass(id: post.id, body: post.body, linear: .zero, angular: .zero)]
        _ = solver.beginTick(&frame, steps: 1)
        let dy = 0.1
        for i in points.indices { solver.x[i].y -= dy }
        solver.collide(&frame, h: Game.timeStep)
        XCTAssertEqual(solver.faceStruck.count, 1)
        solver.finishSubstep(&frame, h: Game.timeStep, steps: 1)
        let mass = frame.masses[0]
        XCTAssertLessThan(mass.kick.y, 0)
        XCTAssertGreaterThan(abs(mass.twist.x), 1e-5)
        let change = (solver.v[0].y + solver.v[1].y) + 2 * dy / Game.timeStep
        XCTAssertEqual(change + 2 * mass.kick.y, 0, accuracy: 1e-6)
    }

    /// The end-to-end chord is horizontal and slack. A downward speed at
    /// the right holder still pulls up and left over a narrow box post.
    func testTensionChangesDirectionAndTransfersMomentumToThePost() throws {
        let game = Game(terrain: false)
        let skin = 0.02
        let post = try collider(game, Entity(id: "post", position: .zero, scale: V3(0.04, 1, 0.4),
                                             body: Body(mass: 2, gravity: 0)), mass: 1)
        let tip = D3(1, 0, 0)
        let load = game.rigidBody(Entity(id: "load", position: tip, body: Body(mass: 1, gravity: 0)))
        let path = DeformableRope(points: [D3(-1, 0, 0), tip], segments: 2)
        let settings = Deformable(kind: .rope, thickness: skin, rope: path)
        let rig = DeformableRig(rope: settings, path: path, scale: V3(repeating: 1))
        let points = [D3(-1, 0, 0), D3(0, 0.52, 0), tip]
        let state = DeformableState(points: points, velocities: [.zero, .zero, .zero])
        let solver = DeformableSolver(rig, settings, state: state)
        var frame = DeformableFrame()
        frame.masses = [DeformableMass(id: "load", body: load, linear: D3(0, -1, 0), angular: .zero),
                        DeformableMass(id: "post", body: post.body, linear: .zero, angular: .zero)]
        frame.colliders = [post]
        frame.pins = [(0, points[0])]
        frame.attachments = [DeformableAttachment(particle: 2, mass: 0, arm: .zero)]
        frame.tethers = [DeformableTether(a: .pin(0), b: .attachment(0), length: 2.21)]
        solver.routeTethers(&frame)
        XCTAssertFalse(frame.tethers[0].guides.isEmpty)
        solver.limit(&frame, 0)
        XCTAssertTrue(frame.tethers[0].taut, "the supported path is taut even when the end-to-end chord is short")
        // The initial route is already longer than the tether. Its positional
        // correction is separate from the impulse stopping the downward load.
        let correction = frame.masses.map(\.kick)
        XCTAssertLessThan(correction[0].x, 0)
        XCTAssertLessThan(correction[1].y, 0)
        solver.settle(&frame, starts: [points[0]])
        let pull = frame.masses[0].kick - correction[0], reaction = frame.masses[1].kick - correction[1]
        XCTAssertLessThan(pull.x, -0.01)
        XCTAssertGreaterThan(pull.y, 0.01)
        XCTAssertLessThan(reaction.y, -0.01)
        // The left pin supplies the same vertical component as the right
        // load. The post has twice the mass and carries both components.
        XCTAssertEqual(pull.y, -reaction.y, accuracy: 0.02)
        XCTAssertLessThan(pull.norm, 1.01)
    }

    func testOfflineBudgetAndCacheReplay() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "peg", position: .zero, scale: V3(0.1, 0.1, 0.1), solid: true))
        var cable = Entity(id: "cable", position: D3(-1, 0.1, 0))
        cable.deformable = Deformable(kind: .rope, substeps: 1, rope: DeformableRope(points: [.zero, D3(2, 0, 0)], segments: 1))
        try game.upsert(cable)
        let quality = SimulationQuality(deformableSubsteps: 5, deformableBudget: 100)
        XCTAssertEqual(quality.deformableSteps(1, particles: 20_736), 4)
        XCTAssertEqual(quality.deformableSteps(1, particles: 200_000), 1)
        XCTAssertThrowsError(try SimulationQuality(deformableSubsteps: 0).validate())
        XCTAssertThrowsError(try SimulationQuality(deformableBudget: 6401).validate())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rope-\(UUID().uuidString).mcache")
        defer { try? FileManager.default.removeItem(at: url) }
        let source = SimulationCacheSource()
        let report = try SimulationCache.bake(game, source: source, frames: 8, to: url,
                                              options: SimulationBakeOptions(quality: quality))
        XCTAssertEqual(report.quality, quality)
        let player = try SimulationCachePlayer(url: url, scene: game)
        let actual = try player.seek(7)
        let expected = try game.cacheStart(source)
        expected.simulationQuality = quality
        expected.step(ticks: 7)
        XCTAssertEqual(try actual.save(), try expected.save())
        XCTAssertNil(game.simulationQuality)
        let resumed = try game.fork()
        resumed.step(ticks: 20)
        let restored = Game(terrain: false)
        try restored.load(resumed.save())
        resumed.step(ticks: 40)
        restored.step(ticks: 40)
        XCTAssertEqual(resumed.deformableParticles("cable"), restored.deformableParticles("cable"))
        let reportAfter = try XCTUnwrap(resumed.deformableReport("cable"))
        XCTAssertTrue(reportAfter.peakSpeed.isFinite)
        XCTAssertLessThan(reportAfter.peakSpeed, 10)
    }
}
