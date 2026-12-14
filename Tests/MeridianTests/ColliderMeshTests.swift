import Foundation
import XCTest
@testable import Meridian

/// A fixed sequence, so a test scatters the same points on every run.
struct Lehmer: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ state >> 29
    }
}

/// Hulls, decompositions and triangle meshes built from an entity's mesh.
final class ColliderMeshTests: XCTestCase {
    let up = D3(0, 1, 0)
    /// An L seen from the front: two unit squares along the bottom and one above the left.
    let ell = prismMesh([(0, 0), (2, 0), (2, 1), (1, 1), (1, 2), (0, 2)])

    func manifold(_ a: RigidBody, _ b: RigidBody) -> [PhysicsHit] {
        var patch = ContactPatch()
        patch.intersect(a, b)
        return patch.hits.filter { !$0.meanSupport }
    }

    func floor(cells: Int = 4, size: Float = 4, twoSided: Bool = false, height: @escaping (Double, Double) -> Double = { _, _ in 0 }) -> RigidBody {
        rigid(.mesh, at: .zero, scale: V3(size, 1, size), kind: .kinematic, mesh: gridMesh(cells: cells, height: height),
              settings: twoSided ? ColliderSettings(twoSided: true) : nil)
    }

    func testHullBuilderKeepsCornersMergesFacesAndObeysItsBudget() throws {
        // A cube's corners among points inside it, on its faces and repeated.
        var points = [D3]()
        for i in 0..<8 { points.append(D3(i & 1 == 0 ? -1 : 1, i & 2 == 0 ? -0.5 : 0.5, i & 4 == 0 ? -2 : 2)) }
        var random = Lehmer(state: 7)
        for _ in 0..<200 {
            points.append(D3(Double.random(in: -1...1, using: &random), Double.random(in: -0.5...0.5, using: &random),
                             Double.random(in: -2...2, using: &random)))
        }
        for i in 0..<20 { points.append(D3(1, Double(i) / 20 - 0.5, Double(i % 5) - 2)) }
        points += points[0..<8]
        let built = try XCTUnwrap(ConvexHull.build(points, budget: 32))
        XCTAssertEqual(built.hull.vertices.count, 8)
        XCTAssertEqual(built.hull.faces.count, 6)
        XCTAssertTrue(built.hull.faces.allSatisfy { $0.count == 4 })
        XCTAssertEqual(built.hull.volume, 8, accuracy: 1e-9)
        XCTAssertEqual(built.error, 0)
        // The order the points arrive in does not change the solid.
        let shuffled = try XCTUnwrap(ConvexHull.build(points.reversed(), budget: 32))
        XCTAssertEqual(Set(shuffled.hull.vertices.map { SIMD3($0.x, $0.y, $0.z) }), Set(built.hull.vertices.map { SIMD3($0.x, $0.y, $0.z) }))
        // Nothing with no volume.
        XCTAssertNil(ConvexHull.build(points.map { D3($0.x, 0, $0.z) }, budget: 32))
        XCTAssertNil(ConvexHull.build([D3.zero, D3(1, 0, 0), D3(0, 1, 0)], budget: 32))

        // A sphere has more corners than any budget: the hull stops early and says how far off it is.
        let game = Game(terrain: false)
        var ball = Entity(id: "ball", mesh: "sphere", position: .zero, body: Body(shape: .hull))
        try game.upsert(ball)
        let coarse = try XCTUnwrap(game.colliderReport("ball"))
        XCTAssertEqual(coarse.parts?.count, 1)
        XCTAssertEqual(coarse.parts?[0].vertices, 32)
        let coarseError = try XCTUnwrap(coarse.error)
        XCTAssertGreaterThan(coarseError, 0.001)
        XCTAssertLessThan(coarseError, 0.15)
        XCTAssertLessThan(try XCTUnwrap(coarse.excess), 0)
        XCTAssertGreaterThan(coarse.volume, 0.75 * 4.0 / 3 * .pi)
        XCTAssertLessThan(coarse.volume, 4.0 / 3 * .pi)
        XCTAssertLessThan(coarse.centerOfMass.norm, 0.02)
        ball.body?.collider = ColliderSettings(vertices: 64)
        try game.upsert(ball)
        let fine = try XCTUnwrap(game.colliderReport("ball"))
        XCTAssertEqual(fine.parts?[0].vertices, 64)
        XCTAssertLessThan(try XCTUnwrap(fine.error), coarseError)
        XCTAssertGreaterThan(fine.volume, coarse.volume)
        // Built again elsewhere it is the same solid to the last bit.
        let other = Game(terrain: false)
        try other.upsert(ball)
        XCTAssertEqual(other.colliderReport("ball"), fine)
        XCTAssertNil(game.colliderReport("missing"))
    }

    func testHullMassFollowsTheSolidNotTheEntityOrigin() throws {
        // A 2 × 1 × 1 block whose mesh sits off to one side of the entity.
        let game = Game(terrain: false)
        game.register(mesh: prismMesh([(1, 0), (3, 0), (3, 1), (1, 1)]), as: "offset")
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.upsert(Entity(id: "block", mesh: "offset", position: D3(0, 0.2, 0), body: Body(mass: 6, shape: .hull)))
        let report = try XCTUnwrap(game.colliderReport("block"))
        XCTAssertEqual(report.volume, 2, accuracy: 1e-9)
        XCTAssertLessThan((report.centerOfMass - D3(2, 0.5, 0.5)).norm, 1e-9)
        XCTAssertEqual(report.excess ?? 1, 0, accuracy: 1e-9)
        XCTAssertEqual(report.error, 0)
        // Principal moments of a 2 × 1 × 1 block, per kilogram, in some order.
        XCTAssertEqual([report.gyration.x, report.gyration.y, report.gyration.z].sorted().map { ($0 * 1e9).rounded() / 1e9 },
                       [2.0 / 12, 5.0 / 12, 5.0 / 12].map { ($0 * 1e9).rounded() / 1e9 })
        let body = game.rigidBody(try XCTUnwrap(game.entities["block"]))
        XCTAssertLessThan((body.position - D3(2, 0.7, 0.5)).norm, 1e-9)
        XCTAssertLessThan((body.entityPosition - D3(0, 0.2, 0)).norm, 1e-12)
        let summary = try XCTUnwrap(game.bodyReport("block"))
        XCTAssertLessThan((try XCTUnwrap(summary.centerOfMass) - D3(2, 0.7, 0.5)).norm, 1e-6)
        XCTAssertNil(game.bodyReport("block").flatMap { _ in Game(terrain: false).bodyReport("block") })
        // A push through the centre of mass moves it without turning it; one through the entity's origin turns it.
        try game.applyImpulse(D3(0, 0, 6), to: "block", at: D3(2, 0.7, 0.5))
        XCTAssertLessThan(length(game.entities["block"]?.body?.angularVelocity ?? .zero), 1e-9)
        XCTAssertEqual(try XCTUnwrap(game.entities["block"]).velocity.z, 1, accuracy: 1e-9)
        try game.applyImpulse(D3(0, 0, -6), to: "block", at: D3(2, 0.7, 0.5))
        // Dropped, it lies flat with its faces where the mesh puts them.
        game.step(ticks: 240)
        let rested = try XCTUnwrap(game.entities["block"])
        XCTAssertEqual(rested.position.y, 0, accuracy: 0.002)
        XCTAssertLessThan(rested.velocity.norm, 1e-3)
        XCTAssertLessThan(abs(rested.pitch ?? 0) + abs(rested.roll ?? 0), 0.002)
        XCTAssertLessThan(abs(rested.position.x) + abs(rested.position.z), 0.01)
    }

    func testDecompositionSquaresOffAnEllWhereAHullFillsItIn() throws {
        let game = Game(terrain: false)
        game.register(mesh: ell, as: "ell")
        try game.upsert(Entity(id: "hull", mesh: "ell", position: .zero, body: Body(gravity: 0, shape: .hull)))
        try game.upsert(Entity(id: "parts", mesh: "ell", position: D3(10, 0, 0), body: Body(gravity: 0, shape: .decomposed)))
        let hull = try XCTUnwrap(game.colliderReport("hull")), parts = try XCTUnwrap(game.colliderReport("parts"))
        XCTAssertEqual(hull.sourceVolume ?? 0, 3, accuracy: 1e-9)
        XCTAssertEqual(hull.volume, 3.5, accuracy: 1e-9)
        XCTAssertEqual(hull.excess ?? 0, 1.0 / 6, accuracy: 1e-9)
        XCTAssertEqual(parts.parts?.count, 2)
        XCTAssertEqual(parts.volume, 3, accuracy: 1e-9)
        XCTAssertEqual(parts.excess ?? 1, 0, accuracy: 1e-9)
        XCTAssertLessThan((parts.centerOfMass - D3(5.0 / 6, 5.0 / 6, 0.5)).norm, 1e-9)
        // A budget of one part is the hull.
        try game.upsert(Entity(id: "one", mesh: "ell", position: D3(20, 0, 0),
                               body: Body(gravity: 0, shape: .decomposed, collider: ColliderSettings(parts: 1))))
        XCTAssertEqual(game.colliderReport("one")?.volume ?? 0, 3.5, accuracy: 1e-9)
        // A ball in the notch touches the decomposition's two inner faces and only the hull's slope.
        let ball = rigid(.sphere, at: D3(1.49, 1.49, 0.5))
        let decomposed = rigid(.decomposed, at: .zero, kind: .kinematic, mesh: ell)
        let inner = manifold(ball, decomposed)
        XCTAssertEqual(inner.count, 2)
        XCTAssertTrue(inner.contains { ($0.normal - self.up).norm < 1e-9 && abs($0.depth - 0.01) < 1e-9 })
        XCTAssertTrue(inner.contains { ($0.normal - D3(1, 0, 0)).norm < 1e-9 && abs($0.depth - 0.01) < 1e-9 })
        XCTAssertEqual(Set(inner.map { $0.feature >> 48 & 0xff }).count, 2, "each point names its part")
        let filled = manifold(ball, rigid(.hull, at: .zero, kind: .kinematic, mesh: ell))
        XCTAssertEqual(filled.count, 1)
        let s = 0.5.squareRoot()
        XCTAssertLessThan((filled[0].normal - D3(s, s, 0)).norm, 1e-9)
        XCTAssertEqual(filled[0].depth, 0.5 - (2.98 - 3) * s, accuracy: 1e-9)
    }

    func testDecomposedBodyRestsOnItsPartsAndCatchesABall() throws {
        // A U-shaped tray: a ball dropped into it comes to rest inside, on the base.
        let game = Game(terrain: false)
        game.register(mesh: prismMesh([(0, 0), (3, 0), (3, 2), (2.5, 2), (2.5, 0.5), (0.5, 0.5), (0.5, 2), (0, 2)], depth: 2), as: "tray")
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.upsert(Entity(id: "tray", mesh: "tray", position: D3(0, 0.05, 0), body: Body(mass: 20, shape: .decomposed)))
        let report = try XCTUnwrap(game.colliderReport("tray"))
        XCTAssertEqual(report.parts?.count, 3)
        XCTAssertEqual(report.excess ?? 1, 0, accuracy: 1e-9)
        XCTAssertEqual(report.volume, 2 * (3 * 0.5 + 2 * 0.5 * 1.5), accuracy: 1e-9)
        try game.upsert(Entity(id: "ball", position: D3(1.5, 2.5, 1), scale: V3(repeating: 0.6), body: Body(shape: .sphere)))
        game.step(ticks: 360)
        let tray = try XCTUnwrap(game.entities["tray"]), ball = try XCTUnwrap(game.entities["ball"])
        XCTAssertEqual(tray.position.y, 0, accuracy: 0.003)
        XCTAssertLessThan(abs(tray.pitch ?? 0) + abs(tray.roll ?? 0), 0.003)
        XCTAssertEqual(ball.position.y, 0.5 + 0.3, accuracy: 0.004)
        XCTAssertLessThan(ball.velocity.norm, 0.01)
        XCTAssertLessThan(tray.velocity.norm, 0.01)
    }

    func testMeshContactsUseFaceNormalsAcrossInternalEdges() throws {
        let ground = floor()
        let report = try XCTUnwrap({ () -> ColliderReport? in
            let game = Game(terrain: false)
            game.register(mesh: gridMesh(cells: 4), as: "grid")
            try game.upsert(Entity(id: "g", mesh: "grid", position: .zero, scale: V3(4, 1, 4), body: Body(kind: .kinematic, shape: .mesh)))
            return game.colliderReport("g")
        }())
        XCTAssertEqual(report.triangles, 32)
        XCTAssertEqual(report.sourceVertices, 25)
        XCTAssertEqual(report.activeEdges, 16, "only the border of a flat sheet can be struck")
        XCTAssertNil(report.parts)
        // A ball anywhere on the sheet, on a face, an inner edge or an inner corner, is pushed straight up, once.
        for at in [D3(0.3, 0.49, 0.2), D3(0.5, 0.49, 0.5), D3(1, 0.49, 0.37), D3(1, 0.49, 1), D3(0, 0.49, 0), D3(-0.7, 0.49, 0.7)] {
            let hits = manifold(rigid(.sphere, at: at), ground)
            XCTAssertEqual(hits.count, 1, "\(at)")
            XCTAssertLessThan((hits[0].normal - up).norm, 1e-9, "\(at) \(hits[0].normal)")
            XCTAssertEqual(hits[0].depth, 0.01, accuracy: 1e-9)
            XCTAssertLessThan((hits[0].arm - D3(0, -0.495, 0)).norm, 1e-9)
        }
        // Off the border it rolls round the outer edge.
        let s = 0.5.squareRoot()
        var hits = manifold(rigid(.sphere, at: D3(2 + 0.49 * s, 0.49 * s, 0.3)), ground)
        XCTAssertEqual(hits.count, 1)
        XCTAssertLessThan((hits[0].normal - D3(s, s, 0)).norm, 1e-6)
        XCTAssertEqual(hits[0].depth, 0.01, accuracy: 1e-6)
        // A box, a capsule, a cylinder and a hull spanning many triangles get the patch they would on a slab.
        hits = manifold(rigid(.box, at: D3(0.1, 0.49, 0.2), scale: V3(1.5, 1, 1.5)), ground)
        XCTAssertEqual(hits.count, 4)
        XCTAssertTrue(hits.allSatisfy { ($0.normal - self.up).norm < 1e-9 && abs($0.depth - 0.01) < 1e-9 })
        XCTAssertEqual(hits.map { $0.arm.x }.max()! - hits.map { $0.arm.x }.min()!, 1.5, accuracy: 1e-6)
        XCTAssertEqual(hits.map { $0.arm.z }.max()! - hits.map { $0.arm.z }.min()!, 1.5, accuracy: 1e-6)
        hits = manifold(rigid(.capsule, at: D3(0.1, 0.29, 0.2), scale: V3(2.5, 0.6, 0.6), axis: .x), ground)
        XCTAssertEqual(hits.count, 2)
        XCTAssertTrue(hits.allSatisfy { ($0.normal - self.up).norm < 1e-9 && abs($0.depth - 0.01) < 1e-6 })
        XCTAssertEqual(hits.map { $0.arm.x }.max()! - hits.map { $0.arm.x }.min()!, 1.9, accuracy: 1e-5)
        hits = manifold(rigid(.cylinder, at: D3(0.1, 0.49, 0.2), scale: V3(1.6, 1, 1.6)), ground)
        XCTAssertEqual(hits.count, 8)
        XCTAssertTrue(hits.allSatisfy { ($0.normal - self.up).norm < 1e-9 && abs($0.depth - 0.01) < 1e-9 })
        XCTAssertGreaterThan(hits.map { $0.arm.x }.max()! - hits.map { $0.arm.x }.min()!, 1.2)
        hits = manifold(rigid(.hull, at: D3(0.1, 0.49, 0.2), scale: V3(1.5, 1, 1.5)), ground)
        XCTAssertEqual(hits.count, 4)
        XCTAssertTrue(hits.allSatisfy { ($0.normal - self.up).norm < 1e-9 && abs($0.depth - 0.01) < 1e-9 })
        XCTAssertEqual(Set(hits.map(\.feature)).count, 4)
    }

    func testRidgesAreStruckValleysAreNotAndBackFacesOnlyWhenTwoSided() {
        // A roof: the ridge is a real edge and a ball on it is pushed straight up.
        let roof = floor(cells: 2, height: { x, _ in -abs(x) })
        let slope = (4.0 * 4 + 1).squareRoot()
        var hits = manifold(rigid(.sphere, at: D3(0, 0.49, 0.3)), roof)
        XCTAssertEqual(hits.count, 1)
        XCTAssertLessThan((hits[0].normal - up).norm, 1e-9)
        XCTAssertEqual(hits[0].depth, 0.01, accuracy: 1e-9)
        // A valley: the ball rests on both slopes, each with its own face normal.
        let valley = floor(cells: 2, height: { x, _ in abs(x) })
        hits = manifold(rigid(.sphere, at: D3(0, 0.49 * slope / 4, 0.3)), valley)
        XCTAssertEqual(hits.count, 2)
        XCTAssertTrue(hits.contains { ($0.normal - D3(1, 4, 0) / slope).norm < 1e-9 })
        XCTAssertTrue(hits.contains { ($0.normal - D3(-1, 4, 0) / slope).norm < 1e-9 })
        XCTAssertTrue(hits.allSatisfy { abs($0.depth - 0.01) < 1e-9 })
        // From behind, a one-sided sheet is not there. A two-sided one pushes down.
        let below = rigid(.sphere, at: D3(0.3, -0.49, 0.2))
        XCTAssertTrue(manifold(below, floor()).isEmpty)
        hits = manifold(below, floor(twoSided: true))
        XCTAssertEqual(hits.count, 1)
        XCTAssertLessThan((hits[0].normal + up).norm, 1e-9)
        XCTAssertEqual(hits[0].depth, 0.01, accuracy: 1e-9)
        // And its ridge seen from below is a valley, so the faces answer.
        hits = manifold(rigid(.sphere, at: D3(0, -0.49 * slope / 4, 0.3)), floor(cells: 2, twoSided: true, height: { x, _ in -abs(x) }))
        XCTAssertEqual(hits.count, 2)
        XCTAssertTrue(hits.allSatisfy { $0.normal.y < -0.9 && abs($0.depth - 0.01) < 1e-9 })
        // Above a two-sided sheet nothing changes.
        hits = manifold(rigid(.sphere, at: D3(0.3, 0.49, 0.2)), floor(twoSided: true))
        XCTAssertEqual(hits.count, 1)
        XCTAssertLessThan((hits[0].normal - up).norm, 1e-9)
    }

    func testBallSlidesAcrossInternalEdgesWithoutBumps() throws {
        let game = Game(terrain: false)
        game.register(mesh: gridMesh(cells: 16), as: "grid")
        try game.upsert(Entity(id: "sheet", mesh: "grid", position: .zero, scale: V3(16, 1, 16),
                               body: Body(kind: .kinematic, friction: 0, shape: .mesh)))
        try game.upsert(Entity(id: "ball", position: D3(-6, 0.25, 0.13), scale: V3(repeating: 0.5), velocity: D3(4, 0, 1.3),
                               body: Body(restitution: 0, friction: 0, shape: .sphere)))
        try game.upsert(Entity(id: "puck", position: D3(-6, 0.1, -3), scale: V3(0.6, 0.2, 0.6), velocity: D3(4, 0, 0.7),
                               body: Body(restitution: 0, friction: 0, shape: .cylinder)))
        for _ in 0..<150 {
            game.step()
            for id in ["ball", "puck"] {
                let e = try XCTUnwrap(game.entities[id])
                XCTAssertEqual(e.velocity.x, 4, accuracy: 1e-6, id)
                XCTAssertEqual(e.velocity.y, 0, accuracy: 0.02, id)
                XCTAssertEqual(e.position.y, id == "ball" ? 0.25 : 0.1, accuracy: 0.001, id)
            }
        }
        XCTAssertEqual(try XCTUnwrap(game.entities["ball"]).position.x, 4, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(game.entities["puck"]).velocity.z, 0.7, accuracy: 1e-6)
    }

    func testMeshCollidersAreValidatedSavedAndRebuilt() throws {
        let game = Game(terrain: false)
        game.register(mesh: gridMesh(cells: 2), as: "grid")
        game.register(mesh: ell, as: "ell")
        // A sheet has no volume to hull or decompose, and a mesh collider never moves under forces.
        XCTAssertThrowsError(try game.upsert(Entity(id: "flat", mesh: "grid", position: .zero, body: Body(shape: .hull))))
        XCTAssertEqual(game.colliderFault(for: Entity(id: "flat", mesh: "grid", position: .zero, body: Body(shape: .hull))), .noVolume)
        XCTAssertEqual(game.colliderFault(for: Entity(id: "flat", mesh: "grid", position: .zero, body: Body(shape: .decomposed))), .noVolume)
        XCTAssertEqual(game.colliderFault(for: Entity(id: "none", mesh: "nowhere", position: .zero,
                                                      body: Body(kind: .kinematic, shape: .mesh))), .noTriangles)
        XCTAssertThrowsError(try game.upsert(Entity(id: "moving", mesh: "ell", position: .zero, body: Body(shape: .mesh))))
        XCTAssertThrowsError(try game.upsert(Entity(id: "none", mesh: "nowhere", position: .zero, body: Body(kind: .kinematic, shape: .mesh))))
        XCTAssertTrue(game.entities.isEmpty)
        // Options that the shape would ignore, or that are out of range, are refused.
        XCTAssertFalse(Body(shape: .box, collider: ColliderSettings(axis: .x)).isValid)
        XCTAssertFalse(Body(shape: .capsule, collider: ColliderSettings(vertices: 16)).isValid)
        XCTAssertFalse(Body(shape: .hull, collider: ColliderSettings(vertices: 3)).isValid)
        XCTAssertFalse(Body(shape: .hull, collider: ColliderSettings(vertices: 65)).isValid)
        XCTAssertFalse(Body(shape: .hull, collider: ColliderSettings(parts: 4)).isValid)
        XCTAssertFalse(Body(shape: .decomposed, collider: ColliderSettings(parts: 33)).isValid)
        XCTAssertFalse(Body(shape: .hull, collider: ColliderSettings(twoSided: true)).isValid)
        XCTAssertFalse(Body(shape: .capsule, collider: ColliderSettings()).isValid)
        XCTAssertTrue(Body(shape: .cylinder, collider: ColliderSettings(axis: .z)).isValid)
        XCTAssertTrue(Body(kind: .kinematic, shape: .mesh, collider: ColliderSettings(twoSided: true)).isValid)

        // A body without collider options writes exactly what it always did.
        let plain = try JSONEncoder().encode(Body(shape: .sphere))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("collider"))
        let options = Body(shape: .decomposed, collider: ColliderSettings(vertices: 12, parts: 3))
        XCTAssertEqual(try JSONDecoder().decode(Body.self, from: JSONEncoder().encode(options)), options)

        // Saved and loaded, the new shapes come back as they were and save the same bytes.
        try game.upsert(Entity(id: "sheet", mesh: "grid", position: .zero, scale: V3(8, 1, 8),
                               body: Body(kind: .kinematic, shape: .mesh, collider: ColliderSettings(twoSided: true))))
        try game.upsert(Entity(id: "ell", mesh: "ell", position: D3(0, 1, 0), body: options))
        try game.upsert(Entity(id: "drum", position: D3(2, 1, 2), scale: V3(1, 0.5, 0.5),
                               body: Body(shape: .cylinder, collider: ColliderSettings(axis: .x))))
        try game.upsert(Entity(id: "pill", position: D3(-2, 1, 2), scale: V3(0.5, 1, 0.5), body: Body(shape: .capsule)))
        let saved = try game.save()
        let restored = Game(terrain: false)
        restored.register(mesh: gridMesh(cells: 2), as: "grid")
        restored.register(mesh: ell, as: "ell")
        try restored.load(saved)
        XCTAssertEqual(restored.entities, game.entities)
        XCTAssertEqual(try restored.save(), saved)
        XCTAssertEqual(restored.colliderReport("ell"), game.colliderReport("ell"))
        // Without the mesh the scene does not load.
        let bare = Game(terrain: false)
        XCTAssertThrowsError(try bare.load(saved))

        // Replacing the mesh under its name rebuilds the collider.
        XCTAssertEqual(game.colliderReport("sheet")?.triangles, 8)
        game.register(mesh: gridMesh(cells: 3), as: "grid")
        XCTAssertEqual(game.colliderReport("sheet")?.triangles, 18)
    }
}
