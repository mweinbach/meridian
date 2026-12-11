import Foundation
import XCTest
@testable import Meridian

final class FabricWaterTests: XCTestCase {
    private func sheet(_ fabric: FabricSettings, at y: Double = -1, pitch: Float = 0) throws -> Game {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0)
        try game.modelShape(ShapeRecipe(kind: "plane", segments: 6), as: "panel")
        var panel = Entity(id: "flag", mesh: "panel", position: D3(0, y, 0), pitch: pitch)
        panel.cloth = ClothSettings(collisions: false, fabric: fabric)
        try game.upsert(panel)
        return game
    }

    func testImmersionAddsMassAndAffectsOnlyTheWetInstanceAcrossSaveAndWithdrawal() throws {
        let fabric = FabricSettings(preset: .wool)
        let game = try sheet(fabric)
        game.physics.gravity = 0
        var dry = try XCTUnwrap(game.entities["flag"])
        dry.id = "spare"
        dry.position.y = 4
        try game.upsert(dry)
        game.step(ticks: 60)
        let wet = try XCTUnwrap(game.clothReport("flag"))
        XCTAssertEqual(wet.submergedFraction, 1)
        let s = try XCTUnwrap(wet.saturation)
        XCTAssertGreaterThan(s, 0.85)
        XCTAssertEqual(try XCTUnwrap(wet.wetMass), fabric.arealDensity(at: s), accuracy: 1e-6)
        XCTAssertEqual(game.clothReport("spare")?.saturation, 0)
        let damp = try XCTUnwrap(game.draws(for: XCTUnwrap(game.entities["flag"])).first?.material)
        let clean = try XCTUnwrap(game.draws(for: dry).first?.material)
        XCTAssertLessThan(damp.color.x, clean.color.x)
        XCTAssertLessThan(damp.roughness, clean.roughness)
        XCTAssertEqual(clean.color, dry.color)

        game.environment.ocean = nil
        game.step()
        XCTAssertEqual(game.clothReport("flag")?.submergedFraction, 0)
        let retained = try XCTUnwrap(game.draws(for: XCTUnwrap(game.entities["flag"])).first?.material)
        XCTAssertGreaterThan(retained.color.x, damp.color.x)
        XCTAssertLessThan(retained.color.x, clean.color.x)
        let restored = Game()
        try restored.load(game.save())
        for sim in [game, restored] { sim.step(ticks: 12) }
        XCTAssertEqual(try game.save(), try restored.save())
        XCTAssertLessThan(try XCTUnwrap(game.clothSaturation("flag")), s)
    }

    func testPartialContactAndWindRespectTheWaterline() throws {
        let game = try sheet(FabricSettings(preset: .cotton), at: 0, pitch: .pi / 2)
        game.physics.gravity = 0
        game.step()
        XCTAssertEqual(try XCTUnwrap(game.clothReport("flag")?.submergedFraction), 0.5, accuracy: 1e-5)
        let wet = try XCTUnwrap(game.clothSaturation("flag"))
        XCTAssertGreaterThan(wet, 0)
        game.environment.weather = Weather(wind: V3(0, 0, 9))
        game.environment.ocean = Ocean(level: 1, height: 0)
        let air = try game.fork()
        air.environment.ocean = nil
        for sim in [game, air] { sim.step(ticks: 4) }
        let submerged = try XCTUnwrap(game.clothMotion["flag"]?.particles.last)
        let exposed = try XCTUnwrap(air.clothMotion["flag"]?.particles.last)
        XCTAssertLessThan(abs(submerged.point.z), 0.00001)
        XCTAssertGreaterThan(exposed.point.z, 0.01)
        XCTAssertGreaterThan(try XCTUnwrap(game.clothSaturation("flag")), wet)
    }

    func testBuoyancyUsesFibreVolumeAndWorldDensity() throws {
        func drop(fiber: Float, water: Double) throws -> Float {
            let fabric = FabricSettings(fiberDensity: fiber, drag: 0, absorbency: 0)
            let game = try sheet(fabric)
            game.physics.waterDensity = water
            game.step(ticks: 4)
            XCTAssertEqual(game.clothSaturation("flag"), 0)
            XCTAssertEqual(game.clothMotion["flag"]?.particles.first?.point.y, 0)
            return try XCTUnwrap(game.clothMotion["flag"]?.particles.last).point.y
        }
        XCTAssertLessThan(try drop(fiber: 1500, water: 1000), -0.001)
        XCTAssertEqual(try drop(fiber: 1500, water: 1500), 0, accuracy: 1e-6)
        XCTAssertGreaterThan(try drop(fiber: 500, water: 1000), 0.001)
        XCTAssertFalse(FabricSettings(fiberDensity: 0).isValid)
        XCTAssertFalse(FabricSettings(fiberDensity: .infinity).isValid)
        let custom = FabricSettings(preset: .canvas, fiberDensity: 785)
        XCTAssertEqual(try JSONDecoder().decode(FabricSettings.self, from: JSONEncoder().encode(custom)), custom)
    }

    func testQuadraticDragNeverOvershootsAndOpposesNormalMotionMoreThanSlip() {
        let fabric = FabricSettings(preset: .silk)
        let load = FabricWaterLoad(material: fabric, massPerArea: fabric.arealDensity, waterDensity: 20_000)
        let move = V3(1, -1, 0), normal = V3(0, 1, 0), flow = V3(-6, 6, 0)
        let damped = load.damp(move, normal: normal, current: flow, fraction: 1, dt: 1 / 60)
        XCTAssertGreaterThan(damped.x, -0.1)
        XCTAssertLessThan(damped.y, 0.1)
        XCTAssertLessThan(damped.x, move.x)
        XCTAssertGreaterThan(damped.y, move.y)
        XCTAssertLessThan(0.1 - damped.y, damped.x + 0.1)
    }

    func testCurrentMovesSubmergedFabricWithNoAirOrLocalWeight() throws {
        let game = try sheet(FabricSettings(preset: .canvas), at: -0.5)
        var flag = try XCTUnwrap(game.entities["flag"])
        flag.cloth?.gravity = 0
        try game.upsert(flag)
        game.environment.ocean = Ocean(height: 0.16, wavelength: 5)
        game.step(ticks: 5)
        let report = try XCTUnwrap(game.clothReport("flag"))
        XCTAssertEqual(report.submergedFraction, 1)
        XCTAssertGreaterThan(report.peakSpeed, 0.001)
    }

    func testGarmentWaterUsesPosedCageAndOnlyTintsSelectedFabric() throws {
        let game = Game(terrain: false)
        let profile = (0...5).map { V2(0.2, Float($0) / 5) }
        let mesh = try ShapeRecipe(kind: "lathe", segments: 20, profile: profile).build()
        let fabric = Model.Part(mesh: mesh, material: Material(kind: .fabric))
        let trim = Model.Part(mesh: mesh, material: Material(metallic: 1))
        game.register(model: Model(parts: [fabric, trim, fabric]), as: "shell")
        var coat = Entity(id: "coat", mesh: "shell", position: D3(1e12, -0.5, 0))
        coat.garment = GarmentSettings(parts: [0, 1], pinY: 1, hemY: 0)
        try game.upsert(coat)
        game.physics.gravity = 0
        game.environment.ocean = Ocean(height: 0)
        game.step(ticks: 10)
        let motion = try XCTUnwrap(game.garments.motion["coat"])
        XCTAssertEqual(try XCTUnwrap(motion.soak?.immersed), 0.5, accuracy: 1e-5)
        XCTAssertGreaterThan(motion.saturation, 0.1)
        let draws = game.draws(for: coat)
        XCTAssertLessThan(draws[0].material.color.x, 1)
        XCTAssertEqual(draws[1].material.color, trim.material.color)
        XCTAssertEqual(draws[2].material.color, fabric.material.color)
    }

    func testRainOnlyStateAndMaterialsStayUnchangedAboveWater() throws {
        let air = try sheet(FabricSettings(), at: 0.8)
        air.environment.ocean = nil
        air.environment.weather = Weather(rain: 0.8, wetness: 0.25)
        let coast = try air.fork()
        coast.environment.ocean = Ocean(height: 0)
        for game in [air, coast] {
            game.step(ticks: 4)
            let flag = try XCTUnwrap(game.entities["flag"])
            XCTAssertNil(game.clothMotion["flag"]?.soak)
            XCTAssertEqual(game.draws(for: flag).first?.material.color, flag.color)
        }
        XCTAssertEqual(air.clothSaturation("flag"), coast.clothSaturation("flag"))
        XCTAssertEqual(air.clothMotion["flag"]?.particles.map(\.point), coast.clothMotion["flag"]?.particles.map(\.point))
    }
}
