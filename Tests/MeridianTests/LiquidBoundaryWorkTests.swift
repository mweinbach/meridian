import XCTest
@testable import Meridian

final class LiquidBoundaryWorkTests: XCTestCase {
    private var litre: LiquidSettings {
        LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
                       fillMin: V3(0.39, 0.45, 0.45), fillMax: V3(0.49, 0.55, 0.55),
                       initialVelocity: V3(2,0,0), viscosity: 0, substeps: 1)
    }

    private func tank(_ settings: LiquidSettings) throws -> Game {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        var water = Entity(id: "water", position: .zero)
        water.liquid = settings
        try game.upsert(water)
        return game
    }

    func testFixedAndPrescribedLoadsUseClosingSpeedAndTheActualFace() throws {
        for speed in [0.0, 0.5] {
            var settings = litre
            if speed == 0 { settings.substeps = 2 }
            let game = try tank(settings)
            try game.upsert(Entity(id: "face", position: D3(0.1,0,0), scale: V3(0.2,0.4,0.4),
                                   velocity: D3(speed,0,0), solid: true,
                                   body: speed == 0 ? nil : Body(kind: .kinematic), surface: .metal))
            game.step()
            let loss = try XCTUnwrap(game.liquidState("water")?.dissipation)
            let load = try XCTUnwrap(loss.receivers?.first)
            XCTAssertEqual(load.collider, "face")
            XCTAssertEqual(load.impulse, 2 - speed, accuracy: 1e-5)
            XCTAssertEqual(load.momentum.x, load.impulse, accuracy: 1e-5)
            XCTAssertEqual(load.energy, 0.5 * (2 - speed) * (2 - speed), accuracy: 1e-5)
            XCTAssertEqual(load.energy, loss.boundaryEnergy, accuracy: 1e-7)
            XCTAssertEqual(load.volume, 0.001, accuracy: 1e-8)
            XCTAssertEqual(load.coupling, loss.coupling, accuracy: 1e-6)
            XCTAssertEqual(load.normal, V3(-1,0,0))
            XCTAssertEqual(Double(load.point.x), speed * Game.timeStep, accuracy: 1e-6)
            XCTAssertEqual(loss.center.x, load.point.x - 0.05, accuracy: 1e-6)
            XCTAssertEqual(load.offsetSeconds, Game.timeStep / Double(settings.substeps), accuracy: 1e-8)
            game.step()
            XCTAssertNil(game.liquidState("water")?.dissipation?.receivers)
        }
    }

    func testWeldedFacesShareMomentumButKeepDistinctMaterialsAndWork() throws {
        var pair = litre
        pair.fillMin.y = 0.4
        pair.fillMax.y = 0.6
        let game = try tank(pair)
        try game.upsert(Entity(id: "shaft", position: D3(0.8,0,0), scale: V3(repeating: 0.2), body: Body()))
        for (id, y, material) in [("upper", 0.25, FootstepSurface.wood), ("lower", -0.25, .metal)] {
            try game.upsert(Entity(id: id, position: D3(-3.5,y,0), scale: V3(1,0.425,1),
                                   parent: "shaft", solid: true, surface: material))
        }
        game.step()
        let loss = try XCTUnwrap(game.liquidState("water")?.dissipation)
        let loads = try XCTUnwrap(loss.receivers)
        let upper = try XCTUnwrap(loads.first { $0.collider == "upper" })
        let lower = try XCTUnwrap(loads.first { $0.collider == "lower" })
        XCTAssertEqual(loads.count, 2)
        XCTAssertGreaterThan(lower.coupling, upper.coupling)
        XCTAssertEqual(upper.point.y, 0.05, accuracy: 1e-5)
        XCTAssertEqual(lower.point.y, -0.05, accuracy: 1e-5)
        let shaft = try XCTUnwrap(game.entities["shaft"])
        XCTAssertEqual((upper.momentum + lower.momentum - shaft.velocity).norm, 0, accuracy: 1e-5)
        XCTAssertEqual(upper.energy + lower.energy, loss.boundaryEnergy, accuracy: 1e-6)
        XCTAssertEqual(loss.boundaryEnergy, 4.0 / 3, accuracy: 1e-5)
    }

    func testSelectionAggregatesBeforeRankingAndKeepsUnselectedEnergy() throws {
        var row = litre
        row.fillMin.z = 0
        row.fillMax.z = 1
        let game = try tank(row)
        // Eight individual tiles and a final plate spanning two parcels.
        for i in (0..<8).reversed() {
            try game.upsert(Entity(id: "tile \(i)", position: D3(0.1,0,0.1 * Double(i) - 0.45),
                                   scale: V3(0.2,0.4,0.06), solid: true))
        }
        try game.upsert(Entity(id: "wide", position: D3(0.1,0,0.4), scale: V3(0.2,0.4,0.16), solid: true))
        game.step()
        let loss = try XCTUnwrap(game.liquidState("water")?.dissipation)
        let loads = try XCTUnwrap(loss.receivers)
        XCTAssertEqual(loads.map(\.collider), ["wide"] + (0..<7).map { "tile \($0)" })
        let wide = try XCTUnwrap(loads.first)
        XCTAssertEqual(wide.point.z, 0.4, accuracy: 1e-6)
        XCTAssertEqual(wide.energy, 4, accuracy: 1e-5)
        XCTAssertEqual(wide.impulse, 4, accuracy: 1e-5)
        XCTAssertEqual(loss.boundaryEnergy, 20, accuracy: 1e-5)
        XCTAssertEqual(loads.reduce(0) { $0 + $1.energy }, 18, accuracy: 1e-5)
    }

    func testTankConfinementDoesNotInventAReceiver() throws {
        var settings = litre
        settings.fillMin.x = 0.9
        settings.fillMax.x = 1
        let game = try tank(settings)
        game.step()
        let work = try XCTUnwrap(game.liquidState("water")?.dissipation)
        XCTAssertEqual(work.boundaryEnergy, 2, accuracy: 1e-5)
        XCTAssertNil(work.receivers)
    }

    func testReceiverCheckpointLegacyStateAndDamagedRecords() throws {
        let game = try tank(litre)
        try game.upsert(Entity(id: "plate", position: D3(0.1,0,0), scale: V3(0.2,0.4,0.4), solid: true))
        game.step()
        let copy = Game(terrain: false)
        try copy.load(game.save())
        XCTAssertEqual(copy.liquidState("water"), game.liquidState("water"))
        let work = try XCTUnwrap(copy.liquidState("water")?.dissipation)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(work)) as? [String: Any])
        let record = try XCTUnwrap((payload["receivers"] as? [[String: Any]])?.first)
        func decoded(_ rows: [[String: Any]]?) throws -> LiquidDissipation {
            payload["receivers"] = rows
            return try JSONDecoder().decode(LiquidDissipation.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        let legacy = try decoded(nil)
        XCTAssertTrue(legacy.valid(for: litre))
        XCTAssertNil(legacy.receivers)
        XCTAssertFalse(try decoded([record, record]).valid(for: litre))
        let corrupt: [String: Any] = ["collider": "", "energy": 3, "volume": 1, "normal": [0,0,0],
                                      "point": [4,0,0], "momentum": [20,0,0], "offsetSeconds": 0.1]
        for (key, value) in corrupt {
            var changed = record
            changed[key] = value
            XCTAssertFalse(try decoded([changed]).valid(for: litre), key)
        }
    }
}
