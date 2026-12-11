import XCTest
@testable import Meridian

final class OceanVolumeTests: XCTestCase {
    private func tank(bed: OceanVolume.Bed? = nil, wind: Float = 0, open: Bool = false) -> Game {
        let game = Game(terrain: false)
        game.usesRecordedAudio = false
        let box = OceanVolume(center: .zero, cells: SIMD3(20, 14, 20), cellSize: 0.2,
                              waterLayers: 6, boundaryCells: open ? 4 : 0, bed: bed, startAtRest: true)
        game.environment.ocean = Ocean(height: 0, direction: V2(1, 0), windSpeed: wind, volume: box)
        return game
    }

    func testStillWaterOverSlopingBedAndHydrostaticPressure() throws {
        let game = tank(bed: .init(columns: 2, rows: 2, depths: [1.2, 0.4, 1.2, 0.4]))
        game.step(ticks: 24)
        let report = try XCTUnwrap(game.oceanVolumeReport())
        XCTAssertEqual(report.waterVolume, 4 * 4 * 0.8, accuracy: 0.00001)
        XCTAssertEqual(report.volumeError, 0, accuracy: 0.00001)
        XCTAssertLessThan(report.peakSpeed, 0.001)
        XCTAssertTrue(report.impacts.isEmpty)
        let point = D3(-1, -0.5, 0)
        let reading = try XCTUnwrap(game.oceanVolumeSample(at: point))
        XCTAssertEqual(reading.pressure, game.physics.gravity * game.physics.waterDensity * 0.5, accuracy: 1)
        XCTAssertNil(game.fluidContact(at: D3(1.7, -0.9, 0)))
        XCTAssertNil(game.fluidContact(at: D3(-1, 0.1, 0)))
        XCTAssertNil(game.oceanVolumeSample(at: D3(100, -0.5, 0)))
        XCTAssertFalse(game.applyFluidImpulse(at: D3(100, -0.5, 0), momentum: D3(5, 0, 0), radius: 0.4))
    }

    func testSubmergedBraceDoesNotCreateAnAirPocketOrRelievePressure() throws {
        let game = tank()
        var brace = Entity(id: "brace", position: D3(0, -0.6, 0), scale: V3(1.2, 0.4, 1.2))
        brace.physicalMaterial = "wood"
        try game.upsert(brace)
        game.step(ticks: 10)
        func probe(_ y: Double) throws -> OceanVolumeReading {
            try XCTUnwrap(game.oceanVolumeSample(at: D3(0, y, 0)))
        }
        let water = try probe(-0.1)
        XCTAssertEqual(water.layers, 1)
        XCTAssertEqual(water.surface, 0, accuracy: 0.00001)
        XCTAssertEqual(water.breaking, 0)
        XCTAssertEqual(try XCTUnwrap(game.oceanVolumeReport()).overturningColumns, 0)
        XCTAssertEqual(try probe(0.01).pressure, 0)
        XCTAssertEqual(try probe(-0.405).pressure, 0)
        for depth in [0.01, 0.395, 0.805, 1.19] {
            let expected = depth * game.physics.gravity * game.physics.waterDensity
            XCTAssertEqual(try probe(-depth).pressure, expected, accuracy: 1)
        }
    }

    func testThreeAxisImpulseConservationAndCheckpoint() throws {
        let game = tank()
        let momentum = D3(60, 40, -20)
        XCTAssertTrue(game.applyFluidImpulse(at: D3(0, -0.4, 0), momentum: momentum, radius: 0.49))
        let report = try XCTUnwrap(game.oceanVolumeReport())
        for axis in 0..<3 {
            XCTAssertEqual(report.momentum[axis], momentum[axis], accuracy: 0.001)
        }
        let replay = Game(terrain: false)
        try replay.load(game.save())
        let fork = try game.fork()
        for world in [game, replay, fork] { world.step(ticks: 20) }
        let after = try XCTUnwrap(game.oceanVolumeReport())
        XCTAssertEqual(after, replay.oceanVolumeReport())
        XCTAssertEqual(after, fork.oceanVolumeReport())
        XCTAssertEqual(after.waterVolume, report.waterVolume, accuracy: 0.0001)
        XCTAssertEqual(after.boundaryVolume, 0)
        XCTAssertGreaterThan(after.highestSurface, 0.01)
        XCTAssertGreaterThan(after.kineticEnergy, 0)
        XCTAssertLessThan(after.kineticEnergy, report.kineticEnergy)
    }

    func testOpenSeaWindDrivesFlowAndPostRedirectsIt() throws {
        let calm = tank(open: true)
        let free = tank(wind: 9, open: true)
        let pier = tank(wind: 9, open: true)
        var post = Entity(id: "post", position: .zero, scale: V3(0.8, 2.4, 0.8))
        post.physicalMaterial = "wood"
        try pier.upsert(post)
        let probe = D3(-0.5, -0.3, 0.1)
        let blocked = try XCTUnwrap(pier.oceanVolumeSample(at: D3(0, -0.3, 0)))
        XCTAssertEqual(blocked.solidFraction, 1)
        XCTAssertEqual(blocked.waterFraction, 0)
        var work = 0.0, deflection: Float = 0
        for _ in 0..<45 {
            calm.step()
            free.step()
            pier.step()
            let report = try XCTUnwrap(pier.oceanVolumeReport())
            work += report.impacts.filter { $0.entity == post.id }.reduce(0) { $0 + $1.joules }
            let a = try XCTUnwrap(pier.oceanVolumeSample(at: probe))
            let b = try XCTUnwrap(free.oceanVolumeSample(at: probe))
            deflection = max(deflection, length(a.velocity - b.velocity))
        }
        XCTAssertLessThan(try XCTUnwrap(calm.oceanVolumeReport()).peakSpeed, 0.001)
        XCTAssertGreaterThan(try XCTUnwrap(free.oceanVolumeReport()).kineticEnergy, 1)
        XCTAssertGreaterThan(deflection, 0.01)
        XCTAssertGreaterThan(work, 0)
        XCTAssertEqual(try XCTUnwrap(pier.oceanVolumeReport()).volumeError, 0, accuracy: 0.0001)
    }

    func testShoalIncreasesDissipationUnderTheSameIncomingSea() throws {
        func cross(_ depth: Float) throws -> (loss: Double, folded: Int) {
            let row: [Float] = [1.6, 1.6, 1.6, depth, depth, 1.6]
            let bed = OceanVolume.Bed(columns: 6, rows: 2, depths: row + row)
            let box = OceanVolume(center: .zero, cells: SIMD3(40, 16, 16), cellSize: 0.2,
                                  waterLayers: 8, boundaryCells: 5, bed: bed)
            let game = Game(terrain: false)
            game.environment.ocean = Ocean(height: 0.56, wavelength: 4.8, direction: V2(1, 0),
                                           windSpeed: 6, volume: box)
            var loss = 0.0, folded = 0
            for _ in 0..<90 {
                game.step()
                let state = try XCTUnwrap(game.oceanVolumeReport())
                loss += state.turbulentLoss
                folded = max(folded, state.overturningColumns)
            }
            return (loss, folded)
        }
        let flat = try cross(1.6), reef = try cross(0.25)
        XCTAssertGreaterThan(reef.folded, 0)
        XCTAssertGreaterThan(reef.loss, 1.08 * flat.loss)
    }

    func testMovingHullReceivesLiftAndMakesAWake() throws {
        let game = tank()
        let hull = Entity(id: "hull", position: .zero, scale: V3(repeating: 0.8),
                          velocity: D3(0.8, 0, 0), body: Body(mass: 256, displacement: 1))
        try game.upsert(hull)
        game.step()
        let report = try XCTUnwrap(game.oceanVolumeReport())
        let load = try XCTUnwrap(report.bodies["hull"])
        XCTAssertEqual(load.displacedVolume, 0.256, accuracy: 0.01)
        XCTAssertEqual(load.buoyantForce, 256 * game.physics.gravity, accuracy: 110)
        XCTAssertLessThan(load.impulse.x, 0)
        game.step(ticks: 10)
        let wake = try XCTUnwrap(game.oceanVolumeReport())
        XCTAssertGreaterThan(wake.kineticEnergy, 0.1)
        XCTAssertEqual(wake.volumeError, 0, accuracy: 0.0001)
        XCTAssertGreaterThan(try XCTUnwrap(game.worldEntity("hull")).position.x, 0)
    }
}
