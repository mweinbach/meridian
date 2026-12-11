import XCTest
@testable import Meridian

final class LiquidOutletTests: XCTestCase {
    private var recipe: LiquidSettings {
        let jet = LiquidJet(center: V3(-0.4, 0, 0), radius: 0.65, velocity: V3(2, 0, 0),
                            nozzleRadius: 0.05, turbulence: 0.12)
        return LiquidSettings(size: V3(2.4, 0.6, 0.4), spacing: 0.1, fillMax: V3(0.25, 1, 1),
                              gravity: .zero, viscosity: 0, jet: jet)
    }

    private func stream(_ state: LiquidState) -> [Int] {
        state.positions.indices.filter { state.positions[$0].x >= -0.4 && state.velocities[$0].x > 1.8 }
            .sorted { state.positions[$0].x > state.positions[$1].x }
    }

    func testEddiesFollowMeteredDischargeAcrossSubstepsAndSave() throws {
        var reference: [V3]?
        for substeps in [1, 2, 4] {
            var settings = recipe
            settings.substeps = substeps
            var state = LiquidState(settings: settings)
            for _ in 0..<11 { state.step(settings: settings) }
            var resumed = try JSONDecoder().decode(LiquidState.self, from: JSONEncoder().encode(state))
            for _ in 11..<30 {
                state.step(settings: settings)
                resumed.step(settings: settings)
            }
            XCTAssertEqual(state, resumed)
            let emitted = stream(state)
            XCTAssertEqual(emitted.count, 7)
            let flight = emitted.map { state.positions[$0] }
            XCTAssertTrue(flight.contains { hypotf($0.y, $0.z) > 0.01 })
            for (i, particle) in emitted.enumerated() {
                let v = state.velocities[particle]
                XCTAssertEqual(v.x, 2, accuracy: 0.0001)
                XCTAssertLessThanOrEqual(hypotf(v.y, v.z), 0.2401)
                let distance = 1 - Float(i + 1) * 0.001 / (.pi * 0.05 * 0.05)
                XCTAssertEqual(flight[i].x, distance - 0.4, accuracy: 0.0001)
            }
            if let reference {
                for (a, b) in zip(reference, flight) { XCTAssertLessThan(length(a - b), 0.0001) }
            } else { reference = flight }
        }
    }

    func testTurbulenceUsesOnlySpareTravelAndCannotReduceAxialFlux() {
        for speed: Float in [2.879, 4] {
            var settings = recipe
            settings.substeps = 1
            settings.jet?.velocity.x = speed
            settings.jet?.turbulence = 0.25
            var water = LiquidState(settings: settings)
            for _ in 0..<20 { water.step(settings: settings) }
            let moving = stream(water).map { water.velocities[$0] }
            XCTAssertEqual(moving.count, 7)
            for v in moving {
                XCTAssertLessThanOrEqual(length(v), 2.88001)
                XCTAssertEqual(v.x, min(2.88, speed), accuracy: 0.0001)
            }
            if speed > 2.88 {
                XCTAssertTrue(moving.allSatisfy { $0.y == 0 && $0.z == 0 })
            } else {
                XCTAssertTrue(moving.contains { hypotf($0.y, $0.z) > 0.005 })
            }
        }
    }

    func testTurbulenceIsOptionalAndRequiresAMeteredOutlet() throws {
        var settings = recipe
        settings.jet?.turbulence = nil
        var off = settings
        off.jet?.turbulence = 0
        var a = LiquidState(settings: settings), b = a
        for _ in 0..<12 { a.step(settings: settings); b.step(settings: off) }
        XCTAssertEqual(a, b)
        let game = Game(terrain: false)
        var tank = Entity(id: "tank", position: .zero)
        tank.liquid = settings
        try game.upsert(tank)
        game.step(ticks: 12)
        tank.liquid = recipe
        try game.upsert(tank)
        XCTAssertEqual(a, game.liquidState("tank"))
        for bad: Float in [-0.001, 0.251, .nan, .infinity] {
            settings.jet?.turbulence = bad
            XCTAssertFalse(settings.isValid)
        }
        settings.jet?.nozzleRadius = nil
        settings.jet?.turbulence = 0.07
        XCTAssertFalse(settings.isValid)
    }
}
