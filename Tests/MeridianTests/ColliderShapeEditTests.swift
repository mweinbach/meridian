import XCTest
@testable import Meridian

/// Colliders built from a modelled shape follow the shape when it is
/// modelled again, directly or through a shape it reads.
final class ColliderShapeEditTests: XCTestCase {
    private func stage() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.modelShape(ShapeRecipe(kind: "box", radius: 0.5, height: 1), as: "Plinth")
        try game.upsert(Entity(id: "plinth", mesh: "Plinth", position: D3(0, 0.5, 0), body: Body(kind: .kinematic, shape: .hull)))
        try game.upsert(Entity(id: "crate", position: D3(0, 1.5, 0), body: Body(mass: 1)))
        return game
    }

    func testRemodellingAShapeRebuildsItsColliderAndWakesWhatRestsOnIt() throws {
        let game = try stage()
        game.step(ticks: 240)
        XCTAssertTrue(game.physicsSleeping)
        let rested = try XCTUnwrap(game.entities["crate"]).position.y
        let before = try XCTUnwrap(game.colliderReport("plinth"))

        // The lower half of the box: the top the crate rests on drops by half a metre.
        var squash = PolyEdit(kind: "transform", offset: V3(0, -0.25, 0))
        squash.scale = V3(1, 0.5, 1)
        try game.modelShape(ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [squash]), as: "Plinth")
        XCTAssertFalse(game.physicsSleeping, "a sleeping pile would hang where the old collider was")
        let after = try XCTUnwrap(game.colliderReport("plinth"))
        XCTAssertEqual(after.volume, before.volume / 2, accuracy: 1e-3)
        game.step(ticks: 240)
        XCTAssertEqual(try XCTUnwrap(game.entities["crate"]).position.y, rested - 0.5, accuracy: 0.02)
    }

    func testAShapeThatNoLongerMakesAColliderIsRefusedAndTheOldOneStays() throws {
        let game = try stage()
        let before = try XCTUnwrap(game.colliderReport("plinth"))
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.5, height: 1), as: "Plinth"),
                             "a flat sheet encloses no hull")
        XCTAssertEqual(game.colliderReport("plinth"), before)
        XCTAssertEqual(game.assets.shapes["Plinth"]?.kind, "box")
    }

    func testEditingAnOperandRebuildsTheColliderOfTheShapeThatReadsIt() throws {
        let game = try stage()
        try game.modelShape(ShapeRecipe(kind: "box", radius: 0.25, height: 0.5), as: "Cutter")
        var cut = PolyEdit(kind: "boolean", offset: V3(0.5, 0.5, 0.5), mode: "difference")
        cut.modifier.operand = "Cutter"
        try game.modelShape(ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [cut]), as: "Plinth")
        var plinth = try XCTUnwrap(game.entities["plinth"])
        plinth.body?.shape = .decomposed
        try game.upsert(plinth)
        let notched = try XCTUnwrap(game.colliderReport("plinth")).volume
        game.step(ticks: 240)
        XCTAssertTrue(game.physicsSleeping)
        try game.modelShape(ShapeRecipe(kind: "box", radius: 0.4, height: 0.8), as: "Cutter")
        XCTAssertFalse(game.physicsSleeping)
        XCTAssertLessThan(try XCTUnwrap(game.colliderReport("plinth")).volume, notched - 0.01, "the larger cutter removes more")
    }
}
