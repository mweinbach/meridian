import XCTest
@testable import Meridian

final class FractureReplayTests: XCTestCase {
    /// The camera sees the marked cube end-on. Player impact delivers 2.5 J
    /// at its front face. No hand-authored solver rows or damage history.
    func testImpactKeysRestartAndSavedMidFatigueContinueExactly() throws {
        let game = Game(seed: 73, terrain: false)
        game.physics.gravity = 0
        game.camera = Camera(position: D3(0, 3, 0))
        let whereHeld = D3(0, 3, -2.5)
        var panel = Entity(id: "panel", position: D3(0, 3, -3))
        panel.body = Body(mass: 2)
        try game.upsert(panel)
        var clip = try game.joint(.fixed, a: panel.id, anchor: whereHeld)
        clip.breakForce = 1e4
        clip.bond = BondMaterial(endurance: 0.25, yieldPoint: 0.9, fatigueRate: 20, impactEnergy: 3.125)
        try game.setBodyJoint(clip, named: "clip")
        let replay = GameReplay(duration: 48, keys: [2, 10, 18, 26].map { .init(tick: $0, action: .impact) })
        try game.markLevelStart()
        try game.playReplay(replay)
        game.step(ticks: 6)
        let first = try XCTUnwrap(game.bodyJoints["clip"]?.bondDamage)
        XCTAssertGreaterThan(first.fatigue, 0)
        XCTAssertFalse(first.failed)
        let continuation = Game(terrain: false)
        try continuation.load(game.save())
        var failures = [Int]()
        for _ in 6..<48 {
            game.step()
            continuation.step()
            if game.brokenJoints == ["clip"] { failures.append(game.tick) }
            XCTAssertEqual(game.brokenJoints, continuation.brokenJoints)
            XCTAssertEqual(game.bodyJoints, continuation.bodyJoints)
        }
        XCTAssertEqual(failures, [11])
        XCTAssertEqual(game.bodyJoints["clip"]?.bondDamage?.cause, .fatigue)
        let final = try game.save()
        XCTAssertEqual(final, try continuation.save())
        XCTAssertTrue(game.playAgain())
        XCTAssertEqual(game.tick, 0)
        XCTAssertNil(game.bodyJoints["clip"]?.bondDamage)
        try game.playReplay(replay)
        game.step(ticks: replay.duration)
        XCTAssertEqual(try game.save(), final)
    }

    func testPendingPulseAndCracksSurviveAnOrdinaryDocument() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        var deck = Entity(id: "deck", position: .zero)
        deck.body = Body(mass: 1)
        try game.upsert(deck)
        var pin = Joint(.fixed, a: "deck", breakForce: 100)
        pin.bond = BondMaterial(impactEnergy: 10)
        try game.setBodyJoint(pin, named: "pin")
        try game.damage(at: .zero, radius: 1, energy: 6)
        let pending = try game.save()
        let loaded = Game(terrain: false)
        try loaded.load(pending)
        game.step()
        loaded.step()
        XCTAssertGreaterThan(try XCTUnwrap(loaded.bodyJoints["pin"]?.bondDamage).fatigue, 0)
        XCTAssertEqual(try game.save(), try loaded.save())
        try loaded.resetBond(named: "pin")
        XCTAssertNil(loaded.bodyJoints["pin"]?.bondDamage)
        let legacy = try JSONDecoder().decode(Joint.self, from: Data(#"{"kind":"fixed","a":"deck","breakForce":100}"#.utf8))
        XCTAssertNil(legacy.bond)
        XCTAssertNil(legacy.bondDamage)
    }
}
