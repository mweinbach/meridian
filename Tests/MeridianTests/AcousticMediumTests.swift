import XCTest
@testable import Meridian

final class AcousticMediumTests: XCTestCase {
    private func channel() throws -> Game {
        let game = Game(terrain: false)
        var pool = Entity(id: "Pool", position: .zero)
        pool.basin = BasinSettings(columns: 32, rows: 32, cellSize: 0.125, level: 1)
        try game.upsert(pool)
        game.usesRecordedAudio = false
        return game
    }

    func testTravelTimeAndTransmissionAreReciprocalAcrossASurface() throws {
        let game = try channel()
        let air = D3(0,2,0), wet = D3(0,0.25,0)
        let speed = sqrt(2.19e9 / 1000.0)
        let za = game.physics.airDensity * 343, zw = 1000 * speed
        let expected = 4 * za * zw / ((za + zw) * (za + zw))
        for path in [game.acousticPath(from: air, to: wet),game.acousticPath(from: wet, to: air)] {
            XCTAssertEqual(path.interfaceCrossings, 1)
            XCTAssertEqual(path.liquidDistance, 0.75, accuracy: 3e-5)
            XCTAssertEqual(path.delaySeconds, 1/343.0 + 0.75/speed, accuracy: 1e-7)
            XCTAssertEqual(path.interfaceLossDB, -10 * log10(expected), accuracy: 1e-8)
            XCTAssertEqual(Double(path.transmission.gain), sqrt(expected), accuracy: 1e-6)
            XCTAssertEqual(path.barriers, 0)
            XCTAssertTrue(path.reflections.isEmpty)
        }
    }

    func testAirOnBothEndsDetectsTheInterveningColumnAndDrainingRestoresThePath() throws {
        let game = try channel()
        let a = D3(-3,0.5,0), b = D3(3,0.5,0)
        let wet = game.acousticPath(from: a, to: b)
        XCTAssertEqual(wet.interfaceCrossings, 2)
        XCTAssertEqual(wet.liquidDistance, 4, accuracy: 0.0001)
        XCTAssertEqual(wet.delaySeconds, 2/343.0 + 4/game.physics.liquidSoundSpeed, accuracy: 1e-6)
        XCTAssertGreaterThan(wet.loss250Hz, 50)
        try game.adjustBasin("Pool", at: .zero, radius: 10, volume: -16)
        let air = game.acousticPath(from: a, to: b)
        XCTAssertEqual(air.interfaceCrossings, 0)
        XCTAssertEqual(air.transmission, .open)
        XCTAssertEqual(air.delaySeconds, 6.0 / 343, accuracy: 1e-9)
    }

    func testSubmergedTapUsesTheReceiverMediumForBothEars() throws {
        let game = try channel()
        for density in [1000.0,1500.0] {
            game.physics.waterDensity = density
            let ear = D3(-1,0.6,0), source = D3(1,0.6,0)
            let speed = sqrt(2.19e9 / density)
            let path = game.acousticPath(from: ear, to: source)
            XCTAssertEqual(path.interfaceCrossings, 0)
            XCTAssertEqual(path.liquidDistance, 2, accuracy: 0.00001)
            XCTAssertEqual(path.receiverSpeed, speed, accuracy: 0.00001)
            let cue = try XCTUnwrap(ContactArrival(point: source, game: game, camera: Camera(position: ear),
                                                   near: 1, reach: 60))
            XCTAssertEqual(cue.delay, Int(((2.0 - 0.085) * 48_000 / speed).rounded()))
            XCTAssertEqual(Double(cue.interaural), 0.17 * 48_000 / speed, accuracy: 0.0001)
        }
    }

    func testPointPressureAndEmittingSurfaceDoNotChargeTheInterfaceTwice() throws {
        let game = try channel()
        let source = D3(0,0.95,0), dry = D3(0,1.65,0), wet = D3(0,0.15,0)
        let point = game.acousticPath(from: dry, to: source)
        let air = game.acousticPath(from: dry, to: source, atInterface: true)
        let water = game.acousticPath(from: wet, to: source, atInterface: true)
        XCTAssertGreaterThan(point.interfaceLossDB, 25)
        XCTAssertEqual(air.interfaceLossDB, 0)
        XCTAssertEqual(water.interfaceLossDB, 0)
        XCTAssertEqual(water.delaySeconds, 0.8 / game.physics.liquidSoundSpeed, accuracy: 1e-8)
        let flow = try XCTUnwrap(FluidRadiation(point: source, power: 0.2, volumeRate: 0.001, head: 0.05,
                                               density: 1000, gravity: 9.80665, surfaceTension: 0.073,
                                               lengthScale: 0.03, exposure: 1))
        let arrival = try XCTUnwrap(FluidSoundSource(id: "source", flow: flow, camera: Camera(position: wet),
                                                    physics: game.physics, propagation: water))
        XCTAssertEqual(arrival.delayedFrames, Int((0.8 * 48_000 / game.physics.liquidSoundSpeed).rounded()))
    }

    func testParticleDensityOverrideAndFarOriginOceanAffectActualDelay() throws {
        let game = Game(terrain: false)
        let o = D3(1e11,0,-1e11)
        game.environment.ocean = Ocean(level: -4, height: 0, windSpeed: 0)
        let submerged = game.acousticPath(from: o + D3(0,-4.5,0), to: o + D3(0,-4.5,3))
        XCTAssertEqual(submerged.delaySeconds, 3/game.physics.liquidSoundSpeed, accuracy: 1e-9)
        var tank = Entity(id: "vessel", position: o)
        tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1, fillMax: V3(repeating: 1), density: 800)
        try game.upsert(tank)
        let path = game.acousticPath(from: o, to: o + D3(0,0,0.2))
        XCTAssertEqual(path.receiverSpeed, sqrt(2.19e9 / 800), accuracy: 1e-8)
        XCTAssertEqual(path.liquidDistance, 0.2, accuracy: 0.00003)
        XCTAssertEqual(game.tick, 0)
    }
}
