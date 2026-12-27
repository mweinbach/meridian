import Foundation
import XCTest
@testable import Meridian

final class ConcaveColliderTests: XCTestCase {
    private let tray = prismMesh([(0, 0), (3, 0), (3, 2), (2.5, 2), (2.5, 0.5),
                                  (0.5, 0.5), (0.5, 2), (0, 2)], depth: 2)

    private func ring() throws -> Game {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "torus", radius: 1, thickness: 0.25, segments: 12), as: "ring")
        let options = ColliderSettings(vertices: 32, parts: 12, quality: .fine)
        // Turn the local Y opening towards Z, then spin about that axis.
        let body = Body(mass: 50, restitution: 0, gravity: 0, angularVelocity: V3(0, 0, 5),
                        shape: .concave, collider: options)
        try game.upsert(Entity(id: "hoop", mesh: "ring", position: .zero, pitch: .pi / 2, body: body))
        return game
    }

    func testSpinningRingPassesBallThroughBoreAndStopsFastRimStrike() throws {
        let game = try ring()
        let from = D3(0, 0, 2), end = -from, rim = D3(0.25, 0.94, 0)
        let probe = QueryShape(.sphere, size: V3(repeating: 0.24))
        XCTAssertNil(game.castSegment(from: from, to: end))
        XCTAssertNil(game.castShape(probe, from: from, to: end))
        XCTAssertTrue(game.overlaps(probe, at: .zero).isEmpty)
        let hit = try XCTUnwrap(game.castSegment(from: from + rim, to: end + rim))
        let outline = try XCTUnwrap(game.colliderOutline("hoop"))
        XCTAssertEqual(outline.shape, .concave)
        XCTAssertEqual(outline.pieces, 12)
        XCTAssertTrue(outline.edges.contains { $0.piece == hit.part })
        XCTAssertNotNil(game.castShape(probe, from: from + rim, to: end + rim)?.part)
        XCTAssertNotNil(game.overlaps(probe, at: rim).first?.part)
        let report = try XCTUnwrap(game.colliderReport("hoop"))
        let fit = try XCTUnwrap(report.fit)
        XCTAssertEqual(fit.quality, .fine)
        XCTAssertLessThanOrEqual(abs(try XCTUnwrap(report.excess)), fit.excessLimit)
        XCTAssertLessThanOrEqual(fit.depth, fit.depthLimit)
        XCTAssertLessThanOrEqual(try XCTUnwrap(report.error), fit.errorLimit)

        // Neither end of a tick overlaps. The centre path must not stop at
        // the broad-phase box. The path half way across the rim must stop.
        for (id, shift) in [("pass", D3.zero), ("strike", rim)] {
            try game.upsert(Entity(id: id, position: from + shift, scale: V3(repeating: 0.24),
                                   velocity: D3(0, 0, -240), body: Body(restitution: 0, gravity: 0, shape: .sphere)))
        }
        game.step()
        XCTAssertLessThan(try XCTUnwrap(game.entities["pass"]).position.z, -1)
        XCTAssertGreaterThan(try XCTUnwrap(game.entities["strike"]).position.z, 0)
        XCTAssertGreaterThan(try XCTUnwrap(game.entities["hoop"]).velocity.norm, 0.01)
        XCTAssertFalse(game.contacts.contains { $0.a == "pass" || $0.b == "pass" })
    }

    func testScaledSolidMassIsIndependentOfCollisionBudgetAndSaveLoadIsExact() throws {
        let first = try ring(), before = try XCTUnwrap(first.colliderReport("hoop"))
        var hoop = try XCTUnwrap(first.entities["hoop"])
        hoop.scale = V3(1.5, 0.75, 2)
        try first.upsert(hoop)
        let scaled = try XCTUnwrap(first.colliderReport("hoop"))
        XCTAssertEqual(scaled.volume, before.volume * 2.25, accuracy: 1e-8)
        XCTAssertNotEqual(scaled.gyration, before.gyration)
        hoop.body?.collider = ColliderSettings(vertices: 48, parts: 16, quality: .balanced)
        try first.upsert(hoop)
        let fit = try XCTUnwrap(first.colliderReport("hoop"))
        XCTAssertEqual(fit.centerOfMass, scaled.centerOfMass)
        XCTAssertEqual(fit.gyration, scaled.gyration)
        XCTAssertEqual(fit.volume, scaled.volume)
        let saved = try first.save()
        let second = Game(terrain: false)
        try second.load(saved)
        XCTAssertEqual(try second.save(), saved)
        XCTAssertEqual(second.colliderReport("hoop"), fit)
        XCTAssertEqual(second.colliderOutline("hoop"), first.colliderOutline("hoop"))
        for _ in 0..<3 {
            first.step(ticks: 20)
            second.step(ticks: 20)
            XCTAssertEqual(second.entities, first.entities)
            let center = try XCTUnwrap(first.entities["hoop"]).position
            XCTAssertNil(first.castSegment(from: center + D3(0, 0, 2), to: center - D3(0, 0, 2)))
        }
    }

    func testChangingTheActualFitLeavesSourceInertiaAndTheBoreAlone() throws {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "tube", radius: 1, height: 1, thickness: 0.4, segments: 12), as: "tube")
        var tube = Entity(id: "tube", mesh: "tube", position: .zero,
                          body: Body(mass: 6, shape: .concave, collider: ColliderSettings(parts: 6, quality: .coarse)))
        try game.upsert(tube)
        let coarse = try XCTUnwrap(game.colliderReport("tube"))
        XCTAssertEqual(coarse.parts?.count, 6)
        XCTAssertGreaterThan(try XCTUnwrap(coarse.excess), 0.04)
        let path = QueryShape(.sphere, size: V3(repeating: 0.8))
        XCTAssertNil(game.castShape(path, from: D3(0, 1, 0), to: D3(0, -1, 0)))
        tube.body?.collider = ColliderSettings(parts: 12, quality: .fine)
        try game.upsert(tube)
        let fine = try XCTUnwrap(game.colliderReport("tube"))
        XCTAssertEqual(fine.parts?.count, 12)
        XCTAssertEqual(fine.excess ?? 1, 0, accuracy: 1e-5)
        XCTAssertEqual(coarse.volume, fine.volume)
        XCTAssertEqual(coarse.centerOfMass, fine.centerOfMass)
        XCTAssertEqual(coarse.gyration, fine.gyration)
        XCTAssertNil(game.castShape(path, from: D3(0, 1, 0), to: D3(0, -1, 0)))
    }

    func testLoadedMovingTrayOnTerrainKeepsItsCavityAndScaledMass() throws {
        let game = Game(terrain: true)
        try game.sculpt(TerrainEdit(center: .zero, radius: 15, mode: .flatten, value: 3))
        game.register(mesh: tray, as: "tray")
        let body = Body(mass: 20, restitution: 0, shape: .concave, collider: ColliderSettings(parts: 4, quality: .fine))
        try game.upsert(Entity(id: "tray", mesh: "tray", position: D3(-3, 3.15, -1.5), scale: V3(2, 0.5, 1.5),
                               velocity: D3(0.6, 0, 0), body: body))
        let report = try XCTUnwrap(game.colliderReport("tray"))
        XCTAssertEqual(report.volume, 9, accuracy: 1e-8)
        XCTAssertEqual(report.excess ?? 1, 0, accuracy: 1e-8)
        XCTAssertLessThan((report.centerOfMass - D3(3, 0.375, 1.5)).norm, 1e-8)
        // Three boxes. The horizontal and vertical variances include the
        // offset of each box from the solid's centre of mass.
        let xx = 14.0 / 3, yy = 17.0 / 192, zz = 0.75
        XCTAssertLessThan((report.gyration - D3(yy + zz, xx + zz, xx + yy)).norm, 1e-7)
        let trayBody = game.rigidBody(try XCTUnwrap(game.entities["tray"]))
        XCTAssertEqual(trayBody.thickness, 0.125, accuracy: 1e-7)
        let start = D3(0.4, 5, 0), end = D3(0.4, 2, 0)
        XCTAssertEqual(try XCTUnwrap(game.castSegment(from: start, to: end)).point.y, 3.4, accuracy: 1e-4)
        for i in 0..<2 {
            let block = Body(restitution: 0)
            try game.upsert(Entity(id: "load\(i)", position: D3(0, 3.65 + 0.5 * Double(i), 0), scale: V3(repeating: 0.5),
                                   velocity: D3(0.6, 0, 0), body: block))
        }
        game.step(ticks: 240)
        let base = try XCTUnwrap(game.entities["tray"])
        XCTAssertGreaterThan(base.position.x, -2.98)
        XCTAssertEqual(base.position.y, 3, accuracy: 0.01)
        for i in 0..<2 {
            let load = try XCTUnwrap(game.entities["load\(i)"])
            XCTAssertEqual(load.position.y, 3.5 + Double(i) * 0.5, accuracy: 0.02)
            XCTAssertLessThan(load.velocity.norm, 0.05)
        }
    }

    func testBadInputAndMissedBudgetRefuseEditsWithoutClosingTheOpening() throws {
        let game = Game(terrain: false)
        game.register(mesh: gridMesh(cells: 1), as: "sheet")
        let sheet = Entity(id: "sheet", mesh: "sheet", position: .zero, body: Body(shape: .concave))
        XCTAssertEqual(game.colliderFault(for: sheet), .openSolid)
        XCTAssertThrowsError(try game.upsert(sheet))
        XCTAssertTrue(game.entities.isEmpty)
        XCTAssertThrowsError(try ColliderShape.build(.concave, settings: nil, positions: [.zero, .zero, .zero],
                                                     indices: [0, 1, 2], dynamic: true)) { failure in
            XCTAssertEqual(failure as? ColliderFault, .noTriangles)
        }
        XCTAssertFalse(Body(shape: .mesh).isValid)
        XCTAssertTrue(Body(kind: .kinematic, shape: .mesh, collider: ColliderSettings(twoSided: true)).isValid)
        XCTAssertFalse(Body(shape: .concave, collider: ColliderSettings(twoSided: true)).isValid)
        XCTAssertFalse(Body(shape: .decomposed, collider: ColliderSettings(quality: .fine)).isValid)

        game.register(mesh: tray, as: "solid")
        var item = Entity(id: "tray", mesh: "solid", position: .zero, body: Body(shape: .concave))
        try game.upsert(item)
        let accepted = try XCTUnwrap(game.colliderReport("tray"))
        item.body?.collider = ColliderSettings(parts: 1, quality: .fine)
        let fault = try XCTUnwrap(game.colliderFault(for: item))
        XCTAssertTrue(fault.message.contains("colliderParts"), fault.message)
        XCTAssertThrowsError(try game.upsert(item))
        XCTAssertFalse(game.register(mesh: gridMesh(cells: 2), as: "solid"))
        XCTAssertEqual(game.colliderReport("tray"), accepted)
        XCTAssertNil(game.entities["tray"]?.body?.collider)
    }
}
