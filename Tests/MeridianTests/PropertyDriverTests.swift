import Foundation
import XCTest
@testable import Meridian

final class PropertyDriverTests: XCTestCase {
    private func eval(_ expr: String, _ vars: [String: Double] = [:]) throws -> Double {
        try PropertyDriverExpression.parse(expr).evaluate(vars)
    }

    func testExpressionPrecedenceAssociativityUnaryAndConstants() throws {
        XCTAssertEqual(try eval("2 + 3 * 4"), 14, accuracy: 1e-12)
        XCTAssertEqual(try eval("(2 + 3) * 4"), 20, accuracy: 1e-12)
        XCTAssertEqual(try eval("2 ^ 3 ^ 2"), 512, accuracy: 1e-12, "^ is right-associative")
        XCTAssertEqual(try eval("-2 ^ 2"), -4, accuracy: 1e-12, "unary - binds looser than ^")
        XCTAssertEqual(try eval("(-2) ^ 2"), 4, accuracy: 1e-12)
        XCTAssertEqual(try eval("2 ^ -3"), 0.125, accuracy: 1e-12)
        XCTAssertEqual(try eval("--5 + +3"), 8, accuracy: 1e-12)
        XCTAssertEqual(try eval("10 - 3 - 2"), 5, accuracy: 1e-12)
        XCTAssertEqual(try eval("20 / 4 / 2"), 2.5, accuracy: 1e-12)
        XCTAssertEqual(try eval("7.5 % 2"), 1.5, accuracy: 1e-12)
        XCTAssertEqual(try eval("1.5e2 + 2.5e-1 + .5"), 150.75, accuracy: 1e-12)
        XCTAssertEqual(try eval("pi"), Double.pi, accuracy: 1e-15)
        XCTAssertEqual(try eval("tau"), 2 * Double.pi, accuracy: 1e-15)
        XCTAssertEqual(try eval("e"), exp(1.0), accuracy: 1e-15)
        XCTAssertEqual(try eval("x * 2 + y", ["x": 3, "y": -1]), 5, accuracy: 1e-12)
        let parsed = try PropertyDriverExpression.parse("b + a + b")
        XCTAssertEqual(parsed.variableNames, ["a", "b"])
    }

    func testExpressionFunctionsAndDomainSafety() throws {
        XCTAssertEqual(try eval("abs(-3.5)"), 3.5, accuracy: 1e-12)
        XCTAssertEqual(try eval("sign(-4)"), -1, accuracy: 1e-12)
        XCTAssertEqual(try eval("sign(0)"), 0, accuracy: 1e-12)
        XCTAssertEqual(try eval("sign(7)"), 1, accuracy: 1e-12)
        XCTAssertEqual(try eval("min(3, -2)"), -2, accuracy: 1e-12)
        XCTAssertEqual(try eval("max(3, -2)"), 3, accuracy: 1e-12)
        XCTAssertEqual(try eval("clamp(5, 0, 2)"), 2, accuracy: 1e-12)
        XCTAssertEqual(try eval("clamp(-1, 0, 2)"), 0, accuracy: 1e-12)
        XCTAssertEqual(try eval("clamp(1.25, 0, 2)"), 1.25, accuracy: 1e-12)
        XCTAssertEqual(try eval("floor(2.9)"), 2, accuracy: 1e-12)
        XCTAssertEqual(try eval("ceil(2.1)"), 3, accuracy: 1e-12)
        XCTAssertEqual(try eval("round(2.6)"), 3, accuracy: 1e-12)
        XCTAssertEqual(try eval("sqrt(9)"), 3, accuracy: 1e-12)
        XCTAssertEqual(try eval("sin(pi / 2)"), 1, accuracy: 1e-12)
        XCTAssertEqual(try eval("cos(pi)"), -1, accuracy: 1e-12)
        XCTAssertEqual(try eval("tan(pi / 4)"), 1, accuracy: 1e-12)
        XCTAssertEqual(try eval("asin(1)"), Double.pi / 2, accuracy: 1e-12)
        XCTAssertEqual(try eval("acos(-1)"), Double.pi, accuracy: 1e-12)
        XCTAssertEqual(try eval("atan(1)"), Double.pi / 4, accuracy: 1e-12)
        XCTAssertEqual(try eval("atan2(1, 1)"), Double.pi / 4, accuracy: 1e-12)
        XCTAssertEqual(try eval("exp(1)"), exp(1.0), accuracy: 1e-12)
        XCTAssertEqual(try eval("log(e ^ 3)"), 3, accuracy: 1e-12)
        XCTAssertEqual(try eval("pow(2, 10)"), 1024, accuracy: 1e-12)
        XCTAssertEqual(try eval("lerp(10, 20, 0.25)"), 12.5, accuracy: 1e-12)
        XCTAssertEqual(try eval("smoothstep(0, 1, 0.5)"), 0.5, accuracy: 1e-12)
        XCTAssertEqual(try eval("smoothstep(0, 1, 0.25)"), 0.15625, accuracy: 1e-12)
        XCTAssertEqual(try eval("smoothstep(1, 1, 2)"), 1, accuracy: 1e-12)
        XCTAssertEqual(try eval("smoothstep(1, 1, 0)"), 0, accuracy: 1e-12)
        XCTAssertEqual(try eval("deg(pi)"), 180, accuracy: 1e-12)
        XCTAssertEqual(try eval("rad(180)"), Double.pi, accuracy: 1e-12)
        XCTAssertEqual(try eval("select(1, 10, 20)"), 10, accuracy: 1e-12)
        XCTAssertEqual(try eval("select(0, 10, 20)"), 20, accuracy: 1e-12)
        XCTAssertEqual(try eval("select(-0.1, 10, 20)"), 20, accuracy: 1e-12)

        // Safe domain rules: every undefined / overflowing operation returns finite +0.0.
        let unsafeExprs = [
            "1 / 0", "0 / 0", "5 % 0", "sqrt(-1)", "log(0)", "log(-2)",
            "asin(1.5)", "acos(-2)", "pow(-2, 0.5)", "pow(0, -1)", "exp(1000)", "1e308 * 10", "-0.0"
        ]
        for s in unsafeExprs {
            let v = try eval(s)
            XCTAssertTrue(v.isFinite, "\(s) must be finite")
            XCTAssertEqual(v, 0, "\(s) must return 0")
            XCTAssertEqual(v.bitPattern, Double(0).bitPattern, "\(s) must normalize -0.0 to +0.0")
        }
    }

    func testExpressionSyntaxAndLimits() throws {
        let bad = [
            "", "   ", "1 +", "* 2", "(1 + 2", "1 + 2)", "1.2.3", "1e", "1e+", "1abc",
            "foo(1)", "sin()", "sin(1, 2)", "min(1)", "clamp(1, 2)", "sin", "1 @ 2", "1 2"
        ]
        for s in bad {
            XCTAssertThrowsError(try PropertyDriverExpression.parse(s), "Expected failure for '\(s)'")
        }
        // Length limit: 1024 allowed, 1025 rejected.
        let padded = String(repeating: " ", count: 1023) + "1"
        XCTAssertEqual(try eval(padded), 1)
        let tooLong = String(repeating: " ", count: 1024) + "1"
        XCTAssertThrowsError(try PropertyDriverExpression.parse(tooLong))

        // Depth limit: 32 nested parens allowed (1 + 31 parens = 32), 33 rejected.
        let okDepth = String(repeating: "(", count: 31) + "1" + String(repeating: ")", count: 31)
        XCTAssertEqual(try eval(okDepth), 1)
        let badDepth = String(repeating: "(", count: 32) + "1" + String(repeating: ")", count: 32)
        XCTAssertThrowsError(try PropertyDriverExpression.parse(badDepth))
        let badCalls = String(repeating: "abs(", count: 32) + "1" + String(repeating: ")", count: 32)
        XCTAssertThrowsError(try PropertyDriverExpression.parse(badCalls))
    }

    func testCurveMappedExpressionAndClamp() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "src", position: D3(0.5, 0, 0)))
        try game.upsert(Entity(id: "dst", position: .zero))
        try game.upsert(Entity(id: "dst2", position: .zero))

        let ramp = Curve(keys: [
            CurveKey(tick: 0, value: 0, interpolation: .linear),
            CurveKey(tick: 1, value: 10, interpolation: .linear),
        ])
        // Curve-only driver (no expression).
        try game.setDriver(PropertyDriver(
            name: "curveOnly",
            target: .property(target: .entity("dst"), path: "position", channel: 1),
            variables: [.property("x", target: .entity("src"), path: "position", channel: 0)],
            curve: ramp
        ))
        XCTAssertEqual(try XCTUnwrap(game.presentedEntity("dst")).position.y, 5, accuracy: 1e-12)
        XCTAssertEqual(game.worldEntity("dst")?.position.y, 0, "authored state untouched")

        // Expression + curve + clamp.
        try game.setDriver(PropertyDriver(
            name: "exprAndCurve",
            target: .property(target: .entity("dst2"), path: "position", channel: 1),
            variables: [.property("x", target: .entity("src"), path: "position", channel: 0)],
            expression: "x * 1.6",
            curve: ramp,
            clampMin: 2,
            clampMax: 6
        ))
        // 0.5 * 1.6 = 0.8 -> curve = 8.0 -> clamped to 6.0.
        XCTAssertEqual(try XCTUnwrap(game.presentedEntity("dst2")).position.y, 6, accuracy: 1e-12)

        // Curve-only rejects multiple variables, and clampMin > clampMax is rejected.
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "badMulti",
            target: .property(target: .entity("dst"), path: "position", channel: 2),
            variables: [
                .property("a", target: .entity("src"), path: "position", channel: 0),
                .property("b", target: .entity("src"), path: "position", channel: 1),
            ],
            curve: ramp
        )))
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "badClamp",
            target: .property(target: .entity("dst"), path: "position", channel: 2),
            variables: [.property("x", target: .entity("src"), path: "position", channel: 0)],
            expression: "x",
            clampMin: 5,
            clampMax: 2
        )))
    }

    func testTopologicalChainCycleDuplicateOverlapAndDisabled() throws {
        let game = Game(terrain: false)
        for name in ["s", "a", "b", "c", "d"] {
            try game.upsert(Entity(id: name, position: name == "s" ? D3(2, 0, 0) : .zero))
        }
        // Insert out of dependency order: d, c, b, a.
        try game.setDriver(PropertyDriver(
            name: "d", target: .property(target: .entity("d"), path: "position", channel: 0),
            variables: [.property("v", target: .entity("c"), path: "position", channel: 0)], expression: "v * 2"
        ))
        try game.setDriver(PropertyDriver(
            name: "b", target: .property(target: .entity("b"), path: "position", channel: 0),
            variables: [.property("v", target: .entity("a"), path: "position", channel: 0)], expression: "v * 3"
        ))
        try game.setDriver(PropertyDriver(
            name: "c", target: .property(target: .entity("c"), path: "position", channel: 0),
            variables: [.property("v", target: .entity("b"), path: "position", channel: 0)], expression: "v - 1"
        ))
        try game.setDriver(PropertyDriver(
            name: "a", target: .property(target: .entity("a"), path: "position", channel: 0),
            variables: [.property("v", target: .entity("s"), path: "position", channel: 0)], expression: "v + 1"
        ))
        XCTAssertEqual(game.driverEvaluationOrder(), ["a", "b", "c", "d"])
        // s=2 -> a=3 -> b=9 -> c=8 -> d=16.
        XCTAssertEqual(try XCTUnwrap(game.presentedEntity("d")).position.x, 16, accuracy: 1e-12)

        // Duplicate target rejected atomically.
        let before = game.drivers
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "dup", target: .property(target: .entity("d"), path: "position", channel: 0),
            variables: [.property("v", target: .entity("s"), path: "position", channel: 0)], expression: "v"
        )))
        XCTAssertEqual(game.drivers, before)

        // Overlapping target (rotation[0] vs yaw) rejected.
        try game.setDriver(PropertyDriver(
            name: "rotYaw", target: .property(target: .entity("a"), path: "rotation", channel: 0),
            variables: [.property("v", target: .entity("s"), path: "position", channel: 0)], expression: "v"
        ))
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "scalarYaw", target: .property(target: .entity("a"), path: "yaw"),
            variables: [.property("v", target: .entity("s"), path: "position", channel: 0)], expression: "v"
        )))

        // Cycle rejection naming the cycle (`a -> b -> c -> d -> a` or 2-node).
        let cycleAttempt = PropertyDriver(
            name: "a", target: .property(target: .entity("a"), path: "position", channel: 0),
            variables: [.property("v", target: .entity("d"), path: "position", channel: 0)], expression: "v + 1"
        )
        do {
            try game.setDriver(cycleAttempt)
            XCTFail("Expected cycle error")
        } catch {
            let msg = String(describing: error)
            XCTAssertTrue(msg.contains("a -> b -> c -> d -> a"), "Got: \(msg)")
        }
        // Self-loop rejected.
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "selfLoop", target: .property(target: .entity("s"), path: "position", channel: 1),
            variables: [.property("v", target: .entity("s"), path: "position", channel: 1)], expression: "v + 1"
        )))

        // Disabled driver is skipped (downstream `c` reads `b`'s authored 0 instead of 9).
        try game.setDriver(PropertyDriver(
            name: "b", enabled: false, target: .property(target: .entity("b"), path: "position", channel: 0),
            variables: [.property("v", target: .entity("a"), path: "position", channel: 0)], expression: "v * 3"
        ))
        XCTAssertEqual(try XCTUnwrap(game.presentedEntity("b")).position.x, 0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(game.presentedEntity("c")).position.x, -1, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(game.presentedEntity("d")).position.x, -2, accuracy: 1e-12)

        // Reserved variable name rejected.
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "badVar", target: .property(target: .entity("s"), path: "position", channel: 2),
            variables: [.property("pi", target: .entity("s"), path: "position", channel: 0)], expression: "pi"
        )))
        // Undeclared variable rejected.
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "undefVar", target: .property(target: .entity("s"), path: "position", channel: 2),
            variables: [.property("x", target: .entity("s"), path: "position", channel: 0)], expression: "x + ghost"
        )))
    }

    func testJointAngleDrivesCorrectiveShapeKeyVertices() throws {
        let game = try RigFixture.game()
        let bulge = ShapeKeySource.edits([PolyEdit(kind: "transform", select: PolySelector(
            kind: "box", element: .vertex, low: V3(-1, 1.3, -1), high: V3(1, 3, 1)),
            scale: V3(1.5, 1, 1.5), pivot: .zero)])
        try game.setShapeKey("bulge", on: "arm", from: bulge)
        var clip = RigFixture.bend(pitch: Double.pi / 2)
        clip.loop = false
        try game.setPoseClip(clip, named: "Bend")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Bend"
        try game.upsert(hero)
        // Step to tick 60 where pitch == pi/2.
        game.step(Input(), ticks: 60)
        let bentWithoutDriver = try RigFixture.posed(game).map(\.position)

        // Drive `bulge` directly from `lower` pitch without pre-populating hero.shapeKeys.
        try game.setDriver(PropertyDriver(
            name: "elbowBulge",
            target: .shapeKey(entity: "hero", shapeKey: "bulge"),
            variables: [.jointAngle("bend", entity: "hero", joint: "lower", axis: .pitch)],
            expression: "clamp(abs(bend) / (pi / 2), 0, 1)"
        ))
        // Also verify duplicate detection against `shapeKey.bulge` property path.
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "dupBulge",
            target: .property(target: .entity("hero"), path: "shapeKey.bulge"),
            variables: [.jointAngle("bend", entity: "hero", joint: "lower", axis: .angle)],
            expression: "bend"
        )))
        let evals = try game.evaluateDrivers(names: ["elbowBulge"])
        XCTAssertEqual(evals[0].variables["bend"] ?? 0, Double.pi / 2, accuracy: 1e-4)
        XCTAssertEqual(evals[0].value, 1, accuracy: 1e-4)

        let presented = try XCTUnwrap(game.presentedEntity("hero"))
        XCTAssertEqual(Double(presented.shapeKeys?["bulge"] ?? 0), 1, accuracy: 1e-4)
        XCTAssertNil(game.entities["hero"]?.shapeKeys, "authored entity shapeKeys stay nil")

        let bentWithDriver = try RigFixture.posed(game).map(\.position)
        let maxDisp = zip(bentWithoutDriver, bentWithDriver).map { length($1 - $0) }.max() ?? 0
        XCTAssertGreaterThan(maxDisp, 0.08, "corrective shape key must visibly displace presented mesh vertices")
        // Verify RenderScene draw also carries the displaced vertices.
        let scene = game.frameScene(indirect: false, aspect: 1.5)
        let draw = try XCTUnwrap(scene.draws.first { $0.mesh.vertices.count == bentWithDriver.count })
        XCTAssertEqual(draw.mesh.vertices.map(\.position), bentWithDriver)
    }

    func testDistanceAngleBetweenAndWheelRoll() throws {
        let game = Game(terrain: false)
        game.camera = Camera(position: D3(0, 0, 10))
        try game.upsert(Entity(id: "car", position: D3(0, 0, 0)))
        try game.upsert(Entity(id: "wheel", position: D3(0, 0.5, 0), parent: "car"))
        try game.upsert(Entity(id: "lamp", position: D3(4, 0, 0), emission: V3(1, 0.8, 0.4)))
        try game.upsert(Entity(id: "sensorA", position: .zero, yaw: 0))
        try game.upsert(Entity(id: "sensorB", position: D3(0, 0, 2), yaw: Float.pi / 2))
        try game.upsert(Entity(id: "dial", position: .zero))
        try game.setVisualMaterial(VisualMaterial(color: V3(1, 1, 1), emission: V3(1, 1, 1)), named: "Glow")

        // Wheel rolls by x / radius (radius = 0.5).
        try game.setDriver(PropertyDriver(
            name: "wheelRoll",
            target: .property(target: .entity("wheel"), path: "roll"),
            variables: [.property("x", target: .entity("car"), path: "position", channel: 0)],
            expression: "-x / 0.5"
        ))
        // Distance from car to lamp drives material emissionStrength & lamp scale.
        try game.setDriver(PropertyDriver(
            name: "lampGlow",
            target: .property(target: .material("Glow"), path: "emissionStrength"),
            variables: [.distance("d", a: PoseTarget(entity: "car"), b: PoseTarget(entity: "lamp"))],
            expression: "clamp(10 - d * 2, 0, 10)"
        ))
        try game.setDriver(PropertyDriver(
            name: "lampScale",
            target: .property(target: .entity("lamp"), path: "scale", channel: 1),
            variables: [.distance("d", a: PoseTarget(entity: "car"), b: PoseTarget(entity: "lamp"))],
            expression: "1 + 1 / (d + 1)"
        ))
        // Distance from car to camera.
        try game.setDriver(PropertyDriver(
            name: "camScale",
            target: .property(target: .entity("dial"), path: "scale", channel: 0),
            variables: [.distance("d", a: PoseTarget(entity: "car"), b: PoseTarget(camera: true))],
            expression: "d"
        ))
        // Angle between sensorA +Z and sensorB +Z drives dial.yaw.
        try game.setDriver(PropertyDriver(
            name: "angleDial",
            target: .property(target: .entity("dial"), path: "yaw"),
            variables: [.angleBetween("ang", a: PoseTarget(entity: "sensorA"), b: PoseTarget(entity: "sensorB"))],
            expression: "ang"
        ))
        // Orientation-difference mode drives dial.pitch.
        try game.setDriver(PropertyDriver(
            name: "orientDial",
            target: .property(target: .entity("dial"), path: "pitch"),
            variables: [.angleBetween("ang", a: PoseTarget(entity: "sensorA"), b: PoseTarget(entity: "sensorB"), orientation: true)],
            expression: "ang * 0.5"
        ))

        XCTAssertEqual(game.presentedVisualMaterials["Glow"]?.emissionStrength ?? 0, 2, accuracy: 1e-4)
        XCTAssertEqual(Double(try XCTUnwrap(game.presentedEntity("lamp")).scale.y), 1.2, accuracy: 1e-4)
        XCTAssertEqual(Double(try XCTUnwrap(game.presentedEntity("dial")).scale.x), 10, accuracy: 1e-4)
        XCTAssertEqual(Double(try XCTUnwrap(game.presentedEntity("dial")).yaw), Double.pi / 2, accuracy: 1e-4)
        XCTAssertEqual(Double(try XCTUnwrap(game.presentedEntity("dial")).pitch ?? 0), Double.pi / 4, accuracy: 1e-4)

        // Move car to x = 3 -> distance to lamp = 1, wheel roll = -6 rad.
        var car = try XCTUnwrap(game.entities["car"])
        car.position.x = 3
        try game.upsert(car)
        let wheelEvals = try game.evaluateDrivers(names: ["wheelRoll", "lampGlow"])
        let byName = Dictionary(uniqueKeysWithValues: wheelEvals.map { ($0.name, $0.value) })
        XCTAssertEqual(byName["wheelRoll"] ?? 0, -6, accuracy: 1e-6)
        XCTAssertEqual(byName["lampGlow"] ?? 0, 8, accuracy: 1e-6)
        XCTAssertEqual(game.presentedVisualMaterials["Glow"]?.emissionStrength ?? 0, 8, accuracy: 1e-4)

        // Reference protection & renaming.
        XCTAssertFalse(game.remove("car"))
        try game.renameVisualMaterial("Glow", to: "Beacon")
        XCTAssertEqual(game.drivers?.first { $0.name == "lampGlow" }?.target,
                       .property(target: .material("Beacon"), path: "emissionStrength"))
        try game.setVisualMaterial(nil, named: "Beacon")
        XCTAssertNil(game.drivers?.first { $0.name == "lampGlow" })
    }

    func testDeterminismAndCodableRoundTripOmitsEmpty() throws {
        let empty = Game(terrain: false)
        let emptyBytes = try empty.save()
        XCTAssertFalse(String(decoding: emptyBytes, as: UTF8.self).contains("\"drivers\""))

        let game = Game(terrain: false)
        try game.upsert(Entity(id: "a", position: D3(1.5, 0, 0)))
        try game.upsert(Entity(id: "b", position: .zero))
        try game.setDriver(PropertyDriver(
            name: "zDriver",
            target: .property(target: .entity("b"), path: "position", channel: 1),
            variables: [.property("x", target: .entity("a"), path: "position", channel: 0)],
            expression: "sin(x) * 2 + 0.5",
            clampMin: -2,
            clampMax: 2
        ))
        let bytes1 = try game.save()
        let bytes2 = try game.save()
        XCTAssertEqual(bytes1, bytes2)
        XCTAssertTrue(String(decoding: bytes1, as: UTF8.self).contains("\"drivers\""))

        let restored = Game(terrain: false)
        try restored.load(bytes1)
        XCTAssertEqual(restored.drivers, game.drivers)
        XCTAssertEqual(restored.presentedEntity("b")?.position.y, game.presentedEntity("b")?.position.y)
        XCTAssertEqual(try restored.save(), bytes1)

        try restored.removeDriver("zDriver")
        XCTAssertNil(restored.drivers)
        XCTAssertFalse(String(decoding: try restored.save(), as: UTF8.self).contains("\"drivers\""))
    }

    func testFiveHundredActiveDriversBenchmark() throws {
        let game = Game(terrain: false)
        let count = 500
        try game.upsert(Entity(id: "root", position: D3(0.5, 0, 0)))
        var list: [PropertyDriver] = []
        list.reserveCapacity(count)
        for i in 0..<count {
            let id = String(format: "n%03d", i)
            try game.upsert(Entity(id: id, position: .zero))
            let prev = i == 0 ? "root" : String(format: "n%03d", i - 1)
            list.append(PropertyDriver(
                name: String(format: "d%03d", i),
                target: .property(target: .entity(id), path: "position", channel: 0),
                variables: [.property("v", target: .entity(prev), path: "position", channel: 0)],
                expression: "sin(v) * 0.5 + 0.25"
            ))
        }
        for d in list { try game.setDriver(d) }
        XCTAssertEqual(game.driverEvaluationOrder().count, count)

        let clock = game.poseClock
        // Warmup
        for _ in 0..<10 { _ = game.computeDriverStage(clock: clock, recordEvaluations: false) }
        let iterations = 200
        let timer = ContinuousClock()
        let start = timer.now
        var checksum = 0.0
        for _ in 0..<iterations {
            let stage = game.computeDriverStage(clock: clock, recordEvaluations: false)
            checksum += stage.entities["n499"]?.position.x ?? 0
        }
        let elapsed = start.duration(to: timer.now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
        let msPerFrame = (seconds / Double(iterations)) * 1000.0
        print(String(format: "BENCHMARK_500_DRIVERS: %.4f ms/frame (checksum=%.6f)", msPerFrame, checksum))
        XCTAssertTrue(checksum.isFinite && checksum != 0)
    }
}
