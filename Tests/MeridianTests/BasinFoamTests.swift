import XCTest
@testable import Meridian

final class BasinFoamTests: XCTestCase {
    func testAdvectionPreservesConcentrationAndCannotCrossARidge() throws {
        for high in [false, true] {
            let s = BasinSettings(columns: 40, rows: 8, cellSize: 0.1, level: 0.32,
                                  initialVelocity: V2(0.55, 0),
                                  patches: [BasinPatch(center: V2(-0.05,0), size: V2(0.1,1), height: 5)],
                                  friction: 0, highResolution: high)
            let state = BasinState(settings: s)
            let solver = BasinStepper(s, gravity: 9.80665)
            var cells = state.cells
            var air = cells.indices.map { i in i % s.columns < 19 ? cells[i].x * 0.07 : 0 }
            let start = air.reduce(0.0) { $0 + Double($1) }
            for _ in 0..<35 { _ = solver.advance(&cells, bed: state.bed, air: &air) }
            XCTAssertEqual(air.reduce(0.0) { $0 + Double($1) }, start, accuracy: 1e-5)
            for i in cells.indices {
                let ratio = i % s.columns < 19 ? Float(0.07) : 0
                XCTAssertEqual(air[i], cells[i].x * ratio, accuracy: 0.000001)
            }
        }
    }

    func testWaterAndSoundShareOnePowerBoundAndRestartsMatch() throws {
        let s = BasinSettings(columns: 32, rows: 12, cellSize: 0.09, level: 0.36, fillMax: V2(0.45, 1),
                              highResolution: true, aeration: 0.008)
        var noAir = s
        noAir.aeration = 0
        var bubbly = BasinState(settings: s), plain = BasinState(settings: noAir)
        let volume = bubbly.report(settings: s).volume
        for _ in 0..<30 {
            bubbly.step(settings: s)
            plain.step(settings: noAir)
            XCTAssertEqual(bubbly.cells, plain.cells)
            XCTAssertTrue(bubbly.valid(for: s))
            let sound = bubbly.radiation(grid: s, physics: .init(), origin: .zero, frame: Basis(Entity(id: "test", position: .zero)))
            XCTAssertLessThanOrEqual((sound?.power ?? 0) / 60, (bubbly.dissipatedEnergy ?? 0) + 1e-9)
        }
        XCTAssertGreaterThan(bubbly.report(settings: s).airVolume, 0)
        XCTAssertNil(plain.airDepth)
        XCTAssertEqual(bubbly.report(settings: s).volume, volume, accuracy: 1e-5)
        let loaded = try JSONDecoder().decode(BasinState.self, from: JSONEncoder().encode(bubbly))
        var replay = loaded
        for _ in 0..<12 { bubbly.step(settings: s); replay.step(settings: s) }
        XCTAssertEqual(bubbly, replay)
        let before = bubbly.report(settings: s).airVolume
        bubbly.addWater(-100, at: .zero, radius: 8, settings: s)
        XCTAssertGreaterThan(before, 0)
        XCTAssertEqual(bubbly.report(settings: s).airVolume, 0, accuracy: 1e-8)
    }

    func testSeparateFilmDoesNotConnectOverAVerticalWall() throws {
        let wall = BasinPatch(center: V2(0.125,0), size: V2(0.25,10), height: 1.8)
        let s = BasinSettings(columns: 12, rows: 6, cellSize: 0.25, level: 0.3, patches: [wall])
        var state = BasinState(settings: s)
        for z in 0..<s.rows {
            state.addWater(0.0000625, at: s.center(column: 6, row: z), radius: 0.06, settings: s)
        }
        let film = try XCTUnwrap(state.sample(at: V2(0.125,0), settings: s))
        XCTAssertEqual(film.depth, 0.001, accuracy: 1e-6)
        let mesh = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s))
        XCTAssertTrue(mesh.vertices.contains { $0.position.y > 1.8 })
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let ys = (i..<(i+3)).map { mesh.vertices[Int(mesh.indices[$0])].position.y }
            XCTAssertLessThan(ys.max()! - ys.min()!, 0.002)
        }
    }

    func testSuspendedTracerHalfLifeIsIndependentOfWaterHeight() throws {
        var air = [Float](arrayLiteral: 0.002, 0.0006, 0)
        for _ in 0..<30 { air = try XCTUnwrap(BasinFoam.decaying(air, halfLife: 0.5)) }
        XCTAssertEqual(air[0], 0.001, accuracy: 1e-8)
        XCTAssertEqual(air[1], 0.0003, accuracy: 1e-8)
        XCTAssertEqual(air[2], 0)
        XCTAssertEqual(BasinFoam.coverage(0), 0)
        XCTAssertGreaterThan(BasinFoam.coverage(air[0]), BasinFoam.coverage(air[1]))
    }
}
