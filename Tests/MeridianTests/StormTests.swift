import XCTest
import Foundation
@_spi(MeridianShaders) @testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class StormTests: XCTestCase {
    private func storm() -> Game {
        let game = Game(terrain: false)
        game.environment.weather = Weather(wind: V3(-2, 0, 0.5), rain: 1)
        game.environment.weatherSystem = WeatherSystem(seed: 59, gustSpeed: 6, gustPeriod: 2.4,
            soakSeconds: 2, drySeconds: 4, cloudCover: 0.5, mist: 0.012,
            lightning: LightningStorm(position: D3(343, 0, 0), firstTick: 10, interval: 370, spread: 65))
        return game
    }

    func testWettingDryingAndGustHistoryAcrossSaveAndSkip() throws {
        let game = storm()
        let wind = game.weatherReport.wind
        game.step(ticks: 60)
        XCTAssertEqual(game.weatherReport.wetness, 0.5, accuracy: 1e-5)
        XCTAssertGreaterThan(length(game.weatherReport.wind - wind), 0.01)
        XCTAssertGreaterThan(game.weatherReport.fogDensity, game.environment.fogDensity)
        XCTAssertGreaterThan(game.weatherReport.cloudCover, 0.5)
        let saved = try game.save(), copy = Game(terrain: false)
        try copy.load(saved)
        copy.step(ticks: 60)
        for _ in 0..<60 { game.step(); _ = game.currentEnvironment }
        XCTAssertEqual(try game.save(), try copy.save())
        XCTAssertEqual(game.currentEnvironment, copy.currentEnvironment)
        XCTAssertEqual(game.weatherReport.wetness, 1, accuracy: 1e-5)
        game.environment.weather?.rain = 0
        game.step(ticks: 60)
        XCTAssertEqual(game.weatherReport.wetness, 0.75, accuracy: 1e-5)
        XCTAssertFalse(game.scene().allDraws.contains { $0.material.isRainStreak })
        game.step(ticks: 181)
        XCTAssertEqual(game.weatherReport.wetness, 0)
        game.environment.weatherSystem = nil
        XCTAssertEqual(game.currentEnvironment, game.environment)
    }

    func testStrikeGeometryAndThunderPropagationThroughARealListener() {
        let game = storm()
        game.environment.weather = Weather()
        game.environment.weatherSystem?.gustSpeed = 0
        game.step(ticks: 9)
        XCTAssertNil(game.weatherReport.strike)
        let before = SoundScene(game)
        XCTAssertNil(before.thunder)
        game.step()
        XCTAssertEqual(game.weatherReport.flash, 1, accuracy: 1e-5)
        XCTAssertEqual(game.weatherReport.thunderTick, 70)
        XCTAssertEqual(game.currentEnvironment.lights.count, 1)
        XCTAssertTrue(game.scene().allDraws.contains { $0.material.emission.z > 10 })
        var sound = GameSound()
        sound.update(game)
        XCTAssertTrue(sound.render(frames: 600).allSatisfy { $0 == 0 })
        game.step(ticks: 59)
        XCTAssertNil(SoundScene(game).thunder)
        XCTAssertEqual(game.weatherReport.flash, 0)
        game.step()
        let arrival = SoundScene(game)
        XCTAssertEqual(arrival.thunder?.arrival, 70)
        XCTAssertGreaterThan(arrival.thunder!.gains.y, arrival.thunder!.gains.x)
        sound.update(arrival)
        var split = sound
        let samples = sound.render(frames: 16000)
        XCTAssertEqual(samples, split.render(frames: 501) + split.render(frames: 15499))
        XCTAssertTrue(samples.allSatisfy { $0.isFinite && abs($0) <= 1 })
        XCTAssertGreaterThan(samples.max()!, 0.025)
        game.step(ticks: 310)
        XCTAssertNotEqual(game.weatherReport.strike?.position, D3(343, 0, 0))
    }

    func testShelterGustAndLightningParametersAreValidated() throws {
        let game = storm()
        try game.upsert(Entity(id: "roof", position: D3(0, 2, 0), scale: V3(10, 0.2, 10), solid: true))
        XCTAssertTrue(game.weatherReport.sheltered)
        game.environment.weatherSystem?.lightning?.interval = 0
        XCTAssertThrowsError(try game.save())
        game.environment.weatherSystem = WeatherSystem(soakSeconds: 0)
        XCTAssertThrowsError(try game.save())
        game.environment.weatherSystem = WeatherSystem(gustSpeed: 70)
        XCTAssertThrowsError(try game.save())
    }

    func testRainOverlayWithLensAndWetShading() throws {
        let game = storm()
        game.camera.lens = CameraLens(fStop: 2.4, focusDistance: 2.2)
        game.environment.effects = SceneEffects(sunAngle: 0.2)
        game.environment.weather?.wetness = 0.85
        try game.upsert(Entity(id: "panel", position: D3(0, 0, -3), scale: V3(4, 4, 0.1)))
        game.step(ticks: 94)
        let scene = game.scene()
        XCTAssertTrue(scene.allDraws.last?.material.isRainStreak == true)
        let settings = try RenderSettings(width: 164, height: 90)
        func valid(_ f: HDRFrame) {
            XCTAssertTrue(f.pixels.allSatisfy { length($0).isFinite })
            XCTAssertGreaterThan(f.pixels.map { length($0) }.max()!, 0.1)
        }
        valid(SoftwareRenderer().render(scene, settings: settings))
        #if canImport(MetalKit)
        if MTLCreateSystemDefaultDevice() != nil {
            valid(try MetalRenderer().render(scene, settings: settings))
            #if compiler(>=6.4) && canImport(MetalFX)
            if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
                valid(try DirectMetalRenderer().render(scene, settings: settings))
            }
            #endif
        }
        #endif
    }
}
