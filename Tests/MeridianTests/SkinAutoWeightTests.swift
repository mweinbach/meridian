import XCTest
@testable import Meridian

final class SkinAutoWeightTests: XCTestCase {
    /// A pelvis with two square legs 0.2 m apart, and a skeleton whose right
    /// side is mirrored from the left.
    static func trousers() throws -> (ShapeRecipe, Skeleton) {
        let legs = PolySelector(kind: "subtract", of: [.faces(facing: V3(0, -1, 0)),
                                                       PolySelector(kind: "box", element: .face, low: V3(-0.09, 0, -1), high: V3(0.09, 2, 1))])
        var edits = [PolyEdit(kind: "transform", select: .all(.vertex), offset: V3(0, 1.15, 0), scale: V3(1, 0.3, 0.4)),
                     PolyEdit(kind: "bisect", point: V3(-0.1, 0, 0), normal: V3(1, 0, 0)),
                     PolyEdit(kind: "bisect", point: V3(0.1, 0, 0), normal: V3(1, 0, 0))]
        edits += [PolyEdit](repeating: PolyEdit(kind: "extrude", select: legs, amount: 0.125), count: 8)
        var rig = Skeleton(joints: [SkeletonJoint(name: "hips", position: V3(0, 1.15, 0))])
        try rig.add(SkeletonJoint(name: "thigh.L", parent: "hips"), head: V3(-0.3, 1, 0))
        try rig.add(SkeletonJoint(name: "shin.L", parent: "thigh.L", tail: V3(0, -0.5, 0)), head: V3(-0.3, 0.5, 0))
        XCTAssertEqual(try rig.mirror("thigh.L"), ["thigh.R", "shin.R"])
        return (ShapeRecipe(kind: "box", edits: edits), try rig.validated())
    }

    private func bound(_ recipe: ShapeRecipe, _ rig: Skeleton, _ auto: AutoWeights, skinning: SkinBinding.Skinning? = nil) throws -> (Game, AutoWeights.Report) {
        let game = Game(terrain: false)
        try game.modelShape(recipe, as: "shape")
        try game.setSkeleton(rig, named: "rig")
        let report = try game.bind(shape: "shape", to: "rig", as: "body", weights: auto, skinning: skinning)
        try game.upsert(Entity(id: "hero", mesh: "body", position: .zero))
        return (game, report)
    }

    private func table(_ game: Game) throws -> WeightTable {
        let binding = try XCTUnwrap(game.bindings["body"])
        return WeightTable(binding.weights, skeleton: try XCTUnwrap(game.skeletons["rig"]), count: binding.vertices)
    }

    /// Pose `joint` by a fixed offset and return the posed render vertices.
    private func posed(_ game: Game, _ joint: String, yaw: Double = 0, pitch: Double = 0, roll: Double = 0) throws -> [Vertex] {
        let values = [yaw, pitch, roll]
        try game.setPoseClip(PoseClip(model: "body", duration: 1, joints: [JointCurves(joint: joint, rotation: values.map {
            Curve(keys: [CurveKey(tick: 0, value: $0, interpolation: .linear)])
        })]), named: "Pose")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Pose"
        try game.upsert(hero)
        return try RigFixture.posed(game)
    }

    private func volume(_ vertices: [Vertex], _ indices: [UInt32]) -> Float {
        var six: Float = 0
        for t in stride(from: 0, to: indices.count, by: 3) {
            six += dot(vertices[Int(indices[t])].position, cross(vertices[Int(indices[t + 1])].position, vertices[Int(indices[t + 2])].position))
        }
        return six / 6
    }

    func testWeightsAreDeterministicNormalisedAndCapped() throws {
        let (recipe, rig) = try Self.trousers()
        for method in AutoWeights.Method.allCases {
            let (game, report) = try bound(recipe, rig, AutoWeights(method: method))
            let (again, _) = try bound(recipe, rig, AutoWeights(method: method))
            XCTAssertEqual(game.bindings["body"], again.bindings["body"])
            XCTAssertEqual(try game.save(), try again.save())
            let weights = try table(game)
            XCTAssertEqual(report.vertices, weights.count)
            XCTAssertEqual(report.joints, 5, "\(method)")
            XCTAssertEqual(weights.unweighted, 0)
            for v in 0..<weights.count {
                XCTAssertEqual(weights.total(v), 1, accuracy: 1e-5)
                XCTAssertLessThanOrEqual(weights.joints.indices.filter { weights[v, $0] > 0 }.count, 4)
            }
            // Left and right mirror each other.
            let cage = try game.bindingCage("body")
            let left = try XCTUnwrap(rig.index(of: "shin.L")), right = try XCTUnwrap(rig.index(of: "shin.R"))
            for (v, p) in cage.positions.enumerated() {
                let twin = try XCTUnwrap(cage.positions.firstIndex { length($0 - V3(-p.x, p.y, p.z)) < 1e-5 })
                XCTAssertEqual(weights[v, left], weights[twin, right], accuracy: 1e-4, "\(method) \(p)")
            }
        }
        XCTAssertThrowsError(try bound(recipe, rig, AutoWeights(smoothing: 99)))
        XCTAssertThrowsError(try bound(recipe, rig, AutoWeights(joints: ["nope"])))
    }

    /// Measured, not assumed: how much one leg's joints pull on the other.
    func testHeatKeepsLegsApartWhereDistanceBleeds() throws {
        let (recipe, rig) = try Self.trousers()
        var bleed: [AutoWeights.Method: (thigh: Float, shin: Float, drift: Float)] = [:]
        for method in AutoWeights.Method.allCases {
            let (game, report) = try bound(recipe, rig, AutoWeights(method: method))
            let weights = try table(game), cage = try game.bindingCage("body")
            let other = ["thigh.L", "shin.L"].map { rig.index(of: $0)! }
            // The right leg below the crotch, and its lower half alone.
            var thigh: Float = 0, shin: Float = 0
            for (v, p) in cage.positions.enumerated() where p.x > 0.05 && p.y < 0.95 {
                let stray = other.reduce(0) { $0 + weights[v, $1] }
                thigh = max(thigh, stray)
                if p.y < 0.55 { shin = max(shin, stray) }
            }
            let rest = try XCTUnwrap(game.model("body")).parts[0].mesh.vertices
            let swung = try posed(game, "thigh.L", pitch: 0.8)
            var drift: Float = 0
            for (a, b) in zip(rest, swung) where a.position.x > 0.05 && a.position.y < 0.95 { drift = max(drift, length(a.position - b.position)) }
            bleed[method] = (thigh, shin, drift)
            print("two legs, \(method): worst left-leg weight on the right leg \(thigh) (below the knee \(shin)), " +
                  "right leg drift \(drift) m when the left thigh swings 0.8 rad; \(report)")
        }
        let heat = try XCTUnwrap(bleed[.heat]), distance = try XCTUnwrap(bleed[.distance])
        // Heat still shares a little across the crotch, where the surface connects the legs.
        XCTAssertLessThan(heat.thigh, 0.06)
        XCTAssertLessThan(heat.shin, 0.02)
        XCTAssertLessThan(heat.drift, 0.01)
        XCTAssertGreaterThan(distance.shin, 0.1)
        XCTAssertGreaterThan(distance.drift, 0.05)
    }

    /// The tube's cap centres lie on the bones, where heat is unbounded. The
    /// solve must still diffuse: a step at the joint would mean it stopped early.
    func testHeatSpreadsAcrossAJointWhenVerticesLieOnBones() throws {
        let (game, report) = try bound(RigFixture.tube(), RigFixture.arm(), AutoWeights(method: .heat))
        let weights = try table(game), cage = try game.bindingCage("body")
        let lower = try XCTUnwrap(weights.joints.firstIndex(of: "lower"))
        XCTAssertTrue(cage.positions.contains { length($0) < 1e-6 }, "a cap centre sits on the root joint")
        XCTAssertGreaterThan(report.iterations, 10)
        func ring(_ y: Float) -> [Float] { cage.positions.indices.filter { abs(cage.positions[$0].y - y) < 1e-4 && length(cage.positions[$0]) > 0.1 }.map { weights[$0, lower] } }
        // Even at the joint, then falling off by about half a ring at a time on both sides.
        for w in ring(1) { XCTAssertEqual(w, 0.5, accuracy: 0.01) }
        for w in ring(0.875) { XCTAssertEqual(w, 0.27, accuracy: 0.03) }
        for w in ring(1.125) { XCTAssertEqual(w, 0.73, accuracy: 0.03) }
        for w in ring(0.5) { XCTAssertEqual(w, 0.04, accuracy: 0.02) }
        XCTAssertEqual(ring(1).count, 12)
    }

    /// Elbow bent 90°, and the forearm twisted, on a tube of radius 0.2.
    func testElbowBendAndTwistAreMeasured() throws {
        let rig = RigFixture.arm()
        for method in AutoWeights.Method.allCases {
            for skinning in SkinBinding.Skinning.allCases {
                let (game, _) = try bound(RigFixture.tube(), rig, AutoWeights(method: method), skinning: skinning)
                let mesh = try XCTUnwrap(game.model("body")).parts[0].mesh
                let rest = volume(mesh.vertices, mesh.indices)
                let bent = try posed(game, "lower", pitch: .pi / 2)
                let loss = 1 - volume(bent, mesh.indices) / rest
                // The elbow ring started 0.2 m from the joint at (0, 1, 0).
                let ring = mesh.vertices.indices.filter { abs(mesh.vertices[$0].position.y - 1) < 1e-4 }
                func radius(_ pose: [Vertex]) -> Float { ring.map { length(pose[$0].position - V3(0, 1, 0)) }.min()! / 0.2 }
                let quarter = radius(try posed(game, "lower", yaw: .pi / 2)), half = radius(try posed(game, "lower", yaw: .pi * 0.99))
                print("elbow, \(method) \(skinning): volume loss at 90° \(loss * 100)%, thinnest elbow radius \(radius(bent)) of rest; " +
                      "twist 90° radius \(quarter), twist 178° radius \(half)")
                XCTAssertLessThan(abs(loss), 0.09)
                if skinning == .dualQuaternion {
                    XCTAssertGreaterThan(quarter, 0.95)
                    XCTAssertGreaterThan(half, 0.95)
                } else {
                    // Linear blending at an even split shrinks the ring by cos(twist / 2).
                    XCTAssertEqual(quarter, cos(.pi / 4), accuracy: 0.05)
                    XCTAssertLessThan(half, 0.1)
                }
            }
        }
    }
}
