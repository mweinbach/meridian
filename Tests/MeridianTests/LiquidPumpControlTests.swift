import XCTest
@testable import Meridian

final class LiquidPumpControlTests: XCTestCase {
    private let jet = LiquidJet(center: V3(-0.4, 0, 0), radius: 0.65, velocity: V3(2, 0, 0),
                                nozzleRadius: 0.05, turbulence: 0.12)

    private func setupPump() throws -> (Game, Entity) {
        let game = Game(terrain: false)
        var e = Entity(id: "pump", position: D3(0, 0, -2))
        e.liquid = LiquidSettings(size: V3(2.4, 0.6, 0.4), spacing: 0.1, fillMax: V3(0.25, 1, 1),
                                  initialVelocity: V3(0.1, 0, 0), gravity: .zero, viscosity: 0)
        try game.upsert(e)
        try game.preRoll(ticks: 9)
        return (game, e)
    }

    private func meter(_ state: LiquidState) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state))
        return try XCTUnwrap(object as? [String: Any])
    }

    func testSwitchingJetKeepsPrimedLiquidAndMidFlightParcels() throws {
        let (game, tank) = try setupPump()
        var e = tank
        let primed = try XCTUnwrap(game.liquidState(e.id))
        let initial = LiquidState(settings: try XCTUnwrap(e.liquid))
        XCTAssertNotEqual(primed.positions, initial.positions)
        XCTAssertEqual(game.tick, 0)
        let report = game.liquidReport(e.id)
        e.liquid?.jet = jet
        try game.upsert(e)
        XCTAssertEqual(game.liquidState(e.id), primed)
        XCTAssertEqual(game.liquidReport(e.id)?.momentum, report?.momentum)
        XCTAssertEqual(game.liquidReport(e.id)?.center, report?.center)
        game.step(ticks: 9)
        let running = try XCTUnwrap(game.liquidState(e.id))
        let recorded = try meter(running)
        for key in ["nozzlePhase", "inNozzle", "nozzleSequence"] { XCTAssertNotNil(recorded[key]) }
        e.liquid?.aeration = 0.82
        e.liquid?.jet?.turbulence = 0.04
        try game.upsert(e)
        XCTAssertEqual(game.liquidState(e.id), running)
        let first = try XCTUnwrap(running.positions.indices.max { running.positions[$0].x < running.positions[$1].x })
        XCTAssertGreaterThan(running.positions[first].x, jet.center.x)
        e.liquid?.jet = nil
        try game.upsert(e)
        let stopped = try XCTUnwrap(game.liquidState(e.id))
        XCTAssertEqual(stopped.positions, running.positions)
        XCTAssertEqual(stopped.velocities, running.velocities)
        let controls = try meter(stopped)
        for key in ["nozzlePhase", "inNozzle", "nozzleSequence"] { XCTAssertNil(controls[key]) }
        let restored = Game(terrain: false)
        try restored.load(game.save())
        game.step()
        restored.step()
        let next = try XCTUnwrap(game.liquidState(e.id))
        XCTAssertGreaterThan(next.positions[first].x, stopped.positions[first].x)
        XCTAssertEqual(restored.liquidState(e.id), next)
    }

    func testMovingAndResizingANozzleOnlyClearMeterState() throws {
        let (game, tank) = try setupPump()
        var e = tank
        e.liquid?.jet = jet
        try game.upsert(e)
        for edit in 0..<3 {
            game.step(ticks: 8)
            var running = try XCTUnwrap(game.liquidState(e.id))
            XCTAssertNotNil(try meter(running)["nozzlePhase"])
            if edit == 0 { e.liquid?.jet?.center.y += 0.05 }
            if edit == 1 { e.liquid?.jet?.velocity.x = 1.8 }
            if edit == 2 { e.liquid?.jet?.nozzleRadius = 0.045 }
            try game.upsert(e)
            running.resetNozzle()
            XCTAssertEqual(game.liquidState(e.id), running)
        }
    }

    func testDomainAndInitialVelocityStillReseedTheLiquid() throws {
        let (game, tank) = try setupPump()
        var e = tank
        for edit in 0..<3 {
            let before = try XCTUnwrap(game.liquidState(e.id))
            if edit == 0 { e.liquid?.initialVelocity.x = 0.24 }
            if edit == 1 { e.liquid?.size.x += 0.01 }
            if edit == 2 { e.liquid?.fillMax.x = 0.4 }
            try game.upsert(e)
            let recipe = try XCTUnwrap(e.liquid)
            let after = try XCTUnwrap(game.liquidState(e.id))
            XCTAssertNotEqual(before.positions, after.positions)
            XCTAssertEqual(after, LiquidState(settings: recipe))
            game.step(ticks: 5)
        }
    }
}
