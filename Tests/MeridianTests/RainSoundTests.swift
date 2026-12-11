import XCTest
@testable import Meridian

final class RainSoundTests: XCTestCase {
    private func game() -> Game {
        let game = Game(terrain: false)
        game.camera = Camera(position: .zero)
        game.environment.weather = Weather(rain: 1)
        return game
    }

    private func surface(_ name: String, _ type: FootstepSurface, height: Double) -> Entity {
        Entity(id: name, position: D3(0, height, 0), scale: V3(4, 0.2, 4), solid: true, surface: type)
    }

    func testClosestRainSurfaceColorsTheMixWhileShelterStillAttenuatesIt() throws {
        let scene = game()
        let open = SoundScene(scene)
        XCTAssertEqual(open.rainTone, RainTone.open)
        try scene.upsert(surface("deck", .wood, height: -1.7))
        let onDeck = SoundScene(scene)
        XCTAssertEqual(onDeck.rain, 1)
        XCTAssertLessThan(onDeck.rainTone.x, open.rainTone.x)
        try scene.upsert(surface("roof", .metal, height: 1.5))
        let underRoof = SoundScene(scene)
        XCTAssertEqual(underRoof.rain, 0.22, accuracy: 0.0001)
        XCTAssertGreaterThan(underRoof.rainTone.x, open.rainTone.x)
        scene.environment.weather?.wetness = 1
        XCTAssertLessThan(SoundScene(scene).rainTone.x, underRoof.rainTone.x)
        try scene.upsert(surface("roof", .metal, height: 8))
        XCTAssertEqual(SoundScene(scene).rainTone, RainTone.open)
        XCTAssertTrue(scene.remove("roof"))
        scene.environment.ocean = Ocean(level: -0.75, height: 0)
        XCTAssertEqual(SoundScene(scene).rainTone, RainTone.open)
    }

    func testMetalIsBrighterThanRubberAtMatchedPowerAndIndependentOfBlocks() throws {
        func response(_ type: FootstepSurface) throws -> (power: Double, brightness: Double) {
            let scene = game()
            try scene.upsert(surface("floor", type, height: -1.1))
            var mixer = GameSound()
            mixer.update(scene)
            var split = mixer
            // Compare stationary power over several seconds. The softer
            // material has a much longer correlation time than the metal.
            let frames = 144_000
            let samples = mixer.render(frames: frames)
            XCTAssertEqual(samples, split.render(frames: 845) + split.render(frames: frames - 845))
            var power = 0.0, difference = 0.0
            for i in 48_000..<samples.count {
                let sample = Double(samples[i]), delta = sample - Double(samples[i-2])
                power += sample * sample
                difference += delta * delta
            }
            XCTAssertGreaterThan(power, 0)
            return (power, difference / power)
        }
        let metal = try response(.metal), rubber = try response(.rubber)
        XCTAssertGreaterThan(metal.brightness, 2 * rubber.brightness)
        XCTAssertEqual(metal.power / rubber.power, 1, accuracy: 0.06)
    }
}
