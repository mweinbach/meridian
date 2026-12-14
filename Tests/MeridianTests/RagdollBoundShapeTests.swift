import XCTest
@testable import Meridian

/// A ragdoll on a shape bound to an authored skeleton, not an imported model.
final class RagdollBoundShapeTests: XCTestCase {
    /// The bound tube standing a metre above a floor, both bones as bodies.
    private func stage() throws -> Game {
        let game = try RigFixture.game()
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.upsert(Entity(id: "hero", mesh: "arm", position: D3(0, 1, 0)))
        let limbs = RagdollDescription(bones: [.init("upper"), .init("lower", kind: .hinge, axis: D3(1, 0, 0), range: [-2, 2])], mass: 8)
        try game.buildRagdoll("hero", limbs)
        return game
    }

    private func heights(_ game: Game) throws -> (low: Float, high: Float) {
        let ys = try RigFixture.posed(game).map(\.position.y)
        let base = Float(game.entities["hero"]!.position.y)
        return (ys.min()! + base, ys.max()! + base)
    }

    func testAuthoredSkeletonGetsOneBodyPerBoneAndAJointBetweenThem() throws {
        let game = try stage()
        let ragdoll = try XCTUnwrap(game.ragdolls["hero"])
        XCTAssertEqual(ragdoll.bones.map(\.joint), ["upper", "lower"])
        XCTAssertEqual(game.bodyJoints["hero.lower"]?.kind, .hinge)
        XCTAssertEqual(game.bodyJoints["hero.lower"]?.b, "hero.upper")
        for bone in ragdoll.bones {
            let body = try XCTUnwrap(game.entities[bone.body])
            // Each body is about the half of the tube its bone carries.
            XCTAssertEqual(Double(body.scale.max()), 1, accuracy: 0.35, bone.joint)
            XCTAssertEqual(Double(body.scale.min()), 0.4, accuracy: 0.15, bone.joint)
        }
    }

    func testReleasedRagdollCarriesTheBoundSurfaceToTheFloor() throws {
        let game = try stage()
        let before = try RigFixture.posed(game)
        try game.updateRagdoll("hero") { $0.weight = 1 }
        game.step(ticks: 150)
        let after = try RigFixture.posed(game)
        XCTAssertEqual(before.count, after.count)
        let now = try heights(game)
        XCTAssertLessThan(now.low, 0.15, "the surface came down with its bodies")
        XCTAssertGreaterThan(now.low, -0.1, "and rests on the floor, not through it")
        XCTAssertLessThan(now.high, 2.6, "the top fell from 3 m")
        XCTAssertLessThan(game.jointError.linear, 0.01)
    }

    func testFallIsRepeatableAndSurvivesSaveAndLoad() throws {
        func fall(_ ticks: Int) throws -> Game {
            let game = try stage()
            try game.updateRagdoll("hero") { $0.weight = 1 }
            game.step(ticks: ticks)
            return game
        }
        let a = try fall(120), b = try fall(120)
        XCTAssertEqual(try RigFixture.posed(a).map(\.position), try RigFixture.posed(b).map(\.position))
        let half = try fall(60), copy = Game(terrain: false)
        try copy.load(try half.save(), assetRoot: FileManager.default.temporaryDirectory)
        copy.step(ticks: 60)
        XCTAssertEqual(try RigFixture.posed(a).map(\.position), try RigFixture.posed(copy).map(\.position))
    }
}
