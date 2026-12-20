import Foundation
import XCTest
@testable import Meridian

final class JointDriverTests: XCTestCase {
    private func makeRiggedGame() throws -> Game {
        let game = Game(terrain: false)
        game.usesRecordedAudio = false
        try game.modelShape(RigFixture.tube(), as: "tube")
        let rig = Skeleton(joints: [
            SkeletonJoint(name: "upper", tail: V3(0, 1, 0)),
            SkeletonJoint(name: "lower", parent: "upper", position: V3(0, 1, 0), tail: V3(0, 0.8, 0)),
            SkeletonJoint(name: "hand", parent: "lower", position: V3(0, 0.8, 0), tail: V3(0, 0.2, 0)),
        ])
        try game.setSkeleton(rig, named: "rig")
        _ = try game.bind(shape: "tube", to: "rig", as: "arm", weights: AutoWeights(method: .distance))
        try game.upsert(Entity(id: "hero", mesh: "arm", position: .zero))
        try game.upsert(Entity(id: "slider", mesh: "cube", position: D3(0.5, 0, 0)))
        try game.upsert(Entity(id: "box", mesh: "cube", position: D3(0, 1, 2)))
        return game
    }

    func testDriverTargetJSONBitIdenticalAndJointRoundTrip() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()

        let prop = DriverTarget.property(target: .entity("car"), path: "position", channel: 1)
        let propJSON = String(decoding: try encoder.encode(prop), as: UTF8.self)
        XCTAssertEqual(propJSON, #"{"channel":1,"kind":"property","path":"position","target":"entity:car"}"#)
        XCTAssertEqual(try decoder.decode(DriverTarget.self, from: Data(propJSON.utf8)), prop)

        let propNoCh = DriverTarget.property(target: .camera, path: "yaw", channel: nil)
        let propNoChJSON = String(decoding: try encoder.encode(propNoCh), as: UTF8.self)
        XCTAssertEqual(propNoChJSON, #"{"kind":"property","path":"yaw","target":"camera"}"#)

        let sk = DriverTarget.shapeKey(entity: "face", shapeKey: "smile")
        let skJSON = String(decoding: try encoder.encode(sk), as: UTF8.self)
        XCTAssertEqual(skJSON, #"{"entity":"face","kind":"shapeKey","shapeKey":"smile"}"#)
        XCTAssertEqual(try decoder.decode(DriverTarget.self, from: Data(skJSON.utf8)), sk)

        for ch in DriverJointChannel.allCases {
            let jt = DriverTarget.joint(entity: "hero", joint: "upper", channel: ch)
            let data = try encoder.encode(jt)
            XCTAssertEqual(try decoder.decode(DriverTarget.self, from: data), jt)
        }

        // Inferred kind without explicit "kind".
        let inferred = try decoder.decode(DriverTarget.self,
                                          from: Data(#"{"entity":"hero","joint":"upper","channel":"rotY"}"#.utf8))
        XCTAssertEqual(inferred, .joint(entity: "hero", joint: "upper", channel: .rotY))

        // Invalid combinations rejected.
        let badPayloads = [
            #"{"kind":"joint","entity":"hero","joint":"upper","channel":"scaleX"}"#,
            #"{"kind":"joint","entity":"hero","joint":"upper"}"#,
            #"{"kind":"joint","entity":"hero","joint":"upper","channel":"rotX","path":"yaw"}"#,
            #"{"kind":"joint","entity":"hero","joint":"upper","channel":"rotX","shapeKey":"a"}"#,
            #"{"kind":"property","target":"entity:hero","path":"yaw","joint":"upper"}"#,
            #"{"kind":"shapeKey","entity":"hero","shapeKey":"a","channel":"rotX"}"#,
            #"{"kind":"shapeKey","entity":"hero","shapeKey":"a","joint":"upper"}"#,
            #"{"kind":"bogus"}"#,
        ]
        for raw in badPayloads {
            XCTAssertThrowsError(try decoder.decode(DriverTarget.self, from: Data(raw.utf8)), raw)
        }
    }

    func testValidationAndDuplicateCanonicalTargets() throws {
        let game = try makeRiggedGame()
        let v = DriverVariable.property("x", target: .entity("slider"), path: "position", channel: 0)

        // Missing entity.
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "missingEnt", target: .joint(entity: "ghost", joint: "upper", channel: .rotX),
            variables: [v], expression: "x"
        )))
        // Unrigged entity (no bound skeleton).
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "unrigged", target: .joint(entity: "box", joint: "upper", channel: .rotX),
            variables: [v], expression: "x"
        ))) { err in
            XCTAssertTrue("\(err)".contains("bound skeleton"), "\(err)")
        }
        // Missing joint.
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "missingJoint", target: .joint(entity: "hero", joint: "nope", channel: .rotX),
            variables: [v], expression: "x"
        )))

        // Valid driver.
        try game.setDriver(PropertyDriver(
            name: "d1", target: .joint(entity: "hero", joint: "upper", channel: .rotX),
            variables: [v], expression: "x"
        ))
        // Duplicate canonical target rejected atomically.
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "d2", target: .joint(entity: "hero", joint: "upper", channel: .rotX),
            variables: [v], expression: "x * 2"
        )))
        // Different channel on the same joint is allowed.
        try game.setDriver(PropertyDriver(
            name: "d3", target: .joint(entity: "hero", joint: "upper", channel: .rotY),
            variables: [v], expression: "x * -1"
        ))
        XCTAssertEqual(game.drivers?.count, 2)
    }

    func testJointChannelsFeedConstraintsAndDownstreamDrivers() throws {
        let game = try makeRiggedGame()
        try game.setDriver(PropertyDriver(
            name: "rotX",
            target: .joint(entity: "hero", joint: "upper", channel: .rotX),
            variables: [.property("x", target: .entity("slider"), path: "position", channel: 0)],
            expression: "x"
        ))
        try game.setDriver(PropertyDriver(
            name: "rotY",
            target: .joint(entity: "hero", joint: "upper", channel: .rotY),
            variables: [.jointAngle("a", entity: "hero", joint: "upper", axis: .x)],
            expression: "a * 0.5"
        ))
        try game.setDriver(PropertyDriver(
            name: "posZ",
            target: .joint(entity: "hero", joint: "lower", channel: .posZ),
            variables: [.property("x", target: .entity("slider"), path: "position", channel: 0)],
            expression: "x * 0.4"
        ))
        // Downstream constraint: hand copies lower's local X/Y/Z? Use aim on hand targeting box so hand rotates after upper/lower.
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .dampedTrack, joint: "hand", target: PoseTarget(entity: "box"), trackAxis: "+Y")
        ]), on: "hero")
        // Downstream property driver reading constrained hand angle.
        try game.setDriver(PropertyDriver(
            name: "readout",
            target: .property(target: .entity("box"), path: "emissionStrength"),
            variables: [.jointAngle("h", entity: "hero", joint: "hand", axis: .angle)],
            expression: "h"
        ))

        let order = game.driverEvaluationOrder()
        XCTAssertLessThan(order.firstIndex(of: "rotX")!, order.firstIndex(of: "rotY")!)
        XCTAssertLessThan(order.firstIndex(of: "rotX")!, order.firstIndex(of: "readout")!)
        XCTAssertLessThan(order.firstIndex(of: "posZ")!, order.firstIndex(of: "readout")!)

        let evals = Dictionary(uniqueKeysWithValues: try game.evaluateDrivers().map { ($0.name, $0) })
        XCTAssertEqual(evals["rotX"]?.value ?? 0, 0.5, accuracy: 1e-6)
        XCTAssertEqual(evals["rotY"]?.value ?? 0, 0.25, accuracy: 1e-6)
        XCTAssertEqual(evals["posZ"]?.value ?? 0, 0.2, accuracy: 1e-6)
        XCTAssertGreaterThan(evals["readout"]?.value ?? 0, 0.1)

        // Verify joints(of:) and jointPosition reflect driven joint and attached child follows its delta.
        let joints = try game.joints(of: "hero")
        let lowerInfo = try XCTUnwrap(joints.first { $0.name == "lower" })
        XCTAssertEqual(lowerInfo.offset.translation[2], 0.2, accuracy: 1e-5)
        let handInfo = try XCTUnwrap(joints.first { $0.name == "hand" })
        let handRest = D3(handInfo.restModel.translation[0], handInfo.restModel.translation[1], handInfo.restModel.translation[2])
        var charm = Entity(id: "charm", mesh: "cube", position: handRest, scale: V3(repeating: 0.1), parent: "hero")
        charm.joint = "hand"
        try game.upsert(charm)
        let handPos = try XCTUnwrap(game.jointPosition("hand", on: "hero"))
        let charmPos = try XCTUnwrap(game.presentedEntity("charm")?.position)
        XCTAssertLessThan((handPos - charmPos).norm, 1e-5)
    }

    func testCycleDetectionAndDeterministicMessages() throws {
        let game = try makeRiggedGame()
        // Self-loop on same channel.
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "selfX",
            target: .joint(entity: "hero", joint: "upper", channel: .rotX),
            variables: [.jointAngle("a", entity: "hero", joint: "upper", axis: .x)],
            expression: "a + 0.1"
        ))) { err in
            XCTAssertTrue("\(err)".contains("selfX -> selfX"), "\(err)")
        }
        // Self-loop via total `.angle`.
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "selfAng",
            target: .joint(entity: "hero", joint: "upper", channel: .rotZ),
            variables: [.jointAngle("a", entity: "hero", joint: "upper", axis: .angle)],
            expression: "a"
        ))) { err in
            XCTAssertTrue("\(err)".contains("selfAng -> selfAng"), "\(err)")
        }
        // Two-driver cycle a -> b -> a.
        try game.setDriver(PropertyDriver(
            name: "a",
            target: .joint(entity: "hero", joint: "upper", channel: .rotX),
            variables: [.jointAngle("v", entity: "hero", joint: "upper", axis: .y)],
            expression: "v"
        ))
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "b",
            target: .joint(entity: "hero", joint: "upper", channel: .rotY),
            variables: [.jointAngle("v", entity: "hero", joint: "upper", axis: .x)],
            expression: "v"
        ))) { err in
            XCTAssertTrue("\(err)".contains("a -> b -> a"), "\(err)")
        }
        try game.removeDriver("a")

        // Spatial cycle: driving upper while reading distance to descendant hand.
        XCTAssertThrowsError(try game.setDriver(PropertyDriver(
            name: "spCycle",
            target: .joint(entity: "hero", joint: "upper", channel: .rotX),
            variables: [.distance("d", a: PoseTarget(entity: "hero", joint: "hand"), b: PoseTarget(entity: "box"))],
            expression: "d"
        ))) { err in
            XCTAssertTrue("\(err)".contains("spCycle -> spCycle"), "\(err)")
        }
        // Spatial non-cycle: driving lower while reading distance to ancestor upper.
        XCTAssertNoThrow(try game.setDriver(PropertyDriver(
            name: "spOk",
            target: .joint(entity: "hero", joint: "lower", channel: .rotX),
            variables: [.distance("d", a: PoseTarget(entity: "hero", joint: "upper"), b: PoseTarget(entity: "box"))],
            expression: "d * 0.1"
        )))
    }

    func testSkeletonRenameAndEntityMaintenance() throws {
        let game = try makeRiggedGame()
        let otherRig = Skeleton(joints: [
            SkeletonJoint(name: "upper"),
            SkeletonJoint(name: "lower", parent: "upper", position: V3(0, 1, 0)),
        ])
        try game.setSkeleton(otherRig, named: "otherRig")
        _ = try game.bind(shape: "tube", to: "otherRig", as: "otherArm", weights: AutoWeights(method: .distance))
        try game.upsert(Entity(id: "other", mesh: "otherArm", position: D3(3, 0, 0)))

        try game.setDriver(PropertyDriver(
            name: "driveLower",
            target: .joint(entity: "hero", joint: "lower", channel: .rotX),
            variables: [.property("x", target: .entity("slider"), path: "position", channel: 0)],
            expression: "x"
        ))
        try game.setDriver(PropertyDriver(
            name: "readLower",
            target: .joint(entity: "hero", joint: "hand", channel: .rotX),
            variables: [.jointAngle("a", entity: "hero", joint: "lower", axis: .x)],
            expression: "a * 0.5"
        ))
        try game.setDriver(PropertyDriver(
            name: "otherLower",
            target: .joint(entity: "other", joint: "lower", channel: .rotX),
            variables: [.property("x", target: .entity("slider"), path: "position", channel: 0)],
            expression: "x"
        ))

        // Without rewriteReferences, fails naming the driver.
        XCTAssertThrowsError(try game.renameJoint("lower", to: "forearm", in: "rig", rewriteReferences: false)) { err in
            XCTAssertTrue("\(err)".contains("driveLower"), "\(err)")
        }

        // With rewriteReferences, rewrites both target and variable on hero, leaving other untouched.
        try game.renameJoint("lower", to: "forearm", in: "rig", rewriteReferences: true)
        let byName = Dictionary(uniqueKeysWithValues: (game.drivers ?? []).map { ($0.name, $0) })
        XCTAssertEqual(byName["driveLower"]?.target, .joint(entity: "hero", joint: "forearm", channel: .rotX))
        XCTAssertEqual(byName["readLower"]?.variables.first?.joint, "forearm")
        XCTAssertEqual(byName["otherLower"]?.target, .joint(entity: "other", joint: "lower", channel: .rotX))
        XCTAssertEqual(try game.evaluateDrivers(names: ["readLower"]).first?.value ?? 0, 0.25, accuracy: 1e-5)

        // Entity rename rewrites DriverTarget.joint (matching Game's renameLoopTargets convention).
        var runner = try XCTUnwrap(game.entities["hero"])
        runner.id = "runner"
        try game.upsert(runner)
        game.renameLoopTargets("hero", to: "runner")
        XCTAssertTrue(game.remove("hero"))
        let afterRename = Dictionary(uniqueKeysWithValues: (game.drivers ?? []).map { ($0.name, $0) })
        XCTAssertEqual(afterRename["driveLower"]?.target, .joint(entity: "runner", joint: "forearm", channel: .rotX))

        // Removing driven entity fails.
        XCTAssertFalse(game.remove("runner"))

        // Dropping a driven joint from skeleton fails atomically.
        var trimmed = try XCTUnwrap(game.skeletons["otherRig"])
        trimmed.joints.removeAll { $0.name == "lower" }
        XCTAssertThrowsError(try game.setSkeleton(trimmed, named: "otherRig"))
        XCTAssertNotNil(game.skeletons["otherRig"]?.joints.first { $0.name == "lower" })
    }
}
