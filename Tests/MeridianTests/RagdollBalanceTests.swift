import XCTest
@testable import Meridian

final class RagdollBalanceTests: XCTestCase {
    private func stage(at position: D3 = .zero) throws -> Game {
        let game = try RagdollTests.stage(at: position)
        try game.updateRagdoll("hero") { ragdoll in
            ragdoll.weight = 1
            ragdoll.balance = .init()
        }
        return game
    }

    private func state(_ game: Game) throws -> Ragdoll.BalanceState {
        try XCTUnwrap(game.ragdollState("hero")?.balance)
    }

    func testSolverCollisionTransfersMomentumOnceWithoutReplayingTheStrike() throws {
        let game = try stage()
        try game.updateRagdoll("hero") { $0.balance?.fallSpeed = 0.3 }
        game.step(ticks: 20)
        try game.upsert(Entity(id: "ball", mesh: "sphere", position: D3(0, 1.25, 1.2), scale: V3(repeating: 0.3),
                               velocity: D3(0, 0, -9), body: Body(mass: 12, restitution: 0, shape: .sphere)))
        var observed = false
        for _ in 0..<18 {
            game.step()
            let sample = try state(game)
            if sample.contactHit.z < -0.3 {
                let fork = try game.fork()
                game.step()
                fork.step()
                XCTAssertEqual(try state(game).phase, .falling)
                XCTAssertLessThan(try state(game).impact.z, -0.3)
                XCTAssertEqual(try game.save(), try fork.save())
                observed = true
                break
            }
        }
        XCTAssertTrue(observed, "the physical ball should load the torso")
    }

    func testTwoBoneCustomSupportAndRepeatedDrivesHaveBoundedEnergy() throws {
        let game = try RigFixture.game()
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        let skeleton = RagdollDescription(bones: [.init("upper"), .init("lower")], mass: 8)
        let built = try game.buildRagdoll("hero", skeleton, weight: 1, balance: .init(feet: ["upper"]))
        let clone = try game.fork()
        var grounded = false
        for tick in 0..<240 {
            if tick % 60 == 12 {
                let impulse = D3(tick % 120 == 12 ? 1 : -1, 0, 0)
                for copy in [game, clone] {
                    try copy.updateRagdoll("hero") { $0.hit = .init("lower", impulse: impulse) }
                }
            }
            game.step()
            clone.step()
            if try state(game).planted == ["upper"] { grounded = true }
            let parts = try built.bones.map { try XCTUnwrap(game.bodyReport($0.body)) }
            let energy = parts.reduce(0.0) { $0 + $1.kineticEnergy }
            XCTAssertTrue(energy.isFinite)
            XCTAssertLessThan(energy, 8 * game.physics.gravity * 3, "unbounded work at tick \(tick)")
            if tick % 60 == 59 { XCTAssertEqual(try game.save(), try clone.save()) }
        }
        XCTAssertTrue(grounded)
    }

    func testSignedImpulseIsSpentOnceAndSmallPushRegainsStance() throws {
        let game = try stage()
        game.step(ticks: 16)
        XCTAssertFalse(try state(game).planted.isEmpty)
        let hips = try XCTUnwrap(game.ragdolls["hero"]?.bones.first)
        for direction in [D3(1, 0, 0), D3(-1, 0, 0), D3(0, 0, 1), D3(0, 0, -1)] {
            let copy = try game.fork()
            try copy.updateRagdoll("hero") { $0.hit = .init(hips.joint, impulse: direction * 15) }
            copy.step()
            let response = try state(copy)
            XCTAssertEqual(response.phase, .staggering)
            XCTAssertEqual(response.impact.projected(on: direction), 15 / 70.0, accuracy: 0.001)
            XCTAssertGreaterThan(response.velocity.projected(on: direction), 0)
            XCTAssertNil(copy.ragdolls["hero"]?.hit)
            copy.step(ticks: 60)
            XCTAssertEqual(try state(copy).phase, .standing)
            XCTAssertGreaterThan(try XCTUnwrap(copy.entities[hips.body]).position.y, 0.65)
            XCTAssertEqual(copy.ragdollState("hero")?.weight, 1)
        }
        try game.applyImpulse(D3(0, 0, -125), to: hips.body)
        game.step()
        XCTAssertEqual(try state(game).phase, .falling)
        XCTAssertLessThan(try state(game).impact.z, -1.6)
        XCTAssertTrue(try XCTUnwrap(game.ragdollState("hero")).bones.allSatisfy(\.simulated))
    }

    func testInclineReadsContactPlaneAndProjectedMassCenter() throws {
        let game = try stage(at: D3(0, 0.05, 0))
        var floor = try XCTUnwrap(game.entities["floor"])
        floor.rotation = Quaternion(pitch: 0, yaw: 0, roll: 0.09)
        try game.upsert(floor)
        var loaded = false
        for _ in 0..<60 {
            game.step()
            let sample = try state(game)
            if let up = sample.normal, let point = sample.support, !sample.planted.isEmpty {
                XCTAssertEqual(up.x, -sin(0.09), accuracy: 0.04)
                XCTAssertEqual(point.y, tan(0.09) * point.x, accuracy: 0.025)
                XCTAssertEqual(sample.center, game.ragdollMassCenter(try XCTUnwrap(game.ragdolls["hero"])).position)
                loaded = true
            }
        }
        XCTAssertTrue(loaded)
        XCTAssertGreaterThan(try state(game).center.y, 0.55)
    }

    func testUnsupportedDropGetsNoLiftAndRemainsDynamic() throws {
        let game = try stage(at: D3(0, 8, 0))
        game.step(ticks: 24)
        let sample = try state(game)
        XCTAssertEqual(sample.phase, .falling)
        XCTAssertTrue(sample.planted.isEmpty)
        XCTAssertNil(sample.normal)
        XCTAssertNil(sample.support)
        XCTAssertLessThan(sample.velocity.y, -3.5)
        XCTAssertEqual(sample.quietTicks, 0)
        XCTAssertTrue(try XCTUnwrap(game.ragdollState("hero")).bones.allSatisfy(\.simulated))
    }

    func testRestGateSelectsOppositeGetUpPathsAndLatchesTheHeading() {
        let settings = Ragdoll.Balance(settleTicks: 4, riseTicks: 45)
        for up in [false, true] {
            let pitch = up ? -Double.pi / 2 : Double.pi / 2
            let turn = Quaternion(pitch: pitch, yaw: 0.72, roll: 0)
            var sample = Ragdoll.BalanceState()
            sample.support = D3(3, 1.25, -2)
            sample.normal = D3(0, 1, 0)
            sample.enter(.down)
            for _ in 0..<3 { sample.advance(settings, hit: .zero, frame: turn, spin: 0, yaw: 0) }
            XCTAssertEqual(sample.phase, .down)
            sample.advance(settings, hit: .zero, frame: turn, spin: 0, yaw: 0)
            XCTAssertEqual(sample.phase, .rising)
            XCTAssertEqual(sample.side, up ? .faceUp : .faceDown)
            XCTAssertEqual(sample.heading ?? 0, 0.72, accuracy: 1e-6)
            sample.planted = ["foot"]
            for _ in 0..<44 { sample.advance(settings, hit: .zero, frame: .identity, spin: 0, yaw: 0) }
            XCTAssertEqual(sample.phase, .rising)
            XCTAssertEqual(sample.heading ?? 0, 0.72, accuracy: 1e-6)
            sample.advance(settings, hit: .zero, frame: .identity, spin: 0, yaw: 0)
            XCTAssertEqual(sample.phase, .standing)
        }
    }

    func testLyingRigRecoversOnTheBodiesWithoutAWeightFadeOrTeleport() throws {
        let game = try stage()
        try game.updateRagdoll("hero") { $0.balance?.recovery = .stayDown }
        game.step(ticks: 150)
        let pelvis = try XCTUnwrap(game.ragdolls["hero"]?.bones.first?.body)
        let down = try XCTUnwrap(game.entities[pelvis]).position
        XCTAssertLessThan(down.y, 0.45)
        try game.updateRagdoll("hero") { $0.balance?.recovery = .automatic }
        var previous = down
        var began = false
        var resumed: Game?
        for _ in 0..<240 {
            game.step()
            let part = try XCTUnwrap(game.entities[pelvis])
            XCTAssertEqual(part.body?.kind, .dynamic)
            XCTAssertEqual(game.ragdollState("hero")?.weight, 1)
            XCTAssertLessThan((part.position - previous).norm, 0.15)
            XCTAssertLessThan(part.velocity.norm, 8)
            previous = part.position
            let snapshot = try state(game)
            if snapshot.phase == .rising {
                began = true
                if snapshot.ticks == 12 && resumed == nil {
                    let copy = Game(terrain: false)
                    try copy.load(game.save(), assetRoot: RagdollTests.models)
                    XCTAssertEqual(try state(copy), snapshot)
                    resumed = copy
                } else { resumed?.step() }
            } else { resumed?.step() }
            if began, try state(game).phase == .standing { break }
        }
        XCTAssertTrue(began)
        XCTAssertEqual(try XCTUnwrap(resumed).save(), try game.save())
        XCTAssertEqual(try state(game).phase, .standing)
        XCTAssertGreaterThan(previous.y, 0.65)
        let actor = try XCTUnwrap(game.entities["hero"])
        XCTAssertEqual(actor.position.y, 0, accuracy: 0.08)
        XCTAssertLessThan(hypot(previous.x - actor.position.x, previous.z - actor.position.z), 0.25)
    }

    func testStrikeSupportTimersAndGetUpSurviveSnapshotAndNonSequentialSeek() throws {
        let game = try stage()
        let hips = try XCTUnwrap(game.ragdolls["hero"]?.bones.first)
        try game.updateRagdoll("hero") { $0.hit = .init(hips.joint, impulse: D3(0, 0, 24)) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("balance-\(UUID().uuidString).mcache")
        defer { try? FileManager.default.removeItem(at: url) }
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 28, to: url,
                                 options: SimulationBakeOptions(floatBits: nil, keyInterval: 6))
        let player = try SimulationCachePlayer(url: url, scene: game)
        var frames = [try game.save()]
        for _ in 1...27 { game.step(); frames.append(try game.save()) }
        for frame in [25, 3, 0, 16, 27] {
            XCTAssertEqual(try player.seek(frame).save(), frames[frame])
        }
        let copy = Game(terrain: false)
        try copy.load(frames[3], assetRoot: RagdollTests.models)
        copy.step(ticks: 24)
        XCTAssertEqual(try copy.save(), frames[27])
        let resumed = try player.seek(11).fork()
        resumed.step(ticks: 16)
        XCTAssertEqual(try resumed.save(), frames[27])
    }

    func testAnimatorOverridesAndInvalidEditsLeavePassiveScenesIntact() throws {
        let game = try RagdollTests.stage()
        let original = try game.save()
        XCTAssertThrowsError(try game.updateRagdoll("hero") { $0.balance = .init(feet: ["absent"]) })
        XCTAssertThrowsError(try game.updateRagdoll("hero") { $0.balance = .init(riseTicks: 0) })
        XCTAssertThrowsError(try game.updateRagdoll("hero") { $0.hit = .init("absent", impulse: .zero) })
        XCTAssertEqual(try game.save(), original)
        try game.updateRagdoll("hero") { $0.balance = .init(); $0.weight = 1; $0.bones[0].mode = .animated }
        game.step(ticks: 3)
        XCTAssertNil(game.ragdollState("hero")?.balance)
        XCTAssertEqual(game.ragdollState("hero")?.bones.first?.simulated, false)
        try game.updateRagdoll("hero") { $0.bones[0].mode = nil }
        game.step(ticks: 4)
        XCTAssertNotNil(game.ragdollState("hero")?.balance)
        try game.updateRagdoll("hero") { $0.balance = nil }
        XCTAssertNil(game.ragdolls["hero"]?.controller)
        XCTAssertNil(game.ragdolls["hero"]?.balance)
    }
}
