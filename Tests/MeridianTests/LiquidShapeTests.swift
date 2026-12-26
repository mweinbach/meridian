import XCTest
@testable import Meridian

final class LiquidShapeTests: XCTestCase {
    /// A one-litre probe, swept along the tank's Z axis at 2 m/s.
    private func flight(_ shape: Body.Shape, mesh: Mesh, at p: V3) throws -> V3 {
        let game = Game(terrain: false)
        game.register(mesh: mesh, as: "gate")
        var tank = Entity(id: "water", position: .zero)
        tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
                                     fillMin: p + 0.45, fillMax: p + 0.55,
                                     initialVelocity: V3(0, 0, 2), gravity: .zero)
        try game.upsert(tank)
        try game.upsert(Entity(id: "barrier", mesh: "gate", position: D3(-0.5, -0.5, -0.05),
                               scale: V3(0.5, 0.5, 0.1), body: Body(kind: .kinematic, shape: shape)))
        game.step(ticks: 12)
        let state = try XCTUnwrap(game.liquidState("water"))
        XCTAssertEqual(state.positions.count, 1)
        return try XCTUnwrap(state.positions.first)
    }

    func testFluidCrossesAnOpeningButStopsOnTheSameMeshesSolidArm() throws {
        // The upper right square is empty. A hull bridges the notch with
        // its diagonal face. The decomposed and triangle colliders leave
        // a channel wider than the probe on the near side of that diagonal.
        let gate = prismMesh([(0, 0), (2, 0), (2, 1), (1, 1), (1, 2), (0, 2)])
        let gap = V3(0.15, 0.15, -0.2), wall = V3(-0.2, 0.15, -0.2)
        for shape: Body.Shape in [.decomposed, .mesh] {
            let through = try flight(shape, mesh: gate, at: gap)
            XCTAssertEqual(through.z, 0.2, accuracy: 0.0001, shape.rawValue)
            XCTAssertEqual(through.x, gap.x, accuracy: 0.0001)
            XCTAssertEqual(through.y, gap.y, accuracy: 0.0001)
            let stopped = try flight(shape, mesh: gate, at: wall)
            XCTAssertEqual(stopped.z, -0.1, accuracy: 0.0001, shape.rawValue)
        }
        XCTAssertEqual(try flight(.hull, mesh: gate, at: gap).z, -0.1, accuracy: 0.0001)
        XCTAssertEqual(try flight(.hull, mesh: gate, at: V3(0.35, 0.35, -0.2)).z, 0.2, accuracy: 0.0001)
    }

    func testConnectedSheetSeparatesAtTheLip() throws {
        let game = Game(terrain: false)
        let gate = prismMesh([(0, 0), (2, 0), (2, 1), (1, 1), (1, 2), (0, 2)])
        game.register(mesh: gate, as: "gate")
        var tank = Entity(id: "water", position: .zero)
        tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.05,
                                     fillMin: V3(0.20, 0.65, 0.25), fillMax: V3(0.8, 0.75, 0.35),
                                     initialVelocity: V3(0, 0, 2), gravity: .zero)
        try game.upsert(tank)
        try game.upsert(Entity(id: "barrier", mesh: "gate", position: D3(-0.5, -0.5, -0.05),
                               scale: V3(0.5, 0.5, 0.1), body: Body(kind: .kinematic, shape: .mesh)))
        game.step(ticks: 12)
        let state = try XCTUnwrap(game.liquidState("water"))
        XCTAssertEqual(state.positions.count, 48)
        XCTAssertGreaterThan(state.positions.filter { $0.x > 0.1 && $0.z > 0.1 }.count, 4)
        XCTAssertGreaterThan(state.positions.filter { $0.x < -0.1 && $0.z < -0.07 }.count, 4)
        XCTAssertFalse(state.positions.contains { $0.x < -0.1 && $0.z > 0 })
    }

    func testCapsuleCylinderAndCustomAxisInTurnedTank() throws {
        let tank = Entity(id: "tank", position: D3(3000, 5, -7000), yaw: 0.8)
        let location = tank.position + Basis(tank).rotate(D3(0.1, 0, 0))
        for shape: Body.Shape in [.capsule, .cylinder] {
            let body = Body(kind: .kinematic, shape: shape, collider: ColliderSettings(axis: .x))
            let solid = Entity(id: "rail", position: location, scale: V3(0.6, 0.2, 0.2), yaw: tank.yaw, body: body)
            let obstacle = LiquidObstacle(solid, relativeTo: tank)
            XCTAssertNil(obstacle.contact(V3(0.1, 0.095, 0.095), padding: 0.025))
            let side = try XCTUnwrap(obstacle.contact(V3(0.1, 0.08, 0.08), padding: 0.025))
            XCTAssertEqual(side.normal.y, 1 / Float(2).squareRoot(), accuracy: 0.0001)
            XCTAssertEqual(side.normal.z, side.normal.y, accuracy: 0.0001)
            // The rounded tip is clear where the flat cap would be wet.
            XCTAssertEqual(obstacle.contact(V3(0.395, 0.095, 0), padding: 0.025) == nil, shape == .capsule)
            let hit = obstacle.swept(V3(0.1, -0.4, 0), from: V3(0.1, 0.4, 0), dt: 0, padding: 0.025)
            XCTAssertEqual(hit.y, 0.125, accuracy: 0.00001)
        }
    }

    func testTriangleWindingAndFastTranslatedMesh() throws {
        let game = Game(terrain: false)
        game.register(mesh: gridMesh(cells: 2), as: "surface")
        let tank = Entity(id: "tank", position: .zero)
        for twoSided in [false, true] {
            let body = Body(kind: .kinematic, shape: .mesh, collider: ColliderSettings(twoSided: twoSided))
            let floor = Entity(id: "floor", mesh: "surface", position: .zero, body: body)
            try game.upsert(floor)
            let shape = try XCTUnwrap(game.colliderShape(of: floor))
            var obstacle = LiquidObstacle(floor, relativeTo: tank, shape: shape)
            let front = V3(0.13, 0.2, 0.07), back = V3(0.13, -0.2, 0.07)
            XCTAssertEqual(obstacle.swept(back, from: front, dt: 0, padding: 0.05).y, 0.05, accuracy: 0.00001)
            XCTAssertEqual(obstacle.swept(front, from: back, dt: 0, padding: 0.05).y,
                           twoSided ? -0.05 : 0.2, accuracy: 0.00001)
            obstacle.center.y = 0.2
            obstacle.velocity.y = 24
            let p = V3(0.13, 0, 0.07)
            XCTAssertEqual(obstacle.swept(p, from: p, dt: 1 / 60, padding: 0.05).y, 0.25, accuracy: 0.00001)
        }
    }

    func testDynamicShapeTransfersMomentumThroughItsMassCenter() throws {
        // The hull's centre is offset from its origin on all three axes.
        // An erroneous origin or principal frame would add a kick or spin.
        let block = prismMesh([(0, 0), (1, 0), (1, 1), (0, 1)])
        for shape: Body.Shape in [.capsule, .cylinder, .hull, .decomposed] {
            let game = Game(terrain: false)
            game.physics.gravity = 0
            var tank = Entity(id: "water", position: .zero)
            tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
                                         fillMin: V3(0.39, 0.45, 0.45), fillMax: V3(0.49, 0.55, 0.55),
                                         initialVelocity: V3(2, 0, 0), gravity: .zero, viscosity: 0, density: 1000)
            try game.upsert(tank)
            let built = shape == .hull || shape == .decomposed
            if built { game.register(mesh: block, as: "block") }
            let center = built ? D3(0, -0.2, -0.2) : D3(0.1, 0, 0)
            try game.upsert(Entity(id: "paddle", mesh: built ? "block" : "cube", position: center,
                                   scale: V3(0.2, 0.4, built ? 0.4 : 0.2), body: Body(mass: 1, shape: shape)))
            game.step()
            let paddle = try XCTUnwrap(game.entities["paddle"])
            let water = try XCTUnwrap(game.liquidReport("water"))
            XCTAssertEqual(paddle.velocity.x, 1, accuracy: 0.0001, shape.rawValue)
            XCTAssertEqual(water.momentum.x + paddle.velocity.x, 2, accuracy: 0.0001)
            XCTAssertLessThan(length(paddle.body?.angularVelocity ?? .zero), 0.0001)
            XCTAssertLessThanOrEqual(water.kineticEnergy + 0.5 * paddle.velocity.x * paddle.velocity.x, 2.0001)
        }
    }
}
