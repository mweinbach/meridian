import XCTest
@testable import Meridian

final class AcousticPathTests: XCTestCase {
    func testFiniteImageSourceChecksBothLegsAndTheActualReceiverMaterial() throws {
        let game = Game(terrain: false)
        let eye = D3(1e11,1,1e11), point = eye + D3(0,0,-2)
        func paths() -> [AcousticReflection] { game.acousticPath(from: eye, to: point).reflections }
        XCTAssertTrue(paths().isEmpty)
        var wall = Entity(id: "wall", position: eye + D3(2.125,0,-1), scale: V3(0.25,6,5),
                          solid: true, surface: .stone)
        try game.upsert(wall)
        let echo = try XCTUnwrap(paths().first)
        XCTAssertEqual(echo.point, eye + D3(2,0,-1))
        XCTAssertEqual(echo.distance, sqrt(20), accuracy: 1e-8)
        XCTAssertEqual(echo.delaySeconds, sqrt(20) / 343, accuracy: 1e-8)
        wall.physicalMaterial = "snow"
        try game.upsert(wall)
        XCTAssertLessThan(try XCTUnwrap(paths().first).gain, echo.gain * 0.5)
        wall.position.z += 4
        try game.upsert(wall)
        XCTAssertTrue(paths().isEmpty)
        wall.position.z -= 4
        try game.upsert(wall)
        for z in [-0.5, -1.5] {
            try game.upsert(Entity(id: "block", position: eye + D3(1,0,z), scale: V3(0.24,1,0.4), solid: true))
            XCTAssertFalse(paths().contains { $0.entity == "wall" })
        }
        _ = game.remove("block")
        game.physics.reflectionPaths = 0
        XCTAssertTrue(paths().isEmpty)
        game.physics.reflectionPaths = 5
        XCTAssertEqual(game.physics.reflectionPaths, 0)
    }

    func testEchoStartsOnlyAtTheMirroredTimeAndIsSeparateFromDirectVibration() throws {
        let game = Game(terrain: false)
        let camera = Camera(position: .zero), p = D3(0,0,-2)
        let shell = ContactRadiator(.preset(.metal), size: V3(0.35,0.006,0.3))
        let hit = ContactExcitation(shell, shell, effectiveMass: 1, closingSpeed: 1.6)
        try game.upsert(Entity(id: "rear", position: D3(0,0,-4.125), scale: V3(5,5,0.25), solid: true))
        let wet = try XCTUnwrap(ContactArrival(point: p, game: game, camera: camera, near: 1, reach: 80))
        XCTAssertEqual(wet.echoes.count, 1)
        game.physics.reflectionPaths = 0
        let dry = try XCTUnwrap(ContactArrival(point: p, game: game, camera: camera, near: 1, reach: 80))
        var a = ContactVoices(limit: 1), b = ContactVoices(limit: 1)
        a.trigger(hit, arrival: wet, seed: 77)
        b.trigger(hit, arrival: dry, seed: 77)
        let arrival = Int((6.0 * 48_000 / 343).rounded())
        for _ in 0..<arrival { XCTAssertEqual(a.sample(), b.sample()) }
        XCTAssertNotEqual(a.sample(), b.sample())
        XCTAssertEqual(a.count, b.count)
    }

    func testModesRadiateThroughAirAndLoseEnergyToAttachedWater() throws {
        let shell = ContactRadiator(.preset(.metal), size: V3(0.28, 0.2, 0.28),
                                    wallThickness: 0.006, ringRadius: 0.134)
        func mode(_ pressure: Double, depth: Double = 0) throws -> ContactMode {
            let hit = ContactExcitation(shell, shell, effectiveMass: 0.4, closingSpeed: 1,
                                        waterDepth: depth, airPressure: pressure)
            return try XCTUnwrap(hit.modes(of: shell).first)
        }
        let dry = try mode(101325), thin = try mode(50662.5), immersed = try mode(101325, depth: 0.1)
        XCTAssertEqual(dry.frequencyHz, thin.frequencyHz)
        XCTAssertEqual(dry.radiationRate, thin.radiationRate * 2, accuracy: 1e-8)
        XCTAssertLessThan(immersed.frequencyHz, dry.frequencyHz)
        XCTAssertLessThan(immersed.decay60Seconds, dry.decay60Seconds)
        XCTAssertGreaterThanOrEqual(dry.decayRate, dry.radiationRate)
        XCTAssertEqual(dry.frequencyHz, try XCTUnwrap(shell.circumferentialFrequency(mode: 2)), accuracy: 1e-7)
    }

    func testTwoBandPanelMassAndNearestEdgeInLargeCoordinates() throws {
        let game = Game(terrain: false)
        let eye = D3(1e12, 2, -1e12), source = eye + D3(0, 0, -8)
        func path() -> AcousticPath { game.acousticPath(from: eye, to: source) }
        XCTAssertEqual(path().transmission, .open)
        var screen = Entity(id: "screen", position: eye + D3(0,0,-4), scale: V3(8,6,0.02), solid: true)
        screen.physicalMaterial = "wood"
        screen.wallThickness = 0.001
        try game.upsert(screen)
        let light = path()
        XCTAssertEqual(light.distance, 8)
        XCTAssertEqual(light.barriers, 1)
        XCTAssertGreaterThan(light.loss250Hz, 0)
        XCTAssertGreaterThan(light.loss4000Hz, light.loss250Hz)
        screen.wallThickness = 0.009
        try game.upsert(screen)
        let thick = path()
        XCTAssertGreaterThan(thick.loss250Hz, light.loss250Hz)
        screen.physicalMaterial = "metal"
        try game.upsert(screen)
        let metal = path()
        XCTAssertGreaterThan(metal.loss250Hz, thick.loss250Hz)
        XCTAssertLessThan(metal.transmission.filter, 1)
        XCTAssertEqual(game.acousticPath(from: eye, to: source, excluding: screen.id).barriers, 0)
        screen.position.x += 3.98
        try game.upsert(screen)
        XCTAssertLessThan(path().loss4000Hz, metal.loss4000Hz)
        screen.position.x += 0.1
        try game.upsert(screen)
        XCTAssertEqual(path().transmission, .open)
    }

    func testAtmosphereAffectsDelayImpedanceAndRainDragIndependently() throws {
        let game = Game(terrain: false)
        let source = D3(0, 0, -34.3)
        func path() -> AcousticPath { game.acousticPath(from: .zero, to: source) }
        XCTAssertEqual(path().delaySeconds, 0.1, accuracy: 1e-9)
        XCTAssertEqual(game.physics.rainSpeedScale, 1)
        let standard = game.physics
        game.physics.airPressure /= 2
        XCTAssertEqual(game.physics.airDensity, standard.airDensity / 2, accuracy: 1e-8)
        XCTAssertEqual(path().delaySeconds, 0.1, accuracy: 1e-9)
        XCTAssertGreaterThan(game.physics.rainSpeedScale, 1.41)
        game.physics.airTemperature = -20
        let arrival = try XCTUnwrap(ContactArrival(point: source, game: game, camera: Camera(position: .zero),
                                                   near: 1, reach: 100))
        XCTAssertGreaterThan(path().delaySeconds, 0.1)
        XCTAssertEqual(arrival.delay, Int((path().delaySeconds * 48_000).rounded()))
        let restored = try game.fork()
        XCTAssertEqual(restored.physics, game.physics)
        game.physics.airPressure = .nan
        XCTAssertEqual(game.physics, restored.physics)
    }

    func testNoWaveOrWindEnergyProducesSilentSea() {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0, windSpeed: 0)
        game.usesRecordedAudio = false
        var sound = GameSound()
        sound.update(game)
        XCTAssertTrue(sound.render(frames: 96_000).allSatisfy { $0 == 0 })
        game.environment.ocean?.height = 0.4
        game.step()
        sound.update(game)
        XCTAssertTrue(sound.render(frames: 800).contains { abs($0) > 1e-5 })
    }

    func testChangingReceiverPropertiesChangesRainWithoutChangingSurfaceName() throws {
        let game = Game(terrain: false)
        game.camera.position = .zero
        game.environment.weather = Weather(rain: 0.8)
        try game.setPhysicalMaterial(.preset(.metal), named: "Test panel")
        var roof = Entity(id: "sheet", position: D3(0,1.5,0), scale: V3(5,0.01,6), solid: true)
        roof.physicalMaterial = "Test panel"
        try game.upsert(roof)
        let rigid = SoundScene(game)
        try game.setPhysicalMaterial(.preset(.rubber), named: "Test panel")
        let compliant = SoundScene(game)
        XCTAssertEqual(rigid.rain, compliant.rain)
        XCTAssertGreaterThan(rigid.rainTone.x, compliant.rainTone.x * 2)
    }

    func testCoatedFacesPreserveImportedShellDimensionsAndItsModes() throws {
        let game = Game(terrain: false)
        let drum = try ShapeRecipe(kind: "tube", radius: 0.32, height: 0.41, thickness: 0.004, segments: 96).build()
        game.register(model: Model(parts: [.init(mesh: drum, material: Material())]), as: "Imported")
        var body = Entity(id: "body", mesh: "Imported", position: D3(1, 3, -2))
        body.physicalMaterial = "metal"
        body.wallThickness = 0.004
        try game.upsert(body)
        var face = Entity(id: "face", position: D3(0,0,0.3), scale: V3(0.2,0.35,0.03),
                          parent: body.id, hidden: true, solid: true)
        face.physicalMaterial = "rubber"
        try game.upsert(face)
        let hit = D3(1, 3, -1.68)
        let coated = game.radiator(face.id, at: hit)
        XCTAssertEqual(coated.size.y, 0.41, accuracy: 1e-5)
        XCTAssertEqual(coated.size.x, 0.64, accuracy: 1e-5)
        XCTAssertEqual(coated.material, .preset(.rubber))
        XCTAssertEqual(coated.resonantMaterial, .preset(.metal))
        XCTAssertEqual(coated.shellID, body.id)
        let first = try XCTUnwrap(coated.circumferentialFrequency(mode: 2))
        face.physicalMaterial = "wood"
        try game.upsert(face)
        let bare = game.radiator(face.id, at: hit)
        XCTAssertEqual(try XCTUnwrap(bare.circumferentialFrequency(mode: 2)), first)
        let tool = ContactRadiator(.preset(.metal), size: V3(repeating: 0.08), radius: 0.04)
        let soft = ContactExcitation(tool, coated, effectiveMass: 0.4, closingSpeed: 1)
        let hard = ContactExcitation(tool, bare, effectiveMass: 0.4, closingSpeed: 1)
        XCTAssertGreaterThan(soft.duration, hard.duration)
        XCTAssertEqual(game.acousticPath(from: body.position, to: hit + D3(0,0,1), excluding: face.id).barriers, 0)
        game.register(mesh: Mesh.cube(), as: "Square")
        body.mesh = "Square"
        try game.upsert(body)
        XCTAssertNil(game.radiator(face.id, at: hit).ringRadius)
    }
}
