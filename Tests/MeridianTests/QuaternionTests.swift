import XCTest
@testable import Meridian

final class QuaternionTests: XCTestCase {
    private func assertClose(_ a: D3, _ b: D3, _ accuracy: Double = 1e-12, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThan((a - b).absolute.max(), accuracy, "\(a) vs \(b)", file: file, line: line)
    }

    private func assertSameRotation(_ a: Quaternion, _ b: Quaternion, _ accuracy: Double = 1e-12,
                                    file: StaticString = #filePath, line: UInt = #line) {
        let dot = a.x*b.x + a.y*b.y + a.z*b.z + a.w*b.w
        XCTAssertEqual(abs(dot), 1, accuracy: accuracy, file: file, line: line)
    }

    private let samples: [(pitch: Float, yaw: Float, roll: Float)] = [
        (0, 0, 0), (0, 0.7, 0), (0.4, 0, 0), (0, 0, -1.1), (0.31, 0.6, 0.2), (-1.2, 2.9, 3.0), (1.5, -2.2, -0.4),
        (0.0001, -3.1, 1e-5)
    ]

    func testMultiplicationComposesRightToLeftAndConjugateInverts() {
        let quarterY = Quaternion(axis: D3(0, 1, 0), angle: .pi / 2)
        let quarterX = Quaternion(axis: D3(1, 0, 0), angle: .pi / 2)
        assertClose(quarterY.rotate(D3(0, 0, 1)), D3(1, 0, 0))
        // X first lifts +Y onto +Z, which the turn about Y then carries to +X.
        assertClose((quarterY * quarterX).rotate(D3(0, 1, 0)), D3(1, 0, 0))
        assertClose((quarterX * quarterY).rotate(D3(0, 1, 0)), D3(0, 0, 1))
        let q = Quaternion(pitch: 0.3, yaw: -1.2, roll: 2.2)
        let v = D3(0.4, -1.7, 2.5)
        assertClose(q.conjugate.rotate(q.rotate(v)), v)
        assertSameRotation(q * q.conjugate, .identity)
        XCTAssertEqual(q.lengthSquared, 1, accuracy: 1e-15)
        XCTAssertEqual(q.rotate(v).norm, v.norm, accuracy: 1e-14)
    }

    func testEulerConventionMatchesTheSceneBasis() {
        for s in samples {
            let basis = Basis(pitch: s.pitch, yaw: s.yaw, roll: s.roll)
            let q = Quaternion(pitch: Double(s.pitch), yaw: Double(s.yaw), roll: Double(s.roll))
            let axes = q.axes
            assertClose(axes.x, basis.x)
            assertClose(axes.y, basis.y)
            assertClose(axes.z, basis.z)
            assertClose(q.rotate(D3(0.2, -0.5, 1.5)), basis.rotate(D3(0.2, -0.5, 1.5)))
            assertSameRotation(Quaternion(basis), q)
            let angles = q.euler
            assertSameRotation(Quaternion(pitch: angles.pitch, yaw: angles.yaw, roll: angles.roll), q)
            XCTAssertLessThanOrEqual(abs(angles.pitch), .pi / 2)
        }
        // Positive yaw turns local +Z towards −X, the sense of Entity.spin.
        assertClose(Quaternion(pitch: 0, yaw: .pi / 2, roll: 0).rotate(D3(0, 0, 1)), D3(-1, 0, 0))
        let up = Quaternion(pitch: -.pi / 2, yaw: 0.8, roll: 0.3)
        XCTAssertEqual(up.euler.roll, 0)
        assertSameRotation(Quaternion(pitch: up.euler.pitch, yaw: up.euler.yaw, roll: 0), up, 1e-9)
    }

    func testRotationVectorIsTheLogarithmOfTheExponentialMap() {
        for v in [D3(0.3, -0.2, 0.9), D3(0, 3.1, 0), D3(1e-11, 0, -2e-11), D3.zero] {
            let q = Quaternion(rotationVector: v)
            XCTAssertEqual(q.lengthSquared, 1, accuracy: 1e-15)
            assertClose(q.rotationVector, v, 1e-13)
        }
        var q = Quaternion.identity
        let step = D3(0.01, 0.02, -0.005)
        for _ in 0..<100_000 { q = q.turned(by: step) }
        XCTAssertEqual(q.lengthSquared, 1, accuracy: 1e-15)
        assertSameRotation(q, Quaternion(rotationVector: step * 100_000), 1e-9)
    }

    func testSlerpTakesTheShortArcAtConstantSpeed() {
        let a = Quaternion(axis: D3(0, 1, 0), angle: 0.2), b = Quaternion(axis: D3(0, 1, 0), angle: 1.4)
        assertSameRotation(a.slerp(to: b, 0), a)
        assertSameRotation(a.slerp(to: b, 1), b)
        for t in [0.1, 0.25, 0.5, 0.9] {
            assertSameRotation(a.slerp(to: b, t), Quaternion(axis: D3(0, 1, 0), angle: 0.2 + 1.2 * t))
        }
        let far = Quaternion(x: -b.x, y: -b.y, z: -b.z, w: -b.w)
        assertSameRotation(a.slerp(to: far, 0.5), Quaternion(axis: D3(0, 1, 0), angle: 0.8))
        let near = Quaternion(axis: D3(1, 0, 0), angle: 1e-6)
        let mid = Quaternion.identity.slerp(to: near, 0.5)
        XCTAssertEqual(mid.lengthSquared, 1, accuracy: 1e-15)
        assertClose(mid.rotationVector, D3(5e-7, 0, 0), 1e-15)
        let x = Quaternion(pitch: 0.4, yaw: 1.9, roll: -0.7), y = Quaternion(pitch: -1.0, yaw: -0.3, roll: 2.0)
        let whole = (y * x.conjugate).rotationVector.norm
        XCTAssertEqual((x.slerp(to: y, 0.3) * x.conjugate).rotationVector.norm, 0.3 * whole, accuracy: 1e-12)
    }

    func testCodingIsAFourComponentArrayAndValidationRejectsNonUnit() throws {
        let q = Quaternion(pitch: 0.31, yaw: 0.6, roll: 0.2)
        let data = try JSONEncoder().encode(q)
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [Double])
        XCTAssertEqual(written.count, 4)
        for (found, wanted) in zip(written, [q.x, q.y, q.z, q.w]) { XCTAssertEqual(found, wanted, accuracy: 1e-15) }
        XCTAssertEqual(try JSONDecoder().decode(Quaternion.self, from: data), q)
        XCTAssertThrowsError(try JSONDecoder().decode(Quaternion.self, from: Data("[0,0,1]".utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(Quaternion.self, from: Data("[0,0,0,1,0]".utf8)))
        XCTAssertTrue(q.isValid)
        XCTAssertFalse(Quaternion(x: 0, y: 0, z: 0, w: 1.01).isValid)
        XCTAssertFalse(Quaternion(x: .nan, y: 0, z: 0, w: 1).isValid)
        XCTAssertNil(Quaternion(x: 0, y: 0, z: 0, w: 0).normalized)
        let game = Game(terrain: false)
        var bad = Entity(id: "bad", position: .zero)
        bad.orientation = Quaternion(x: 0, y: 0, z: 0, w: 2)
        XCTAssertThrowsError(try game.upsert(bad))
    }

    func testEntityAnglesMirrorTheQuaternionAndAnAngleEditReturnsToAngles() {
        var e = Entity(id: "e", position: .zero, yaw: 0.6, pitch: 0.31, roll: 0.2)
        XCTAssertNil(e.orientation)
        assertSameRotation(e.rotation, Quaternion(pitch: Double(Float(0.31)), yaw: Double(Float(0.6)), roll: Double(Float(0.2))))
        let q = Quaternion(pitch: -0.4, yaw: 2.5, roll: 1.1)
        e.rotation = q
        XCTAssertEqual(e.orientation, q)
        XCTAssertEqual(e.yaw, 2.5, accuracy: 1e-6)
        XCTAssertEqual(e.pitch ?? 0, -0.4, accuracy: 1e-6)
        XCTAssertEqual(e.roll ?? 0, 1.1, accuracy: 1e-6)
        // Rewriting the mirrored value is not an edit.
        let mirrored = (e.yaw, e.pitch)
        e.yaw = mirrored.0
        e.pitch = mirrored.1
        XCTAssertEqual(e.orientation, q)
        e.yaw += 0.25
        XCTAssertNil(e.orientation)
        XCTAssertEqual(e.pitch ?? 0, -0.4, accuracy: 1e-6)
        e.orientation = Quaternion(axis: D3(0, -1, 0), angle: 0.75)
        XCTAssertEqual(e.yaw, 0.75, accuracy: 1e-6)
        XCTAssertNil(e.pitch)
        XCTAssertNil(e.roll)
        e.roll = 0.1
        XCTAssertNil(e.orientation)
        e.orientation = .identity
        e.turn(yaw: 0.5)
        assertSameRotation(e.orientation!, Quaternion(pitch: 0, yaw: 0.5, roll: 0))
        XCTAssertEqual(e.yaw, 0.5, accuracy: 1e-6)
    }

    func testLegacySceneKeepsItsAnglesAndSavesWithoutAQuaternion() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "prop", position: D3(1, 2, 3), yaw: 0.6, pitch: 0.31, roll: 0.2))
        try game.upsert(Entity(id: "child", position: D3(0, 1, 0), yaw: -0.4, parent: "prop"))
        game.step(ticks: 3)
        let saved = try game.save()
        let text = String(decoding: saved, as: UTF8.self)
        XCTAssertFalse(text.contains("orientation"))
        let copy = Game(terrain: false)
        try copy.load(saved)
        XCTAssertEqual(copy.entities, game.entities)
        XCTAssertNil(copy.worldEntity("child")?.orientation)
        XCTAssertEqual(try copy.save(), saved)

        var tilted = try XCTUnwrap(game.entities["prop"])
        tilted.orientation = Quaternion(pitch: 0.2, yaw: 1.0, roll: -0.3)
        try game.upsert(tilted)
        let next = Game(terrain: false)
        try next.load(game.save())
        XCTAssertEqual(next.entities["prop"]?.orientation, tilted.orientation)
        XCTAssertEqual(next.entities["prop"], game.entities["prop"])
    }

    func testHierarchyComposesQuaternionsAndReparentingPreservesTheWorldPose() throws {
        let game = Game(terrain: false), legacy = Game(terrain: false)
        var parent = Entity(id: "parent", position: D3(4, 1, -2), scale: V3(2, 1, 3), yaw: 0.6, pitch: 0.31, roll: 0.2)
        let child = Entity(id: "child", position: D3(0.5, 1, 0.25), yaw: -0.4, parent: "parent", pitch: 0.1)
        try legacy.upsert(parent)
        try legacy.upsert(child)
        parent.orientation = parent.rotation
        try game.upsert(parent)
        try game.upsert(child)
        let exact = try XCTUnwrap(game.worldEntity("child")), angles = try XCTUnwrap(legacy.worldEntity("child"))
        XCTAssertNotNil(exact.orientation)
        XCTAssertNil(angles.orientation)
        assertClose(exact.position, angles.position)
        assertSameRotation(exact.rotation, angles.rotation, 1e-6)
        assertSameRotation(exact.rotation, parent.rotation * child.rotation)

        try game.reparent("child", to: nil)
        let free = try XCTUnwrap(game.entities["child"])
        assertSameRotation(free.rotation, exact.rotation)
        assertClose(free.position, exact.position)
        try game.reparent("child", to: "parent")
        assertSameRotation(try XCTUnwrap(game.worldEntity("child")).rotation, exact.rotation)
        assertSameRotation(try XCTUnwrap(game.entities["child"]).rotation, child.rotation, 1e-9)
    }

    /// A free symmetric body turns at exactly ω per second. Rounding the pose
    /// through single-precision angles every tick loses about 1e-7 rad a tick.
    func testFreeSpinAccumulatesNoSinglePrecisionError() throws {
        let game = Game(terrain: false)
        let omega = V3(0.25, 0.5, -0.125)
        try game.upsert(Entity(id: "ball", mesh: "sphere", position: D3(0, 5, 0),
                               body: Body(gravity: 0, angularVelocity: omega, shape: .sphere)))
        game.step(ticks: 600)
        let ball = try XCTUnwrap(game.entities["ball"])
        let q = try XCTUnwrap(ball.orientation)
        XCTAssertEqual(q.lengthSquared, 1, accuracy: 1e-15)
        assertSameRotation(q, Quaternion(rotationVector: D3(omega) * 10), 1e-11)
        assertSameRotation(ball.rotation, Quaternion(pitch: Double(ball.pitch ?? 0), yaw: Double(ball.yaw),
                                                     roll: Double(ball.roll ?? 0)), 1e-6)
        XCTAssertEqual(ball.body?.angularVelocity, omega)
    }

    func testTumblingBodyContinuesIdenticallyAfterSaveAndFork() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(30, 1, 30), solid: true))
        try game.upsert(Entity(id: "brick", position: D3(0, 3, 0), scale: V3(1.2, 0.4, 0.7), yaw: 0.3,
                               velocity: D3(1.5, 0, -0.5), pitch: 0.2,
                               body: Body(mass: 3, angularVelocity: V3(2, -1, 3))))
        try game.upsert(Entity(id: "vane", position: D3(0.4, 0.3, 0), scale: V3(0.2, 0.6, 0.2), parent: "brick", solid: true))
        game.step(ticks: 37)
        XCTAssertNotNil(game.entities["brick"]?.orientation)
        XCTAssertNotNil(game.worldEntity("vane")?.orientation)
        let copy = Game(terrain: false)
        try copy.load(game.save())
        let fork = try game.fork()
        XCTAssertEqual(copy.entities, game.entities)
        for _ in 0..<150 {
            game.step()
            copy.step()
            fork.step()
            XCTAssertEqual(copy.entities["brick"], game.entities["brick"])
            XCTAssertEqual(fork.entities["brick"], game.entities["brick"])
        }
        XCTAssertEqual(copy.contacts, game.contacts)
        XCTAssertEqual(try copy.save(), try game.save())
    }
}
