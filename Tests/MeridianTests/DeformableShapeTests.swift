import Foundation
import XCTest
@testable import Meridian

/// A deformable built from a modelled shape or a registered mesh, when that geometry is replaced under it.
final class DeformableShapeTests: XCTestCase {
    private func sheet(_ game: Game, segments: Int, pins: [Int]) throws {
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: segments), as: "sheet")
        var entity = Entity(id: "flag", mesh: "sheet", position: D3(0, 3, 0))
        entity.deformable = Deformable(kind: .cloth, pins: [DeformablePin(vertices: pins)])
        try game.upsert(entity)
    }

    func testRemodellingTheShapeRebuildsTheClothAndTheSceneStillLoads() throws {
        let game = try deformableStage()
        try sheet(game, segments: 6, pins: [0, 1, 2])
        game.step(ticks: 40)
        let coarse = try XCTUnwrap(game.deformableReport("flag")).particles
        XCTAssertNotEqual(try XCTUnwrap(game.deformableParticles("flag")), try XCTUnwrap(Game.rest(of: "flag", in: game)),
                          "it has moved off its rest shape")

        try game.modelShape(ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 12), as: "sheet")
        let fine = try XCTUnwrap(game.deformableReport("flag")).particles
        XCTAssertGreaterThan(fine, coarse, "the cloth is the new shape's vertices")
        XCTAssertEqual(try XCTUnwrap(game.deformableParticles("flag")).count, fine)
        game.step(ticks: 40)
        XCTAssertLessThan(try XCTUnwrap(game.deformableReport("flag")).maxStrain, 0.1)

        let saved = try game.save()
        let loaded = Game(terrain: false)
        loaded.usesRecordedAudio = false
        try loaded.load(saved)
        XCTAssertEqual(try loaded.save(), saved)
        game.step(ticks: 20)
        loaded.step(ticks: 20)
        XCTAssertEqual(try loaded.save(), try game.save(), "the loaded scene carries on like the one that was remodelled")
    }

    func testAShapeThatLosesAPinnedVertexIsRefused() throws {
        let game = try deformableStage()
        try sheet(game, segments: 8, pins: [0, 40, 80])
        game.step(ticks: 10)
        let before = try game.save()
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 3), as: "sheet"),
                             "vertex 80 no longer exists") { error in
            XCTAssertEqual(error as? SceneError, .invalidEntity("flag"))
        }
        XCTAssertEqual(try game.save(), before, "a refused shape changes nothing")
        let loaded = Game(terrain: false)
        loaded.usesRecordedAudio = false
        XCTAssertNoThrow(try loaded.load(before))
    }

    func testARegisteredMeshThatLosesAPinnedVertexIsRefused() throws {
        let game = try deformableStage()
        try addCloth(game, "flag", cells: 8, at: D3(0, 3, 0), Deformable(kind: .cloth, pins: [DeformablePin(vertices: [0, 80])]))
        game.step(ticks: 10)
        let before = try game.save()
        XCTAssertFalse(game.register(mesh: gridMesh(cells: 3), as: "sheet8"), "vertex 80 no longer exists")
        XCTAssertEqual(try game.save(), before)

        XCTAssertTrue(game.register(mesh: gridMesh(cells: 12), as: "sheet8"))
        XCTAssertEqual(try XCTUnwrap(game.deformableReport("flag")).particles, 169)
        game.step(ticks: 10)
        let loaded = Game(terrain: false)
        loaded.usesRecordedAudio = false
        loaded.register(mesh: gridMesh(cells: 12), as: "sheet8")
        XCTAssertNoThrow(try loaded.load(try game.save()))
    }

    func testDroppingAModifierThatMadeAPinnedVertexIsRefused() throws {
        let game = try deformableStage()
        var cut = ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 8)
        cut.edits = [PolyEdit(kind: "subdivide")]
        try game.modelShape(cut, as: "sheet")
        var entity = Entity(id: "flag", mesh: "sheet", position: D3(0, 3, 0))
        let top = try XCTUnwrap(game.mesh("sheet")).vertices.count - 1
        entity.deformable = Deformable(kind: .cloth, pins: [DeformablePin(vertices: [0, top])])
        try game.upsert(entity)
        game.step(ticks: 10)
        // Dropping the modifier leaves fewer vertices than the pin names.
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 8), as: "sheet"))
        XCTAssertEqual(try XCTUnwrap(game.mesh("sheet")).vertices.count - 1, top)
    }
}

private extension Game {
    /// The particles a deformable starts from, read from a fresh copy of the scene.
    static func rest(of id: String, in game: Game) throws -> [D3]? {
        let fresh = Game(terrain: false)
        fresh.usesRecordedAudio = false
        for entity in game.entities.values.sorted(by: { $0.id < $1.id }) where entity.id != id { try fresh.upsert(entity) }
        for (name, recipe) in game.shapes { try fresh.modelShape(recipe, as: name) }
        guard let entity = game.entities[id] else { return nil }
        try fresh.upsert(entity)
        return fresh.deformableParticles(id)
    }
}
