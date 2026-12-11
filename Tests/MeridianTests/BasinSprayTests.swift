import XCTest
@testable import Meridian

final class BasinSprayTests: XCTestCase {
    private var grid: BasinSettings {
        BasinSettings(columns: 56, rows: 30, cellSize: 0.055, level: 0.37,
                      friction: 0.02, highResolution: true, spray: 0.004)
    }

    private func launch() throws -> BasinState {
        var water = BasinState(settings: grid)
        water.addVelocity(V2(3.7, 0.1), at: V2(-0.69,0), radius: 0.81, settings: grid)
        water.addWater(0.25, at: V2(-0.72,0), radius: 0.91, settings: grid)
        for _ in 0..<24 {
            water.step(settings: grid)
            if water.report(settings: grid).droplets > 0 { return water }
        }
        XCTFail("The hydraulic jump did not release any water")
        return water
    }

    func testAirAndSurfaceShareOneVolumeAndMomentumBudget() throws {
        var airborne = BasinState(settings: grid)
        airborne.addVelocity(V2(3.7,0.1), at: V2(-0.69,0), radius: 0.81, settings: grid)
        airborne.addWater(0.25, at: V2(-0.72,0), radius: 0.91, settings: grid)
        var liquid = airborne
        var off = grid
        off.spray = 0
        let initial = liquid.report(settings: grid)
        liquid.step(settings: off)
        airborne.step(settings: grid)
        let a = airborne.report(settings: grid), b = liquid.report(settings: off)
        XCTAssertEqual(b.airborneVolume, 0)
        XCTAssertGreaterThan(a.airborneVolume, 0)
        XCTAssertGreaterThan(a.droplets, 0)
        XCTAssertEqual(a.volume, b.volume, accuracy: 1e-10)
        XCTAssertEqual(a.momentum.x, b.momentum.x, accuracy: 1e-5)
        XCTAssertEqual(a.momentum.y, b.momentum.y, accuracy: 1e-5)
        XCTAssertGreaterThan(a.energy, b.energy)
        let supply = try XCTUnwrap(liquid.dissipatedEnergy)
        XCTAssertLessThanOrEqual(a.energy - b.energy, supply * Double(grid.spray) + 0.0001)
        XCTAssertEqual(a.energy + (airborne.dissipatedEnergy ?? 0), initial.energy, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(a.droplets, 128)
    }

    func testTurningOffLaunchStillReturnsEveryAirborneParcel() throws {
        var state = try launch()
        var off = grid
        off.spray = 0
        XCTAssertTrue(grid.matchesSeed(of: off))
        let initial = state.report(settings: grid)
        var restored = try JSONDecoder().decode(BasinState.self, from: JSONEncoder().encode(state))
        XCTAssertTrue(restored.valid(for: off))
        for _ in 0..<120 {
            state.step(settings: off)
            restored.step(settings: off)
        }
        XCTAssertEqual(restored, state)
        let settled = state.report(settings: off)
        XCTAssertEqual(settled.airborneVolume, 0)
        XCTAssertEqual(settled.droplets, 0)
        XCTAssertEqual(settled.volume, initial.volume, accuracy: 2e-6)
        XCTAssertLessThan(settled.energy, initial.energy)
    }

    func testBallisticsFollowGravityAndAirDensityAndCannotTunnelThroughABank() throws {
        let s = grid
        var water = BasinState(settings: s).cells
        var bed = [Float](repeating: 0, count: water.count)
        var initial = BasinSpray()
        initial.drops = [.init(position: V3(0,1,0), velocity: V3(10,2,0), volume: 0.00000004)]
        var low = initial, high = initial
        _ = low.advance(&water, bed: bed, grid: s, world: WorldPhysics(gravity: 0, airPressure: 5_000), wind: .zero)
        _ = high.advance(&water, bed: bed, grid: s, world: WorldPhysics(), wind: .zero)
        XCTAssertGreaterThan(try XCTUnwrap(low.drops.first).velocity.y, try XCTUnwrap(high.drops.first).velocity.y)
        XCTAssertGreaterThan(try XCTUnwrap(low.drops.first).velocity.x, try XCTUnwrap(high.drops.first).velocity.x)
        for row in 0..<s.rows { bed[row * s.columns + s.columns / 2 + 1] = 2 }
        let before = water
        let lost = initial.advance(&water, bed: bed, grid: s, world: WorldPhysics(), wind: .zero)
        XCTAssertGreaterThan(try XCTUnwrap(lost.first).energy, 0)
        XCTAssertTrue(initial.drops.isEmpty)
        let changed = water.indices.filter { water[$0] != before[$0] }
        XCTAssertEqual(changed.count, 1)
        XCTAssertEqual(try XCTUnwrap(changed.first) % s.columns, s.columns / 2)
    }

    func testNoSourceAtRestAndExactResumptionInGame() throws {
        let g = Game(terrain: false)
        g.environment.weather = Weather(wind: V3(2.5,0,-0.75))
        var tank = Entity(id: "water", position: .zero, yaw: .pi / 3)
        tank.basin = grid
        try g.upsert(tank)
        g.step(ticks: 10)
        XCTAssertEqual(g.basinReport("water")?.droplets, 0)
        XCTAssertNil(g.basinSprayDraw("water", camera: g.camera))
        try g.adjustBasin("water", at: .zero, radius: 0.7, volume: 0.2, velocity: V2(-2.5,0.3))
        g.step(ticks: 12)
        XCTAssertGreaterThan(try XCTUnwrap(g.basinReport("water")).droplets, 0)
        XCTAssertNotNil(g.basinSprayDraw("water", camera: Camera(position: D3(0,1,1))))
        let resumed = Game(terrain: false)
        try resumed.load(g.save())
        g.step(ticks: 37)
        resumed.step(ticks: 37)
        XCTAssertEqual(try g.save(), try resumed.save())
        XCTAssertEqual(g.basinReport("water"), resumed.basinReport("water"))
    }
}
