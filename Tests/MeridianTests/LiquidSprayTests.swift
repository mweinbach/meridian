import Foundation
import XCTest
@testable import Meridian

final class LiquidSprayTests: XCTestCase {
    /// An exposed parcel impacts the floor in the first of four substeps.
    /// It has enough energy to separate a drop and enough time to clear
    /// the original parcel before the scene tick ends.
    private var film: LiquidSettings {
        LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
                       fillMin: V3(0.45, 0.01, 0.45), fillMax: V3(0.55, 0.11, 0.55),
                       initialVelocity: V3(0, -10, 0), gravity: .zero, viscosity: 0,
                       iterations: 2, substeps: 4, spray: 1)
    }

    func testStillWaterAndCoherentFlightMakeNoFoam() {
        var s = film
        s.initialVelocity = .zero
        var state = LiquidState(settings: s)
        for _ in 0..<4 { state.step(settings: s) }
        XCTAssertEqual(state.spray?.foamParcels, 0)
        state.addVelocity(V3(0, 1, 0), at: state.positions[0], radius: 0.1)
        state.step(settings: s)
        XCTAssertEqual(state.spray?.drops.count, 0)
        XCTAssertEqual(state.spray?.foamParcels, 0)
        s.spray = .nan
        XCTAssertFalse(s.isValid)
        s.spray = 1.01
        XCTAssertFalse(s.isValid)
    }

    func testImpactHistoryTravelsDecaysAndRestoresWithoutChangingTheBudget() throws {
        let s = film
        var plain = s
        plain.spray = nil
        var state = LiquidState(settings: s), reference = state
        state.step(settings: s)
        reference.step(settings: plain)
        let air = try XCTUnwrap(state.spray)
        let drop = try XCTUnwrap(air.drops.first)
        XCTAssertEqual(air.foamParcels, 1)
        XCTAssertGreaterThan(drop.position.y, state.positions[0].y)
        XCTAssertGreaterThan(drop.velocity.y, 0)
        XCTAssertEqual(state.positions, reference.positions)
        XCTAssertEqual(state.velocities, reference.velocities)
        XCTAssertEqual(state.dissipation, reference.dissipation)
        XCTAssertTrue(state.valid(for: s))
        let flow = LiquidSurfaceFlow(state, settings: s)
        XCTAssertGreaterThan(flow.sample(state.positions[0]).y, 0.1)
        XCTAssertEqual(LiquidSurfaceFlow(reference, settings: plain).sample(reference.positions[0]).y, 0)
        var copy = try JSONDecoder().decode(LiquidState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(state, copy)
        state.addVelocity(V3(0.5,0,0), at: state.positions[0], radius: 0.1)
        copy.addVelocity(V3(0.5,0,0), at: copy.positions[0], radius: 0.1)
        for _ in 0..<12 { state.step(settings: s); copy.step(settings: s) }
        XCTAssertEqual(state, copy)
        XCTAssertGreaterThan(state.positions[0].x, reference.positions[0].x)
        XCTAssertLessThan(try XCTUnwrap(state.spray?.foam[0]), air.foam[0])
        state.step(settings: plain)
        XCTAssertNil(state.spray)
        XCTAssertTrue(state.valid(for: plain))
    }

    func testLaunchNeedsClearanceBeforeItCanReturn() throws {
        let s = film
        var cloud = LiquidSpray()
        cloud.beginTick(count: 2)
        cloud.impact(0, at: .zero, axis: V3(0,1,0), speed2: 20, exposure: 1, settings: s)
        cloud.absorb(cells: [1]) { _, _ in 0 }
        XCTAssertFalse(try XCTUnwrap(cloud.drops.first).detached)
        cloud.absorb(cells: [1]) { _, _ in nil }
        XCTAssertTrue(try XCTUnwrap(cloud.drops.first).detached)
        cloud.absorb(cells: [1]) { _, _ in 1 }
        XCTAssertTrue(cloud.drops.isEmpty)
        XCTAssertGreaterThan(cloud.foam[1], 0)
    }

    func testGravityAndSweptBarrierTerminateTracers() throws {
        var s = film
        var seed = LiquidState(settings: s)
        seed.step(settings: s)
        let parcel = try XCTUnwrap(seed.spray?.drops.first)
        var falling = seed
        s.gravity = V3(0,-9.81,0)
        falling.step(settings: s)
        let next = try XCTUnwrap(falling.spray?.drops.first)
        XCTAssertEqual(next.velocity.y, parcel.velocity.y - 9.81 / 60, accuracy: 0.0001)
        XCTAssertLessThan(next.remaining, parcel.remaining)
        let screen = LiquidObstacle(center: parcel.position + V3(0.2,0,0), size: V3(0.002,0.35,0.35),
                                    velocity: V3(24,0,0))
        var history = try XCTUnwrap(seed.spray)
        history.fly(force: s.gravity, dt: 1 / 60, contacts: [screen], halfSize: s.size * 0.5)
        XCTAssertTrue(history.drops.isEmpty)
        for _ in 0..<55 { falling.step(settings: s) }
        XCTAssertTrue(falling.spray?.drops.isEmpty == true)
    }

    func testInterfaceAndViscousWorkSuppressSmallDrops() {
        func count(tension: Float, viscosity: Double) -> Int {
            var s = film
            s.surfaceTension = tension
            s.dynamicViscosity = viscosity
            var cloud = LiquidSpray()
            cloud.beginTick(count: 1)
            cloud.impact(0, at: .zero, axis: V3(0,1,0), speed2: 0.04, exposure: 1, settings: s)
            return cloud.drops.count
        }
        XCTAssertEqual(count(tension: 0, viscosity: 0), 1)
        XCTAssertEqual(count(tension: 0.1, viscosity: 0), 0)
        XCTAssertEqual(count(tension: 0, viscosity: 10), 0)
    }

    func testTracersAreCappedAndBadHistoryRejected() throws {
        let s = film
        var history = LiquidSpray()
        history.beginTick(count: 1)
        for _ in 0..<400 {
            history.impact(0, at: .zero, axis: V3(0,1,0), speed2: 25, exposure: 1, settings: s)
        }
        XCTAssertEqual(history.drops.count, LiquidSpray.birthsPerTick)
        for _ in 0..<20 {
            history.beginTick(count: 1)
            for _ in 0..<200 {
                history.impact(0, at: .zero, axis: V3(0,1,0), speed2: 25, exposure: 1, settings: s)
            }
        }
        XCTAssertEqual(history.drops.count, LiquidSpray.capacity)
        XCTAssertTrue(history.valid(for: s))
        history.foam[0] = .nan
        XCTAssertFalse(history.valid(for: s))
    }

    func testGameReportsAndDrawsTheSavedCloud() throws {
        let game = Game(terrain: false)
        var tank = Entity(id: "cue", position: .zero, yaw: 0.35)
        tank.liquid = film
        try game.upsert(tank)
        game.camera.position = D3(0, 0, 1.2)
        game.step()
        let scene = game.scene()
        let report = try XCTUnwrap(game.liquidReport("cue"))
        XCTAssertEqual(report.particles, 1)
        XCTAssertEqual(report.foamParcels, 1)
        XCTAssertGreaterThan(report.sprayTracers, 0)
        XCTAssertTrue(scene.draws.contains { $0.material.kind == .whitewater })
        let liquid = try XCTUnwrap(game.liquidMesh("cue"))
        XCTAssertTrue(liquid.vertices.contains { $0.uv.y > 0.05 })
        XCTAssertNotNil(game.liquidReport("cue")?.surfaceVertices)
        let restored = Game(terrain: false)
        try restored.load(game.save())
        XCTAssertEqual(restored.liquidState("cue"), game.liquidState("cue"))
        XCTAssertNil(restored.liquidReport("cue")?.performance)
        XCTAssertTrue(restored.scene().draws.contains { $0.material.kind == .whitewater })
    }

    func testRefinementFollowsCurvedSheetsAndKeepsAllEdgesPaired() {
        let h: Float = 0.125
        let drops = [V3.zero, V3(0.53,0.075,0.12), V3(-0.47,0.034,0.18)]
        let original = LiquidSurface.mesh(positions: drops, spacing: h)
        let refined = LiquidSurface.mesh(positions: drops, spacing: h, refineSurface: true)
        XCTAssertGreaterThan(refined.vertices.count, original.vertices.count)
        XCTAssertLessThanOrEqual(refined.vertices.count - original.vertices.count, 16_384)
        XCTAssertEqual(refined.indices.count - original.indices.count,
                       6 * (refined.vertices.count - original.vertices.count))
        var sides = [UInt64: Int]()
        for i in stride(from: 0, to: refined.indices.count, by: 3) {
            let a = refined.vertices[Int(refined.indices[i])]
            let b = refined.vertices[Int(refined.indices[i + 1])]
            let c = refined.vertices[Int(refined.indices[i + 2])]
            XCTAssertGreaterThan(dot(cross(b.position - a.position, c.position - a.position),
                                     a.normal + b.normal + c.normal), 0)
            for k in 0..<3 {
                let u = refined.indices[i + k], v = refined.indices[i + (k + 1) % 3]
                sides[(UInt64(u) << 32) | UInt64(v), default: 0] += 1
            }
        }
        for (edge, count) in sides {
            XCTAssertEqual(count, 1)
            XCTAssertEqual(sides[(edge << 32) | (edge >> 32)], 1)
        }
        let copy = LiquidSurface.mesh(positions: drops, spacing: h, refineSurface: true)
        XCTAssertEqual(copy.indices, refined.indices)
        XCTAssertEqual(copy.vertices.map(\.position), refined.vertices.map(\.position))
    }
}
