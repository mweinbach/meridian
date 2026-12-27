import Foundation
import XCTest
@testable import Meridian

final class DeformableSweepTests: XCTestCase {
    /// The sphere travels an entire metre in one 60 Hz tick. It fits in one
    /// triangle, and at both tick boundaries clears even the plane by 40 cm.
    func testLightBodyCannotExitTheOtherSideOfAPinnedFaceAfterReload() throws {
        let game = try deformableStage(floor: false)
        let pins = [DeformablePin(vertices: [0, 1, 2, 3])]
        let settings = Deformable(kind: .cloth, gravity: 0, substeps: 1, pins: pins)
        let sheet = try addCloth(game, cells: 1, at: .zero, settings)
        let initial = try XCTUnwrap(game.deformableParticles("cloth"))
        var ball = Entity(id: "bead", position: D3(0.35, 0.5, 0.27), scale: V3(repeating: 0.08),
                          body: Body(mass: 0.01, friction: 0, gravity: 0, shape: .sphere))
        ball.velocity = D3(0, -1 / Game.timeStep, 0)
        try game.upsert(ball)
        let checkpoint = try game.save()
        let loaded = try deformableStage(floor: false)
        loaded.register(mesh: gridMesh(cells: 1), as: sheet.mesh)
        try loaded.load(checkpoint)
        for run in [game, loaded] {
            run.step()
            let after = try XCTUnwrap(run.entities["bead"])
            XCTAssertGreaterThan(after.position.y, 0.039)
            XCTAssertGreaterThan(after.velocity.y, -0.01)
            XCTAssertEqual(try XCTUnwrap(run.deformableParticles("cloth")), initial)
            let work = try XCTUnwrap(run.deformableContactWork("cloth"))
            XCTAssertGreaterThan(work.hits, 0)
            XCTAssertEqual(work.exhaustedSweeps, 0)
        }
        XCTAssertEqual(try loaded.save(), try game.save())
        let resumed = try deformableStage(floor: false)
        resumed.register(mesh: gridMesh(cells: 1), as: sheet.mesh)
        try resumed.load(game.save())
        game.step(ticks: 4)
        resumed.step(ticks: 4)
        XCTAssertEqual(try resumed.save(), try game.save())
    }

    func testThinKinematicBoxHitsASoftBodyBetweenParticles() throws {
        let game = Game(terrain: false)
        let settings = Deformable(kind: .soft, substeps: 1)
        var block = Entity(id: "block", mesh: "cube", position: .zero)
        block.deformable = settings
        try game.upsert(block)
        let rig = try XCTUnwrap(game.deformableRig(block, settings))
        let state = game.deformableState(block.id, rig, settings, at: block)
        let tool = Entity(id: "tab", position: D3(0.15, 0.1, 0.08), scale: V3(0.09, 0.02, 0.09),
                          body: Body(kind: .kinematic))
        try game.upsert(tool)
        let body = game.rigidBody(try XCTUnwrap(game.worldEntity(tool.id)))
        var motion = RigidMotion()
        motion.linear = D3(0, -0.8 / Game.timeStep, 0)
        var solver = DeformableSolver(rig, settings, state: state)
        var frame = DeformableFrame()
        frame.colliders = [DeformableCollider(id: tool.id, body: body, motion: motion, friction: 0,
                                              mass: nil, exempt: nil)]
        _ = solver.beginTick(&frame, steps: 1)
        solver.collide(&frame, h: Game.timeStep)
        XCTAssertGreaterThan(solver.contactWork.hits, 0)
        let shifts = zip(state.points, solver.x).map { $0.0.y - $0.1.y }
        XCTAssertGreaterThan(shifts.max() ?? 0, 0.35)
        for i in solver.x.indices where state.points[i].y < 0 {
            XCTAssertEqual(solver.x[i], state.points[i])
        }
    }

    /// Reaction on a free sheet uses the same witness as the rigid impulse.
    /// A shot near the centre of a face misses the complete particle pass.
    func testInteriorImpactExchangesEqualAndOppositeMomentum() throws {
        let game = Game(terrain: false)
        let settings = Deformable(kind: .cloth, density: 2, damping: 0, friction: 0, substeps: 1)
        let rig = try DeformableRig(settings, mesh: gridMesh(cells: 1), scale: V3(repeating: 1))
        let state = DeformableState(points: rig.rest, velocities: [D3](repeating: .zero, count: rig.count))
        var solver = DeformableSolver(rig, settings, state: state)
        let item = Entity(id: "ball", position: D3(0.18, -0.25, 0.13), scale: V3(repeating: 0.08),
                          body: Body(mass: 0.02, gravity: 0, shape: .sphere))
        try game.upsert(item)
        let body = game.rigidBody(try XCTUnwrap(game.worldEntity(item.id)))
        let speed = D3(0, -0.5 / Game.timeStep, 0)
        var motion = RigidMotion()
        motion.linear = speed
        var frame = DeformableFrame()
        frame.masses = [DeformableMass(id: item.id, body: body, linear: speed, angular: .zero)]
        frame.colliders = [DeformableCollider(id: item.id, body: body, motion: motion, friction: 0,
                                              mass: 0, exempt: nil)]
        _ = solver.beginTick(&frame, steps: 1)
        solver.collide(&frame, h: Game.timeStep)
        XCTAssertTrue(solver.struck.isEmpty)
        XCTAssertEqual(solver.faceStruck.count, 1)
        solver.finishSubstep(&frame, h: Game.timeStep, steps: 1)
        let mass = frame.masses[0]
        XCTAssertGreaterThan(mass.sweepShift.y, 0.24)
        XCTAssertGreaterThan(mass.kick.y, 0)
        var change = mass.kick / body.inverseMass
        for i in solver.v.indices { change += solver.v[i] / solver.weight[i] }
        XCTAssertLessThan(change.norm, 1e-7)
    }

    /// Two sheets displaced by more than their diameter in one substep.
    /// The end boxes are disjoint. The smaller sheet has no vertex near a
    /// corner of the larger one. The entire lower sheet is held.
    func testTwoSheetsCrossWithBothEndBoxesClear() throws {
        let settings = Deformable(kind: .cloth, friction: 0, gravity: 0, substeps: 1, collideOthers: true)
        let rig = try DeformableRig(settings, mesh: gridMesh(cells: 1), scale: V3(repeating: 1))
        func sheet(_ size: Double, _ y: Double) -> DeformableSolver {
            let points = rig.rest.map { $0 * size + D3(0, y, 0) }
            let state = DeformableState(points: points, velocities: [D3](repeating: .zero, count: points.count))
            var solver = DeformableSolver(rig, settings, state: state)
            var frame = DeformableFrame()
            _ = solver.beginTick(&frame, steps: 1)
            return solver
        }
        var lower = sheet(2, 0), upper = sheet(0.5, 0.6)
        lower.weight = [Double](repeating: 0, count: 4)
        for i in upper.x.indices { upper.x[i].y = -0.6 }
        var solvers = [lower, upper]
        DeformablePairContact.resolve(&solvers)
        XCTAssertEqual(solvers[0].x, lower.prior)
        for point in solvers[1].x { XCTAssertGreaterThanOrEqual(point.y, 0.01999) }
        XCTAssertGreaterThan(solvers[0].contactWork.hits, 0)
        XCTAssertEqual(solvers[0].contactWork, solvers[1].contactWork)
    }

    /// Disconnected perpendicular strips in one mesh, with every corner
    /// outside the other strip. Only edge/edge events can stop this crossing.
    func testSelfCollisionStopsAThroughFoldWithoutMovingThePinnedSheet() throws {
        let h = Float(0.6)
        let corners: [V3] = [V3(-1, 0, -0.1), V3(1, 0, -0.1), V3(-1, 0, 0.1), V3(1, 0, 0.1),
                             V3(-0.1, h, -1), V3(0.1, h, -1), V3(-0.1, h, 1), V3(0.1, h, 1)]
        let vertices = corners.map { Vertex(position: $0, normal: V3(0, 1, 0), uv: .zero) }
        let mesh = Mesh(vertices: vertices, indices: [0, 2, 1, 1, 2, 3, 4, 6, 5, 5, 6, 7])
        let settings = Deformable(kind: .cloth, friction: 0, selfCollision: true)
        let rig = try DeformableRig(settings, mesh: mesh, scale: V3(repeating: 1))
        let state = DeformableState(points: rig.rest, velocities: [D3](repeating: .zero, count: 8))
        var solver = DeformableSolver(rig, settings, state: state)
        var frame = DeformableFrame()
        frame.pins = (0..<4).map { ($0, rig.rest[$0]) }
        _ = solver.beginTick(&frame, steps: 1)
        for i in 4..<8 { solver.x[i].y = -0.6 }
        solver.separate()
        XCTAssertEqual(Array(solver.x.prefix(4)), Array(rig.rest.prefix(4)))
        XCTAssertGreaterThan(solver.contactWork.hits, 0)
        XCTAssertGreaterThan((solver.x[4].y + solver.x[6].y) * 0.5, 0)
        XCTAssertGreaterThan((solver.x[5].y + solver.x[7].y) * 0.5, 0)
    }

    private func link(_ points: [D3], torn: Bool = false) -> DeformableSolver {
        let path = DeformableRope(points: points, segments: 1)
        let settings = Deformable(kind: .rope, thickness: 0.01, substeps: 1, rope: path, collideOthers: true)
        let rig = DeformableRig(rope: settings, path: path, scale: V3(repeating: 1))
        let state = DeformableState(points: points, velocities: [.zero, .zero], tornLinks: torn ? [0] : nil)
        var solver = DeformableSolver(rig, settings, state: state)
        var frame = DeformableFrame()
        _ = solver.beginTick(&frame, steps: 1)
        return solver
    }

    func testCrossingLinksConserveMomentumAndIgnoreATornSpan() {
        for torn in [false, true] {
            let a = link([D3(-1, 0, 0), D3(1, 0, 0)], torn: torn)
            var b = link([D3(0, 0.4, -1), D3(0, 0.4, 1)])
            for i in b.x.indices { b.x[i].y = -0.4 }
            var solvers = [a, b]
            DeformablePairContact.resolve(&solvers)
            let y0 = solvers[0].x[0].y, y1 = solvers[1].x[0].y
            XCTAssertEqual(y0 + y1, -0.4, accuracy: 1e-10)
            XCTAssertEqual(y1 - y0, torn ? -0.4 : 0.02, accuracy: 1e-7)
            XCTAssertEqual(solvers[0].contactWork.hits, torn ? 0 : 1)
        }
    }

    /// The bar ends horizontal and starts horizontal. At the middle of
    /// its half turn the tip sweeps up through the middle of a long link.
    func testRotatingBarHitsAnInteriorLinkMissedByTheChord() throws {
        let game = try deformableStage(floor: false)
        let bar = Entity(id: "bar", position: .zero, scale: V3(2, 0.06, 0.06), solid: true)
        try game.upsert(bar)
        let body = game.rigidBody(try XCTUnwrap(game.worldEntity(bar.id)))
        var motion = RigidMotion()
        motion.angular = D3(0, 0, Double.pi / Game.timeStep)
        let obstacle = DeformableCollider(id: bar.id, body: body, motion: motion, friction: 0, mass: nil, exempt: nil)
        let points = [D3(0.35, 0.7, -1), D3(0.35, 0.7, 1)]
        var solver = link(points)
        var frame = DeformableFrame()
        frame.colliders = [obstacle]
        _ = solver.beginTick(&frame, steps: 1)
        solver.collide(&frame, h: Game.timeStep)
        XCTAssertGreaterThan(solver.contacts, 0)
        XCTAssertGreaterThan(solver.contactWork.hits, 0)
        XCTAssertGreaterThan((solver.x[0] - points[0]).norm, 0.1)
        XCTAssertEqual(solver.contactWork.exhaustedSweeps, 0)
    }

    func testFastLinkOverPostUsesInteriorAndHonorsPinAndBreak() throws {
        let game = try deformableStage(floor: false)
        let post = Entity(id: "post", position: .zero, scale: V3(0.05, 0.1, 0.05), solid: true)
        try game.upsert(post)
        let body = game.rigidBody(try XCTUnwrap(game.worldEntity(post.id)))
        let obstacle = DeformableCollider(id: post.id, body: body, motion: RigidMotion(),
                                          friction: 0, mass: nil, exempt: nil)
        let points = [D3(-1, 0.45, 0), D3(1, 0.45, 0)]
        for torn in [false, true] {
            var solver = link(points, torn: torn)
            var frame = DeformableFrame()
            frame.colliders = [obstacle]
            frame.pins = [(0, points[0])]
            _ = solver.beginTick(&frame, steps: 1)
            solver.x[1].y = -1.35
            solver.collide(&frame, h: Game.timeStep)
            XCTAssertEqual(solver.x[0], points[0])
            if torn {
                XCTAssertEqual(solver.x[1].y, -1.35)
                XCTAssertEqual(solver.contacts, 0)
            } else {
                XCTAssertGreaterThan(solver.contacts, 0)
                XCTAssertGreaterThan(solver.x[1].y, -1.0)
            }
        }
    }

    func testSparseAndCollapsedRopeHaveBoundedDeterministicWork() {
        let points = [D3(-1, 0, 0), D3(1, 0, 0)]
        let path = DeformableRope(points: points, segments: 256)
        let settings = Deformable(kind: .rope, thickness: 0.001, selfCollision: true, rope: path)
        let rig = DeformableRig(rope: settings, path: path, scale: V3(repeating: 1))
        let state = DeformableState(points: rig.rest, velocities: [D3](repeating: .zero, count: rig.count))
        func run(collapsed: Bool) -> DeformableContactWork {
            var solver = DeformableSolver(rig, settings, state: state)
            var frame = DeformableFrame()
            _ = solver.beginTick(&frame, steps: 1)
            if collapsed {
                solver.x = [D3](repeating: .zero, count: rig.count)
                solver.prior = solver.x
            }
            solver.separate()
            XCTAssertTrue(solver.x.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
            return solver.contactWork
        }
        let sparse = run(collapsed: false)
        XCTAssertLessThan(sparse.candidates, 256 * 32)
        XCTAssertEqual(sparse.exhaustedSearches, 0)
        let dense = run(collapsed: true)
        XCTAssertGreaterThan(dense.exhaustedSearches, 0)
        XCTAssertLessThanOrEqual(dense.candidates, rig.count * 192 + 256)
        XCTAssertEqual(run(collapsed: true), dense)
    }

    func testDegenerateFeaturesAndBudgetAccounting() {
        let (s, t) = DeformableSolver.nearest(.zero, .zero, D3(-1, 0, 0), D3(1, 0, 0))
        XCTAssertEqual(s, 0)
        XCTAssertEqual(t, 0.5, accuracy: 1e-12)
        let face = DeformableSolver.closestBarycentric(D3(0.5, 1, 0), .zero, .zero, D3(1, 0, 0))
        XCTAssertEqual(face.point, D3(0.5, 0, 0))
        XCTAssertEqual(face.u + face.v + face.w, 1, accuracy: 1e-12)
        var work = DeformableContactWork()
        XCTAssertEqual(work.allow(4096), 4096)
        XCTAssertEqual(work.allow(1), 0)
        XCTAssertEqual(work.exhaustedSearches, 1)
    }
}
