import XCTest
@testable import Meridian

final class BreakerShadowTests: XCTestCase {
    private let wave = Ocean.Breaker(center: .zero, direction: V2(0, 1), width: 3.1, height: 1.6,
                                     firstTick: 0, duration: 1.48, seed: 804)

    private func block(y: Float = 0.28, z: Float = 0, size: V3 = V3(1, 3.2, 0.235)) -> OceanObstacle {
        let wall = Draw(mesh: .cube(), material: Material(), offset: V3(0, y, z), scale: size)
        return OceanObstacle(draw: wall, surface: .stone, id: "Wall")
    }

    func testCrestSplitsAroundAPostAndKeepsItsAnalyticSlope() throws {
        let bed = try XCTUnwrap(BreakerBed(wave: wave, level: 0, obstacles: [block()]))
        let sea = Ocean(height: 0, breakers: [wave])
        let bare = WaveField(sea, anchor: .zero, seconds: 0.16)
        let field = WaveField(sea, anchor: .zero, seconds: 0.16, beds: [0: bed])
        let behind = V2(0, 0.61), beside = V2(1.07, 0.61), ahead = V2(0, -0.5)
        XCTAssertGreaterThan(bare.height(behind), 0.6)
        XCTAssertLessThan(field.height(behind), 0.005)
        XCTAssertGreaterThan(field.height(beside), 0.5)
        XCTAssertEqual(field.height(ahead), bare.height(ahead))
        let p = V2(0.482, 0.618), e: Float = 0.0001
        let s = field.sample(p)
        let dx = (field.height(p+V2(e,0)) - field.height(p-V2(e,0))) / (2*e)
        let dz = (field.height(p+V2(0,e)) - field.height(p-V2(0,e))) / (2*e)
        XCTAssertGreaterThan(abs(dx), 0.1)
        XCTAssertEqual(-s.normal.x / s.normal.y, dx, accuracy: 0.006)
        XCTAssertEqual(-s.normal.z / s.normal.y, dz, accuracy: 0.006)
        XCTAssertEqual(Float(s.elevation), field.height(p), accuracy: 0.000001)
    }

    func testWallStopsSupplyButADeckAboveTheWaterLeavesTheGapOpen() throws {
        let beach = block(y: 0.16, z: 0.94, size: V3(1.2, 0.20, 1.23))
        let wall = block(size: V3(2.6, 3.2, 0.26))
        let lee = try XCTUnwrap(BreakerBed(wave: wave, level: 0, obstacles: [wall, beach]))
        XCTAssertTrue(lee.deposits.isEmpty)
        let deck = block(y: 2.6, size: V3(2.6, 0.26, 0.26))
        let seabed = block(y: -0.37, size: V3(2.6, 0.1, 0.26))
        let gap = try XCTUnwrap(BreakerBed(wave: wave, level: 0, obstacles: [deck, seabed, beach]))
        XCTAssertTrue(gap.deposits.contains { gap.xz($0.index).y > 0.4 })
        let sea = Ocean(height: 0, breakers: [wave])
        let field = WaveField(sea, anchor: .zero, seconds: 0.05, beds: [0: gap])
        XCTAssertGreaterThan(field.height(V2(0, 0.18)), 0.6)
    }

    func testShelterChangesBuoyancyWithoutAFrameAndVisibilityInvalidatesIt() throws {
        func level() throws -> Game {
            let game = Game(terrain: false)
            game.environment.ocean = Ocean(height: 0, breakers: [wave])
            try game.upsert(Entity(id: "Stone", position: D3(0, 0.28, 0), scale: V3(1, 3.2, 0.235)))
            try game.upsert(Entity(id: "Float", mesh: "sphere", position: D3(0, 0.34, 0.45),
                                   scale: V3(repeating: 0.16), body: Body(mass: 0.8, shape: .sphere, buoyancy: 3)))
            return game
        }
        let sheltered = try level(), exposed = try level(), visible = try level()
        _ = visible.scene()
        let point = try XCTUnwrap(exposed.oceanSample(x: 0, z: 0.45, includeContact: true))
        XCTAssertLessThan(point.elevation, 0.01)
        exposed.setVisibility("Stone", hidden: true)
        XCTAssertGreaterThan(try XCTUnwrap(exposed.oceanSample(x: 0, z: 0.45, includeContact: true)).elevation, 0.5)
        sheltered.step()
        exposed.step()
        visible.step()
        let drift = try XCTUnwrap(sheltered.entities["Float"]?.velocity)
        XCTAssertLessThan(drift.y, 0)
        XCTAssertGreaterThan(try XCTUnwrap(exposed.entities["Float"]?.velocity.y), 0)
        XCTAssertEqual(visible.entities["Float"]?.velocity, drift)
        XCTAssertEqual(try visible.save(), try sheltered.save())
    }
}
