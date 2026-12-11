import Foundation
import XCTest
@testable import Meridian

final class EnvironmentPresetTests: XCTestCase {
    func testEquivalentPresetNamesCannotTrapTheWeatherKey() throws {
        let game = Game(terrain: false)
        try game.storeEnvironment(as: "Cloudy")
        try game.storeEnvironment(as: "Dull")
        game.environment.weather = Weather(rain: 0.9)
        try game.storeEnvironment(as: "Rain")
        XCTAssertEqual(game.nextEnvironment(), "Cloudy")
        XCTAssertEqual(game.nextEnvironment(), "Rain")
        XCTAssertEqual(game.nextEnvironment(), "Cloudy")
        XCTAssertEqual(game.environmentPresets.count, 3)
    }

    func testChangingConditionsPreservesPlaybackAndResetsSurfaceFilm() throws {
        let game = Game(terrain: false)
        let camera = CameraKey(tick: 0, position: D3(0, 2, 3), lens: CameraLens(fStop: 4, shadowRadius: 1.4))
        try game.setCutscene(Cutscene(duration: 150, cameras: [camera]), named: "Watch")
        try game.playCutscene("Watch")
        XCTAssertNil(game.nextEnvironment())
        game.environment.shadowRadius = 6
        game.environment.effects = SceneEffects(farShadowRadius: 39)
        try game.storeEnvironment(as: "Clear")
        game.environment.weather = Weather(wind: V3(2, 0, 4), rain: 1)
        game.environment.weatherSystem = WeatherSystem(soakSeconds: 6)
        try game.storeEnvironment(as: "Storm")
        game.step(ticks: 34)
        XCTAssertGreaterThan(game.surfaceWater, 0)
        let clock = game.playback
        let copy = Game(terrain: false)
        try copy.load(game.save())
        XCTAssertEqual(copy.currentPreset, "Storm")
        XCTAssertEqual(copy.environmentPresets, game.environmentPresets)
        XCTAssertEqual(copy.nextEnvironment(), "Clear")
        XCTAssertEqual(copy.surfaceWater, 0)
        XCTAssertEqual(copy.tick, 34)
        XCTAssertEqual(copy.playback, clock)
        XCTAssertEqual(copy.scene().shadowRadius, 1.4)
        XCTAssertEqual(copy.scene().effects?.farShadowRadius, 39)
        copy.stopCutscene()
        XCTAssertEqual(copy.scene().shadowRadius, 6)
        XCTAssertEqual(copy.nextEnvironment(), "Storm")
        XCTAssertEqual(copy.environment, game.environment)
        copy.removeEnvironment(named: "Storm")
        XCTAssertNil(copy.currentPreset)
        XCTAssertThrowsError(try copy.applyEnvironment(named: "Storm"))
        XCTAssertThrowsError(try copy.storeEnvironment(as: "  "))
        XCTAssertEqual(copy.environment, game.environment)
    }

    func testPresetReferencesAndCameraLimits() throws {
        let game = Game(terrain: false)
        game.environment.skyLight = SkyLight(map: "Missing")
        XCTAssertThrowsError(try game.storeEnvironment(as: "Cloudy"))
        XCTAssertFalse(SkyLight(map: "sky", horizon: 1.38).isValid)
        XCTAssertFalse(CameraLens(fStop: 1, shadowRadius: -.infinity).isValid)
        XCTAssertFalse(SceneEffects(farShadowRadius: -1).isValid)
        game.environment.skyLight = nil
        try game.storeEnvironment(as: "Sun")
        let older = try game.save()
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: older) as? [String: Any])
        json["environmentPresets"] = ["Sun": ["bad": true]]
        XCTAssertThrowsError(try game.load(JSONSerialization.data(withJSONObject: json)))
        XCTAssertEqual(try game.save(), older)
    }

    func testPreRollIsDeterministicAndDoesNotAdvanceTheShot() throws {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.4, height: 1, segments: 5), as: "Flag")
        var flag = Entity(id: "Cloth", mesh: "Flag", position: D3(0, 3, 0), pitch: .pi / 2)
        flag.cloth = ClothSettings(pins: .left, fabric: FabricSettings(preset: .nylon))
        try game.upsert(flag)
        var basin = Entity(id: "Water", position: .zero)
        basin.liquid = LiquidSettings(size: V3(1, 1, 1), spacing: 0.17)
        try game.upsert(basin)
        game.environment.weather = Weather(wind: V3(4, 0, 1))
        try game.setCutscene(Cutscene(duration: 5, cameras: [CameraKey(tick: 0, position: D3(0, 2, 4))]), named: "Flag")
        try game.playCutscene("Flag")
        let initial = game.liquidStates["Water"]?.positions
        let copy = try game.fork()
        let before = try game.save()
        XCTAssertThrowsError(try game.preRoll(ticks: 0))
        XCTAssertThrowsError(try game.preRoll(ticks: 3601))
        XCTAssertEqual(try game.save(), before)
        try game.preRoll(ticks: 15, liquids: false)
        XCTAssertEqual(game.liquidStates["Water"]?.positions, initial)
        XCTAssertNotEqual(try game.save(), before)
        try game.preRoll(ticks: 10)
        try copy.preRoll(ticks: 15, liquids: false)
        try copy.preRoll(ticks: 10)
        XCTAssertEqual(game.tick, 0)
        XCTAssertEqual(game.playback?.tick, 0)
        XCTAssertNotNil(game.clothMotion["Cloth"])
        XCTAssertNotEqual(game.liquidStates["Water"]?.positions, initial)
        XCTAssertEqual(try game.save(), try copy.save())
    }

    func testCottonTwillTilesAndRetainsItsScatteringUnderRain() throws {
        let recipe = MaterialRecipe(pattern: .cottonTwill, size: 128, seed: 148)
        for i in 0..<32 {
            let u = Float(i) / 32, v = Float(31 - i) / 32
            let a = recipe.texel(u, v), b = recipe.texel(u + 1, v - 1)
            XCTAssertLessThan(length(a.base - b.base), 0.00001)
            XCTAssertEqual(a.roughness, b.roughness, accuracy: 0.00001)
            XCTAssertEqual(a.height, b.height, accuracy: 0.00001)
        }
        let uv = SoftwareUV(uv: .zero, dx: .zero, dy: .zero)
        var shell = SoftwareSurface(Material(roughness: 0.72, kind: .fabric), V3(0, 1, 0), uv)
        var hard = SoftwareSurface(Material(roughness: 0.72), V3(0, 1, 0), uv)
        shell.applyWeather(1)
        hard.applyWeather(1)
        XCTAssertEqual(hard.roughness, 0.17, accuracy: 0.00001)
        XCTAssertEqual(shell.roughness, 0.5184, accuracy: 0.00001)
        XCTAssertLessThan(shell.base.x, 1)
    }
}
