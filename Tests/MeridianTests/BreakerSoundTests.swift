import XCTest
@testable import Meridian

final class BreakerSoundTests: XCTestCase {
    private func stage(_ center: SIMD2<Double> = SIMD2(0, -4)) -> Game {
        let game = Game(terrain: false)
        game.camera = Camera(position: D3(0, 0.5, 0))
        let wave = Ocean.Breaker(center: center, direction: V2(0, 1), width: 3.45, height: 1.75,
                                 firstTick: 60, duration: 0.9, interval: 720)
        game.environment.ocean = Ocean(windSpeed: 8.4, breakers: [wave])
        return game
    }

    func testStrikePrecedesAerationAndTheDrainFadesByHalf() throws {
        let game = stage()
        // Compare the same propagation medium. At 0.5 m the independent
        // wind sea submerges the receiver on the second repetition.
        game.camera.position.y = 2.2
        func control() throws -> SeaResponse { try XCTUnwrap(SoundScene(game).oceanControl) }
        XCTAssertEqual(try control().impact, .zero)
        game.step(ticks: 69)
        let strike = try control()
        XCTAssertGreaterThan(strike.impact.x, 0.88)
        XCTAssertGreaterThan(strike.impact.x, strike.collapse.x)
        game.step(ticks: 80)
        let wash = try control()
        XCTAssertGreaterThan(wash.collapse.x, 0.94)
        XCTAssertLessThan(wash.impact.x, 0.05)
        game.step(ticks: 21)
        let draining = try control()
        game.step(ticks: 33)
        XCTAssertEqual(try control().collapse.x, draining.collapse.x * 0.5, accuracy: 0.001)
        game.step(ticks: 586)
        XCTAssertEqual(try control().impact.x, strike.impact.x, accuracy: 0.0001)
    }

    func testRepeatingBreakerUsesActualWaveHeightAtTheReceiver() throws {
        let game = stage()
        game.step(ticks: 69)
        XCTAssertNil(game.fluidContact(at: game.camera.position))
        let first = try XCTUnwrap(SoundScene(game).oceanControl)
        game.step(ticks: 720)
        XCTAssertGreaterThan(try XCTUnwrap(game.fluidContact(at: game.camera.position)).depth, 0.05)
        let second = try XCTUnwrap(SoundScene(game).oceanControl)
        XCTAssertLessThan(second.collapse.sum(), first.collapse.sum() * 0.2)
        XCTAssertLessThan(second.impact.sum(), first.impact.sum() * 0.8)
    }

    func testExtendedSourceMovesBetweenEarsAndRespectsDistanceAndSubmersion() throws {
        let game = stage(SIMD2(4, -2))
        game.step(ticks: 69)
        let right = try XCTUnwrap(SoundScene(game).oceanControl)
        XCTAssertGreaterThan(right.impact.y, right.impact.x)
        game.camera.yaw = .pi
        let left = try XCTUnwrap(SoundScene(game).oceanControl)
        XCTAssertGreaterThan(left.impact.x, left.impact.y)
        game.camera.position.y = try XCTUnwrap(game.oceanSample(x: 0, z: 0)).elevation - 0.25
        let below = try XCTUnwrap(SoundScene(game).oceanControl)
        XCTAssertLessThan(below.collapse.sum(), left.collapse.sum() * 0.2)
        game.camera.position = D3(0, 1, 90)
        let far = try XCTUnwrap(SoundScene(game).oceanControl)
        XCTAssertEqual(far.impact, .zero)
        XCTAssertEqual(far.collapse, .zero)
    }

    func testAmbienceMixOwnsBreakerAndBlockSizeDoesNotChangeWaveform() throws {
        let game = stage()
        game.step(ticks: 69)
        var whole = GameSound(), split = GameSound()
        whole.update(game)
        split.update(game)
        let wet = whole.render(frames: 4800)
        XCTAssertEqual(wet, split.render(frames: 1837) + split.render(frames: 2963))
        XCTAssertGreaterThan(wet.map(abs).max() ?? 0, 0.04)
        game.environment.soundMix = SoundMix(ambience: 0)
        var silent = GameSound()
        silent.update(game)
        XCTAssertTrue(silent.render(frames: 4800).allSatisfy { $0 == 0 })
        game.environment.ocean = Ocean()
        XCTAssertNil(SoundScene(game).oceanControl)
        game.environment.ocean = nil
        XCTAssertNil(SoundScene(game).oceanControl)
    }
}
