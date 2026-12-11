import Foundation
import XCTest
@testable import Meridian

final class WorldTests: XCTestCase {
    func testNestedRotationCloneCycleAndTransactionalReparent() throws {
        let game = Game(terrain: false)
        let origin = D3(1e12, 2, -5)
        var anchor = Entity(id: "anchor", position: origin, scale: V3(2, 3, 4), yaw: .pi / 2)
        try game.upsert(anchor)
        try game.upsert(Entity(id: "arm", position: D3(1, 0, 0), parent: anchor.id, roll: .pi / 2))
        try game.upsert(Entity(id: "end", position: D3(1, 0, 0), parent: "arm"))
        let before = try XCTUnwrap(game.worldEntity("end"))
        XCTAssertEqual(before.position.x, origin.x, accuracy: 0.001)
        XCTAssertEqual(before.position.y, 4, accuracy: 0.001)
        XCTAssertEqual(before.position.z, -3, accuracy: 0.001)
        XCTAssertThrowsError(try game.reparent("anchor", to: "end"))
        XCTAssertEqual(game.worldEntity("end"), before)
        try game.clone("anchor", as: "second", offset: D3(1, 0, 0))
        XCTAssertEqual(game.worldEntity("second/end")?.position, before.position + D3(1, 0, 0))
        try game.reparent("end", to: "second")
        let after = try XCTUnwrap(game.worldEntity("end"))
        XCTAssertLessThan((after.position - before.position).magnitudeSquared, 0.00001)
        XCTAssertEqual(after.scale, before.scale)
        anchor.hidden = true
        try game.upsert(anchor)
        XCTAssertEqual(game.worldEntity("arm")?.hidden, true)
        game.remove("anchor")
        XCTAssertNil(game.entities["arm"])
        XCTAssertNotNil(game.entities["end"])
        game.remove("second")
        XCTAssertTrue(game.entities.isEmpty)
    }

    func testRejectAnEditThatWouldMakeChildTransformUnrepresentable() throws {
        let game = Game(terrain: false)
        var root = Entity(id: "root", position: .zero)
        try game.upsert(root)
        try game.upsert(Entity(id: "tip", position: .zero, scale: V3(repeating: 2), parent: "root"))
        root.scale.y = 1e9
        XCTAssertThrowsError(try game.upsert(root))
        XCTAssertEqual(game.worldEntity("tip")?.scale, V3(repeating: 2))
    }

    func testWalkAcrossRotatedPlatformAndTriggerAfterSaving() throws {
        let game = Game(terrain: false)
        game.camera.position.y = 8
        try game.upsert(Entity(id: "walkway", position: D3(0, 1, 0), scale: V3(8, 1, 12), yaw: 0.3, solid: true))
        try game.upsert(Entity(id: "gate", position: D3(0, 2.5, -2), yaw: -0.1, hidden: true, body: Body(kind: .trigger)))
        game.setView(.thirdPerson)
        XCTAssertEqual(game.player?.feet.y, 1.5)
        XCTAssertEqual(game.playerTriggers, [])
        let walk = Input(move: V3(0, 0, 4))
        game.step(walk, ticks: 30)
        XCTAssertEqual(game.playerTriggers, ["gate"])
        let loaded = Game()
        try loaded.load(game.save())
        XCTAssertEqual(loaded.playerTriggers, ["gate"])
        loaded.step(walk, ticks: 30)
        game.step(walk, ticks: 30)
        XCTAssertEqual(loaded.playerTriggers, [])
        XCTAssertEqual(loaded.player, game.player)
        XCTAssertEqual(loaded.camera.position, game.camera.position)
    }

    func testFallingBodyPassesSensorAndRestsOnSolid() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "deck", position: D3(0, -0.5, 0), scale: V3(6, 1, 6), yaw: 0.1, solid: true))
        try game.upsert(Entity(id: "sensor", position: D3(0, 2, 0), body: Body(kind: .trigger)))
        try game.upsert(Entity(id: "parcel", position: D3(0, 4, 0), yaw: -0.3, body: Body(restitution: 0)))
        game.step(ticks: 38)
        XCTAssertTrue(game.contacts.contains { $0.trigger && [$0.a, $0.b].contains("parcel") })
        game.step(ticks: 82)
        XCTAssertTrue(game.contacts.contains { !$0.trigger && [$0.a, $0.b].contains("deck") })
        XCTAssertFalse(game.contacts.contains(where: \.trigger))
        let parcel = try XCTUnwrap(game.entities["parcel"])
        XCTAssertEqual(parcel.position.y, 0.5, accuracy: 0.001)
        XCTAssertEqual(parcel.velocity.y, 0, accuracy: 0.001)
        XCTAssertThrowsError(try game.reparent("parcel", to: "deck"))
    }

    func testPickThroughTorusHoleAndAfterPitchChange() throws {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "torus", radius: 1, thickness: 0.2), as: "ring")
        try game.upsert(Entity(id: "large", position: D3(0, 0, -7)))
        var ring = Entity(id: "small", mesh: "ring", position: D3(0, 0, -4), pitch: .pi / 2)
        try game.upsert(ring)
        let center = V2(repeating: 0.5)
        XCTAssertEqual(game.pick(uv: center, aspect: 1), "large")
        ring.pitch = 0
        try game.upsert(ring)
        XCTAssertEqual(game.pick(uv: center, aspect: 1), "small")
        let loaded = Game()
        try loaded.load(game.save())
        XCTAssertEqual(loaded.pick(uv: center, aspect: 1), "small")
    }

    func testLinearExportPreservesNegativeAndOverbrightRGB() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".exr")
        defer { try? FileManager.default.removeItem(at: url) }
        let frame = HDRFrame(width: 2, height: 2, pixels: [.zero, .zero, V3(-1, 0.3, 11), V3(1, 4, 2)])
        try frame.writeEXR(to: url)
        let data = try Data(contentsOf: url)
        let samples = data.suffix(24).withUnsafeBytes { bytes in
            (0..<6).map { Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        XCTAssertEqual(samples, [11, 2, 0.3, 4, -1, 1])
    }
}

private extension D3 {
    var magnitudeSquared: Double { (self * self).sum() }
}
