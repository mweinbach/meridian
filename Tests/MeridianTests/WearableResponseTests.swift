import Foundation
import XCTest
@testable import Meridian

final class WearableResponseTests: XCTestCase {
    private let wearer = Entity(id: "wearer", position: .zero)

    func testOptInDefaultsAndValidation() throws {
        let decoder = JSONDecoder()
        let old = try decoder.decode(HairSettings.self, from: Data("{}".utf8))
        XCTAssertNil(old.contactResponse)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("contactResponse"))
        let opted = try decoder.decode(HairSettings.self, from: Data(#"{"contactResponse":{}}"#.utf8))
        XCTAssertEqual(opted.contactResponse, WearableResponse())
        for response in [WearableResponse(clearance: 0.1), WearableResponse(friction: -1),
                         WearableResponse(impulseLimit: 1)] {
            XCTAssertFalse(HairSettings(contactResponse: response).isValid)
        }
    }

    func testRelativeSlipUsesSurfaceVelocityAndDoesNotLaunchInitialOverlap() throws {
        let game = Game(terrain: false)
        let moving = WearableSurface(origin: .zero,
                                     positions: [V3(-1, 0, -1), V3(0, 0, 1), V3(1, 0, -1)],
                                     travel: [V3](repeating: V3(0.01, 0, 0), count: 3),
                                     faces: [SIMD3<Int32>(0, 1, 2)], padding: 0, friction: 1)
        func meet(friction: Float) throws -> (V3, V3) {
            let contacts = WearableContacts(wearer, game: game, reach: 1, solids: false, surfaces: [moving],
                                             response: WearableResponse(clearance: 0, friction: friction))
            var hit: WearableHit?
            let point = contacts.resolve(V3(0, -0.04, 0), from: V3(0, 0.04, 0), padding: 0.001, hit: &hit)
            let solve = try XCTUnwrap(contacts.solve)
            return (point, solve.velocity(try XCTUnwrap(hit), mass: 0.006))
        }
        let smooth = try meet(friction: 0), rough = try meet(friction: 1)
        XCTAssertEqual(smooth.0.x, 0, accuracy: 1e-6)
        XCTAssertEqual(rough.0.x, 0.01, accuracy: 1e-5)
        XCTAssertEqual(rough.0.y, 0.001, accuracy: 1e-5)
        XCTAssertEqual(rough.1.x, 0.01, accuracy: 1e-5)
        XCTAssertEqual(rough.1.y, 0, accuracy: 1e-6)

        let frozen = WearableHit(normal: V3(0, 1, 0), step: .zero, depth: 0.6, friction: 1)
        let solve = WearableSolve(.init(), entity: wearer, game: game, frame: WearableFrame(), props: [], surfaces: [])
        XCTAssertEqual(solve.velocity(frozen, mass: 0.2), .zero)
    }

    func testThinLanternCrossesEntireQueryAndTransfersEqualOppositeImpulseOnce() throws {
        let game = Game(terrain: false)
        let prop = Entity(id: "lantern", position: D3(0, 0, -0.35), scale: V3(0.15, 0.1, 0.006),
                          velocity: D3(0, 0, -42), body: Body(mass: 0.05, gravity: 0))
        try game.upsert(prop)
        let frame = WearableFrame(couple: true)
        let contacts = WearableContacts(wearer, game: game, reach: 0.08, solids: true, surfaces: [],
                                         response: WearableResponse(impulseLimit: 0.004), frame: frame)
        XCTAssertEqual(contacts.props.map(\.id), [prop.id])
        let solve = try XCTUnwrap(contacts.solve)
        var hit: WearableHit?
        let p = contacts.resolve(.zero, from: .zero, padding: 0.001, hit: &hit)
        XCTAssertLessThan(p.z, -0.35)
        let mass: Float = 0.002
        let touch = try XCTUnwrap(hit)
        let travel = solve.velocity(touch, mass: mass)
        for _ in 0..<64 {
            _ = solve.velocity(touch, mass: mass)
        }
        XCTAssertGreaterThan(solve.report.sweeps, 0)
        XCTAssertGreaterThan(solve.report.limited, 0)
        XCTAssertEqual(solve.report.impulse, 0.004, accuracy: 1e-8)
        frame.commit(to: game)
        let after = try XCTUnwrap(game.entities[prop.id])
        let reaction = (after.velocity - prop.velocity) * Double(after.body!.mass)
        let particle = D3(travel) * (Double(mass) / Game.timeStep)
        XCTAssertGreaterThan(reaction.z, 0)
        XCTAssertLessThan((reaction + particle).norm, 1e-7)
        let before = Double(after.body!.mass) * prop.velocity.norm * prop.velocity.norm
        let energy = Double(after.body!.mass) * after.velocity.norm * after.velocity.norm
        let carried = Double(mass) * D3(travel).norm * D3(travel).norm / (Game.timeStep * Game.timeStep)
        XCTAssertLessThanOrEqual(energy + carried, before + 1e-5)
        XCTAssertEqual(game.entities[prop.id]?.position, prop.position)
        XCTAssertEqual(solve.report.impulse, 0.004, accuracy: 1e-8)
    }

    func testOpposingOffCentreHitsShareOnePropBudgetAcrossWearers() throws {
        let game = Game(terrain: false), frame = WearableFrame(couple: true)
        let lamp = Entity(id: "lantern", position: .zero, scale: V3(repeating: 0.02),
                          body: Body(mass: 0.001, gravity: 0))
        try game.upsert(lamp)
        let owner = try XCTUnwrap(frame.prop(lamp.id, game: game))
        var total: Double = 0
        for i in 0..<32 {
            let solve = WearableSolve(.init(impulseLimit: 0.25), entity: wearer, game: game, frame: frame,
                                      props: [], surfaces: [])
            let sign: Float = i.isMultiple(of: 2) ? 1 : -1
            var hit = WearableHit(normal: V3(0, 0, sign), step: .zero, depth: 0.002, friction: 0.8)
            hit.prop = owner
            hit.arm = D3(Double(sign) * 0.01, 0, 0)
            hit.incoming = -hit.normal
            _ = solve.velocity(hit, mass: 0.02)
            total += solve.report.impulse
        }
        XCTAssertGreaterThan(total, 0)
        XCTAssertLessThanOrEqual(total, 0.25)
        XCTAssertLessThanOrEqual(owner.motion.linear.norm, 1.000001)
        XCTAssertGreaterThan(owner.motion.angular.y, 0)
        XCTAssertLessThanOrEqual(owner.motion.angular.norm, 8.000001)
    }

    func testUncoupledWarmupAndZeroBudgetLeaveLanternAsAuthored() throws {
        let game = Game(terrain: false)
        let prop = Entity(id: "lantern", position: D3(0, 0, 0.035), scale: V3(0.1, 0.1, 0.06),
                          velocity: D3(0, 0, -0.4), body: Body(mass: 0.05, gravity: 0))
        try game.upsert(prop)
        for coupled in [false, true] {
            let frame = WearableFrame(couple: coupled)
            let settings = WearableResponse(impulseLimit: coupled ? 0 : 0.04)
            let contacts = WearableContacts(wearer, game: game, reach: 0.2, solids: true, surfaces: [],
                                             response: settings, frame: frame)
            let solve = try XCTUnwrap(contacts.solve)
            var hit: WearableHit?
            let pushed = contacts.resolve(V3(0, 0, 0.012), from: .zero, padding: 0.001, hit: &hit)
            XCTAssertLessThan(pushed.z, 0.005)
            _ = solve.velocity(try XCTUnwrap(hit), mass: 0.01)
            frame.commit(to: game)
            XCTAssertEqual(game.entities[prop.id]?.velocity, prop.velocity)
            XCTAssertEqual(solve.report.impulse, 0)
        }
    }

    func testFastFoldAndMovingCapsuleCrossStationaryControl() throws {
        let game = Game(terrain: false)
        // The outer control starts and ends well outside the contact skin.
        // The fold changes both shape and position between those samples.
        let vertices = [V3(-0.2, 0.20, -0.2), V3(0, 0.2, 0.2), V3(0.2, 0.2, -0.2)]
        let surface = WearableSurface(origin: .zero, positions: vertices,
                                      travel: [V3(0, 0.34, 0), V3(0, 0.4, 0), V3(0, 0.46, 0)],
                                      faces: [SIMD3<Int32>(0, 1, 2)], padding: 0.001)
        let fabric = WearableContacts(wearer, game: game, reach: 0.01, solids: false, surfaces: [surface],
                                      response: WearableResponse())
        var hit: WearableHit?
        let end = fabric.resolve(.zero, from: .zero, padding: 0.001, hit: &hit)
        XCTAssertGreaterThan(end.y, 0.17)
        XCTAssertGreaterThan(try XCTUnwrap(fabric.solve).report.sweeps, 0)

        let body = WearableContacts(wearer, game: game, reach: 0.5, solids: false, surfaces: [],
                                    response: WearableResponse())
        let solver = try XCTUnwrap(body.solve)
        let before = CollisionCapsule(start: V3(0, -0.2, -0.08), end: V3(0, 0.2, -0.08), radius: 0.008)
        let now = CollisionCapsule(start: V3(0, -0.2, 0.08), end: V3(0, 0.2, 0.08), radius: 0.008)
        solver.volumes = [WearableVolume(now, from: before)]
        hit = nil
        let pushed = body.resolve(.zero, from: .zero, padding: 0.001, hit: &hit)
        XCTAssertGreaterThan(pushed.z, 0.088)
        XCTAssertEqual(solver.report.body, 1)
    }

    func testDenseHairYieldsToMovingCollarWithFixedRoots() throws {
        let game = Game(terrain: false), count = 1024
        var locks = Entity(id: "braids", position: .zero)
        locks.hair = HairSettings(gravity: 0, windResponse: 0, clothCollisions: true, contactResponse: .init())
        var points = [V3](), lengths = [Float]()
        for guide in 0..<count {
            let x = 0.08 * (Float(guide) / Float(count) - 0.5)
            for j in 0..<GroomRig.knots {
                points.append(V3(x, 0.18 - 0.03 * Float(j), 0))
                lengths.append(j == 0 ? 0 : 0.03)
            }
        }
        let rig = HairBinding(points: points, lengths: lengths, anchorHeight: 0, radius: 0.004, locks: nil)
        let collar = WearableSurface(origin: .zero,
                                     positions: [V3(-0.3, -0.1, 0.012), V3(0.3, -0.1, 0.012), V3(0, 0.14, 0.012)],
                                     travel: [V3](repeating: V3(0, 0, 0.024), count: 3),
                                     faces: [SIMD3<Int32>(0, 1, 2)], padding: 0.001, layer: 2)
        let contacts = WearableContacts(locks, game: game, reach: 0.4, solids: false, surfaces: [collar],
                                         response: locks.hair?.contactResponse)
        var hair = HairMotion()
        hair.step(locks, rig: rig, tick: 1, wind: .zero, wetness: 0.6, worldGravity: 0, contacts: contacts)
        let state = try XCTUnwrap(hair.particles)
        for root in stride(from: 0, to: points.count, by: GroomRig.knots) {
            XCTAssertEqual(state[root].point, rig.points[root])
            XCTAssertEqual(state[root].prior, rig.points[root])
        }
        XCTAssertGreaterThan(state.last!.point.z, 0.01)
        let report = try XCTUnwrap(contacts.solve).report
        XCTAssertGreaterThan(report.fabric, 0)
        XCTAssertLessThanOrEqual(report.faceTests, 5 * points.count)
        XCTAssertTrue(hair.valid(guideCount: count))
    }
}
