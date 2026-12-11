import XCTest
@testable import Meridian

final class WaterWorkTests: XCTestCase {
    func testSameAccelerationAcrossAGapCanStrikeButSteadyPressureDoesNotBounce() throws {
        func trial(height: Double) throws -> Game {
            let game = Game(terrain: false)
            game.physics = WorldPhysics(gravity: 90, substeps: 1)
            try game.upsert(Entity(id: "Floor", position: D3(0,-0.1,0), scale: V3(2,0.2,2), solid: true))
            try game.upsert(Entity(id: "Ball", position: D3(0,height,0), scale: V3(repeating: 0.2),
                                   body: Body(restitution: 0.65, shape: .sphere)))
            game.step()
            return game
        }
        let resting = try trial(height: 0.1), arriving = try trial(height: 0.11)
        XCTAssertEqual(try XCTUnwrap(resting.entities["Ball"]).velocity.y, 0, accuracy: 1e-6)
        XCTAssertTrue(resting.contactSoundEvents.isEmpty)
        XCTAssertGreaterThan(try XCTUnwrap(arriving.entities["Ball"]).velocity.y, 0.01)
        XCTAssertGreaterThan(try XCTUnwrap(arriving.contactSoundEvents.first).excitation.impactEnergy, 0.1)
    }

    func testBuoyancyCanSupportAStaticLoadWithoutRepeatedStrikes() throws {
        for steps in [1,4,12] {
            let game = Game(terrain: false)
            game.environment.ocean = Ocean(level: 1, height: 0, windSpeed: 0)
            game.physics.substeps = steps
            try game.upsert(Entity(id: "Roof", position: D3(0,0.2,0), scale: V3(2,0.2,2), solid: true, surface: .metal))
            var float = Entity(id: "Float", position: .zero, scale: V3(repeating: 0.2),
                               body: Body(mass: 1, shape: .sphere, displacement: 1, waterDrag: 0))
            try game.upsert(float)
            for _ in 0..<16 {
                game.step()
                let row = try XCTUnwrap(game.contacts.first)
                XCTAssertGreaterThan(row.impulse, 0.45)
                XCTAssertEqual(row.impactImpulse, 0)
                XCTAssertEqual(row.impactEnergy, 0)
                XCTAssertTrue(game.contactSoundEvents.isEmpty)
            }
            // Release it below the roof. This time there is a true impact.
            float.position.y = -0.31
            try game.upsert(float)
            for _ in 0..<14 where game.contactSoundEvents.isEmpty { game.step() }
            XCTAssertGreaterThan(try XCTUnwrap(game.contactSoundEvents.first).excitation.impactEnergy, 0.1)
        }
    }
    private func moving(_ velocity: D3, drag: Float = 1, basin: Bool = false) throws -> Game {
        let game = Game(terrain: false)
        game.usesRecordedAudio = false
        game.physics.gravity = 0
        game.camera = Camera(position: D3(0, 1, 2))
        game.environment.soundMix = SoundMix(ambience: 0, interface: 0)
        if basin {
            var container = Entity(id: "tank", position: D3(0, -1, 0))
            container.basin = BasinSettings(columns: 32, rows: 32, cellSize: 0.08, level: 1, friction: 0)
            try game.upsert(container)
        } else {
            game.environment.ocean = Ocean(height: 0, spray: 0, windSpeed: 0)
        }
        var hull = Entity(id: "load", position: .zero, scale: V3(repeating: 0.5), velocity: velocity,
                          body: Body(mass: 30, shape: .sphere, displacement: 1, waterDrag: drag))
        hull.physicalMaterial = "wood"
        try game.upsert(hull)
        return game
    }

    func testAcceptedOceanDragMatchesLostKineticEnergyWithSprayOff() throws {
        for substeps in [1, 4, 16] {
            let game = try moving(D3(4,0,0))
            game.physics.substeps = substeps
            let initial = try XCTUnwrap(game.bodyReport("load"))
            game.step()
            let body = try XCTUnwrap(game.bodyReport("load"))
            let response = try XCTUnwrap(game.fluidRadiation("load"))
            XCTAssertEqual(response.power * Game.timeStep, initial.kineticEnergy - body.kineticEnergy, accuracy: 1e-6)
            XCTAssertGreaterThan(response.power, 0)
            XCTAssertGreaterThan(response.coupling, 0)
            XCTAssertEqual(response.point.y, -3.0 / 32, accuracy: 1e-7)
            XCTAssertEqual(try game.fork().fluidRadiation("load"), response)
            XCTAssertTrue(game.oceanSpray.isEmpty)
            XCTAssertFalse(SoundScene(game).fluids.isEmpty)
        }
    }

    func testWaterReactionAndDissipationDoNotSpendTheSameEnergy() throws {
        for velocity in [D3(3, 0, 0), D3(0, -3, 0), D3(1.5, -1, 0.8)] {
            let game = try moving(velocity, basin: true)
            let initial = try XCTUnwrap(game.bodyReport("load")).kineticEnergy
            game.step()
            let loss = try XCTUnwrap(game.dragWork["load"]).energy
            let hydro = try XCTUnwrap(game.basinReport("tank"))
            let flow = try XCTUnwrap(game.basinState("tank"))
            let final = try XCTUnwrap(game.bodyReport("load")).kineticEnergy
            XCTAssertGreaterThan(hydro.energy, 0)
            XCTAssertGreaterThan(loss, 0)
            XCTAssertEqual(loss + hydro.energy + (flow.dissipatedEnergy ?? 0) + final, initial, accuracy: 1e-4)
        }
    }

    func testStaticWaterAndZeroDragHaveNoMechanicalSource() throws {
        for game in [try moving(.zero), try moving(D3(3,0,0), drag: 0)] {
            game.step(ticks: 3)
            XCTAssertNil(game.fluidRadiation("load"))
            XCTAssertTrue(SoundScene(game).fluids.isEmpty)
        }
    }

    func testSoloChangesMonitoringWithoutChangingMechanicsOrLoadingClips() throws {
        let game = try moving(D3(4,0,0), basin: true)
        try game.upsert(Entity(id: "idle", position: D3(1,1,1)))
        game.environment.weather = Weather(wind: V3(2,0,1), rain: 1)
        game.usesRecordedAudio = true
        let saved = try game.save()
        func solo(_ id: String) throws -> [V2] {
            try AudioClip(wave: GameSound.preview(game, frames: 12_000, simulating: Input(), solo: id)).frames
        }
        let drag = try solo("load")
        let tank = try solo("tank")
        XCTAssertNotEqual(drag, tank)
        XCTAssertTrue(drag.contains { $0 != .zero })
        XCTAssertTrue(tank.contains { $0 != .zero })
        XCTAssertTrue(try solo("idle").allSatisfy { $0 == .zero })
        XCTAssertThrowsError(try solo("missing"))
        XCTAssertEqual(try game.save(), saved)
        XCTAssertTrue(game.usesRecordedAudio)
    }

    func testContactWorkIsPartitionedEvenUnderExtremeFilmSpeed() {
        let pad = ContactRadiator(.preset(.rubber), size: V3(repeating: 0.1), radius: 0.05)
        let plate = ContactRadiator(.preset(.metal), size: V3(1,0.1,1))
        for speed in [0.0, 0.25, 50] {
            let hit = ContactExcitation(pad, plate, effectiveMass: 1, closingSpeed: 1, impactEnergy: 0.3,
                                        frictionWork: 0.04, rollingWork: 0.01, waterDepth: 0.03,
                                        waterVelocity: D3(0,-speed,0))
            XCTAssertEqual(hit.solidWork + hit.waterWork, 0.35, accuracy: 1e-10)
            XCTAssertEqual(0.5 * hit.waterImpulse.projected(on: hit.waterVelocity), hit.waterWork, accuracy: 1e-10)
            XCTAssertGreaterThanOrEqual(hit.solidWork, 0)
            if speed == 50 { XCTAssertEqual(hit.solidWork, 0) }
        }
    }

    func testContinuousSlipKeepsOneDelayedVoiceAndIndependentEarArrivals() throws {
        let game = Game(terrain: false)
        let path = try XCTUnwrap(ContactArrival(point: D3(10, 0, 0), game: game, camera: Camera(position: .zero),
                                               near: 1, reach: 60))
        let pad = ContactRadiator(.preset(.wood), size: V3(0.7, 0.012, 0.4))
        let excitation = ContactExcitation(pad, pad, effectiveMass: 1, closingSpeed: 0,
                                           normalImpulse: 2, tangentSpeed: 2, frictionWork: 0.03)
        var voices = ContactVoices(limit: 8)
        var left: Int?, right: Int?
        for interval in 0..<10 {
            let pair = interval.isMultiple(of: 2) ? ContactVoices.Pair(a: "A", b: "B") : .init(a: "B", b: "A")
            voices.trigger(excitation, arrival: path, seed: UInt64(interval), pair: pair)
            for j in 0..<800 {
                let sample = voices.sample()
                if sample.x != 0 && left == nil { left = interval * 800 + j }
                if sample.y != 0 && right == nil { right = interval * 800 + j }
            }
        }
        XCTAssertEqual(right, path.delay)
        XCTAssertEqual(try XCTUnwrap(left) - XCTUnwrap(right), Int(path.interaural))
        for _ in 0...path.delay { _ = voices.sample() }
        XCTAssertEqual(voices.count, 1)
    }
}
