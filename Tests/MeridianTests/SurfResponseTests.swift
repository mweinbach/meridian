import XCTest
@testable import Meridian

final class SurfResponseTests: XCTestCase {
    private let wave = Ocean.Breaker(center: .zero, direction: V2(0, 1), width: 3.1, height: 1.45,
                                     firstTick: 60, duration: 1.06, interval: 720, seed: 91)

    private func scene(surface: FootstepSurface = .stone, height: Double = 0.47,
                       x: Double = 0, width: Float = 2.8) throws -> Game {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0, breakers: [wave])
        game.camera = Camera(position: D3(0, 1.5, 4))
        try game.upsert(Entity(id: "Shelf", position: D3(x, height-0.34, 0.36), scale: V3(width,0.68,1.88),
                               surface: surface))
        return game
    }

    func testFlatShelfReceivesAdmittedKineticEnergyAndNoFreeFallEnergy() throws {
        let game = try scene(height: -0.01)
        let bed = try XCTUnwrap(game.breakerBeds[0])
        let source = BreakerAcoustics(bed)
        let first = try XCTUnwrap(bed.deposits.map(\.delay).min())
        XCTAssertNil(source.sample(age: first - 0.02))
        // A smoothstep integrated from 0 to 1 has mean 0.5.
        let pulseArea = (0.19/2 + (0.31-0.19) + (1-0.31)/2) * Double(wave.duration)
        let expected = bed.deposits.reduce(0.0) { sum, d in
            let mass = Double(bed.waterDensity * bed.cell * bed.cell * d.rate) * pulseArea
            return sum + 0.5 * mass * Double((d.speed*d.speed + d.lateral*d.lateral) * d.foam)
        }
        let actual = (0..<240).reduce(0.0) { total, tick in
            total + Double(source.sample(age: Float(tick)/60)?.power ?? 0) / 60
        }
        XCTAssertGreaterThan(expected, 0)
        XCTAssertEqual(actual, expected, accuracy: 0.001 * expected)
    }

    func testGeometryAndMaterialControlTheTimingAndPositionOfTheSplash() throws {
        let east = try scene(x: 0.8, width: 1.15)
        let west = try scene(x: -0.8, width: 1.15)
        let soft = try scene(surface: .rubber, x: 0.8, width: 1.15)
        let a = BreakerAcoustics(try XCTUnwrap(east.breakerBeds[0]))
        let b = BreakerAcoustics(try XCTUnwrap(soft.breakerBeds[0]))
        let peak = try XCTUnwrap((0..<240).max {
            (a.sample(age: Float($0)/60)?.power ?? 0) < (a.sample(age: Float($1)/60)?.power ?? 0)
        })
        let t = Float(peak)/60
        let rock = try XCTUnwrap(a.sample(age: t))
        XCTAssertGreaterThan(peak, 20)
        XCTAssertGreaterThan(rock.center.x, 0.2)
        XCTAssertGreaterThan(rock.power, try XCTUnwrap(b.sample(age: t)).power)
        for game in [east, west] { game.step(ticks: wave.firstTick + peak) }
        let left = try XCTUnwrap(SoundScene(west).oceanControl)
        let right = try XCTUnwrap(SoundScene(east).oceanControl)
        XCTAssertGreaterThan(left.collapse.x, left.collapse.y)
        XCTAssertGreaterThan(right.collapse.y, right.collapse.x)
        XCTAssertNil(a.sample(age: 9))
    }

    func testReturningWaterContinuesAfterTheLastInjectionAndScalesWithMass() throws {
        let game = try scene()
        let bed = try XCTUnwrap(game.breakerBeds[0])
        let last = try XCTUnwrap(bed.deposits.map(\.delay).max()) + wave.duration + 0.03
        let landing = try XCTUnwrap(BreakerAcoustics(bed).sample(age: last))
        XCTAssertGreaterThan(landing.power, 0)
        XCTAssertEqual(landing.center.y, 0, accuracy: 0.0001)
        XCTAssertGreaterThan(landing.center.z, 1.25)
        game.physics.waterDensity *= 2
        let heavy = try XCTUnwrap(game.breakerBeds[0])
        let second = try XCTUnwrap(BreakerAcoustics(heavy).sample(age: last))
        XCTAssertEqual(second.power, 2 * landing.power, accuracy: 0.001)
        XCTAssertEqual(second.center, landing.center)
    }

    func testDistantWaveSkipsAudioCacheAndRenderingDoesNotChangeSound() throws {
        let game = try scene()
        game.step(ticks: wave.firstTick + 70)
        let offline = try game.fork()
        game.camera.position.z = 1_000
        let far = try XCTUnwrap(SoundScene(game).oceanControl)
        XCTAssertEqual(far.impact, .zero)
        XCTAssertNil(game.breakerBeds[0]?.acoustic)
        game.camera = offline.camera
        _ = game.oceanSample(x: 0, z: 0.36, includeContact: true)
        XCTAssertFalse(game.breakerStates.isEmpty)
        var sampled = GameSound(), clean = GameSound()
        sampled.update(game)
        clean.update(offline)
        XCTAssertEqual(sampled.render(frames: 3200), clean.render(frames: 975) + clean.render(frames: 2225))
        XCTAssertTrue(offline.breakerStates.isEmpty)
        XCTAssertNotNil(offline.breakerBeds[0]?.acoustic)
        offline.physics.waterDensity = 600
        XCTAssertNil(offline.breakerBeds[0]?.acoustic)
    }

    func testGravityScalesRainAndSurfWithoutChangingAuthoredWeather() throws {
        let game = try scene()
        game.environment.weather = Weather(rain: 0.8)
        let baseline = SoundScene(game)
        game.physics.gravity = WorldPhysics.standardGravity / 4
        let light = SoundScene(game)
        XCTAssertEqual(light.rain, baseline.rain / 2, accuracy: 0.0001)
        XCTAssertEqual(light.surf, baseline.surf / 2, accuracy: 0.0001)
        game.physics.gravity = 0
        game.step(ticks: wave.firstTick + 10)
        let still = SoundScene(game)
        XCTAssertEqual(still.rain, 0)
        XCTAssertEqual(still.surf, 0)
        XCTAssertEqual(still.oceanControl?.impact, .zero)
        XCTAssertEqual(game.environment.weather?.rain, 0.8)
    }
}
