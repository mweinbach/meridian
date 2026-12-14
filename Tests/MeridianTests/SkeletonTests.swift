import XCTest
@testable import Meridian

final class SkeletonTests: XCTestCase {
    private func assertFails(_ joints: [SkeletonJoint], _ fragment: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try Skeleton(joints: joints).validated(), file: file, line: line) {
            XCTAssertTrue("\($0)".contains(fragment), "\($0)", file: file, line: line)
        }
    }

    func testValidationOrdersParentsAndRejectsBadSkeletons() throws {
        // Children may be listed first; any number of roots is a forest in model space.
        let loose = Skeleton(joints: [SkeletonJoint(name: "hand", parent: "arm", position: V3(0, 1, 0)), SkeletonJoint(name: "arm"),
                                      SkeletonJoint(name: "prop", position: V3(2, 0, 0))])
        let ordered = try loose.validated()
        XCTAssertEqual(ordered.joints.map(\.name), ["arm", "prop", "hand"])
        XCTAssertEqual(ordered.restPositions, [.zero, V3(2, 0, 0), V3(0, 1, 0)])
        XCTAssertEqual(try ordered.validated(), ordered)

        assertFails([], "1...1024")
        assertFails([SkeletonJoint(name: " ")], "needs a name")
        assertFails([SkeletonJoint(name: "a"), SkeletonJoint(name: "a")], "Two joints")
        assertFails([SkeletonJoint(name: "a", parent: "b")], "no parent named")
        assertFails([SkeletonJoint(name: "a", parent: "b"), SkeletonJoint(name: "b", parent: "a")], "its own ancestor")
        assertFails([SkeletonJoint(name: "a", parent: "a")], "its own ancestor")
        assertFails([SkeletonJoint(name: "a", position: V3(.nan, 0, 0))], "finite")
        assertFails([SkeletonJoint(name: "a", rotation: Quaternion(x: 0, y: 0, z: 0, w: 2))], "unit rotation")
        assertFails([SkeletonJoint(name: "a", scale: V3(1, 0, 1))], "scale")
        assertFails([SkeletonJoint(name: "a", limit: .init(min: [0, 0, 1], max: [0, 0, 0]))], "limits")

        let json = try JSONEncoder().encode(ordered)
        XCTAssertEqual(try JSONDecoder().decode(Skeleton.self, from: json), ordered)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("rotation"))
    }

    func testJointEditingKeepsModelSpaceRest() throws {
        var rig = Skeleton(joints: [SkeletonJoint(name: "root")])
        try rig.add(SkeletonJoint(name: "a", parent: "root"), head: V3(0, 1, 0))
        try rig.add(SkeletonJoint(name: "b", parent: "a"), head: V3(0, 2, 0))
        try rig.add(SkeletonJoint(name: "c", parent: "b"), head: V3(1, 2, 0))
        XCTAssertThrowsError(try rig.add(SkeletonJoint(name: "a")))
        XCTAssertThrowsError(try rig.add(SkeletonJoint(name: "d", parent: "nope")))
        func head(_ name: String) throws -> V3 { rig.restPositions[try XCTUnwrap(rig.index(of: name))] }

        // Inserting, reparenting and removing leave every other joint where it was.
        try rig.insert("mid", above: "b", head: V3(0, 1.5, 0))
        XCTAssertEqual(rig.joints.first { $0.name == "b" }?.parent, "mid")
        XCTAssertEqual(rig.joints.first { $0.name == "mid" }?.parent, "a")
        XCTAssertLessThan(length(try head("b") - V3(0, 2, 0)), 1e-6)
        try rig.reparent("c", to: "root")
        XCTAssertLessThan(length(try head("c") - V3(1, 2, 0)), 1e-6)
        XCTAssertThrowsError(try rig.reparent("a", to: "b")) { XCTAssertTrue("\($0)".contains("descendants"), "\($0)") }
        XCTAssertEqual(try rig.remove("mid"), "a")
        XCTAssertEqual(rig.joints.first { $0.name == "b" }?.parent, "a")
        XCTAssertLessThan(length(try head("b") - V3(0, 2, 0)), 1e-6)

        // Moving a joint leaves its children in place unless they are told to follow.
        try rig.move("a", head: V3(0.5, 1, 0))
        XCTAssertLessThan(length(try head("b") - V3(0, 2, 0)), 1e-6)
        try rig.move("a", head: V3(0, 1, 0), childrenFollow: true)
        XCTAssertLessThan(length(try head("b") - V3(-0.5, 2, 0)), 1e-6)
        try rig.rename("b", to: "elbow")
        XCTAssertEqual(rig.joints.first { $0.parent == "elbow" }?.name, nil)
        XCTAssertThrowsError(try rig.rename("a", to: "root"))
        XCTAssertEqual(try rig.validated(), rig)
    }

    func testMirrorUsesPoseMirroringNames() throws {
        XCTAssertEqual(Skeleton.mirroredName("LeftArm"), "RightArm")
        XCTAssertEqual(Skeleton.mirroredName("thigh.R"), "thigh.L")
        XCTAssertEqual(Skeleton.mirroredName("L_hand"), "R_hand")
        XCTAssertNil(Skeleton.mirroredName("spine"))

        var rig = Skeleton(joints: [SkeletonJoint(name: "spine")])
        let turn = Quaternion(pitch: 0.2, yaw: 0.3, roll: 0.5)
        try rig.add(SkeletonJoint(name: "arm.L", parent: "spine", rotation: turn, limit: .init(min: [-0.1, -0.2, -0.3], max: [0.4, 0.5, 0.6])),
                    head: V3(0.3, 1, 0.1))
        try rig.add(SkeletonJoint(name: "hand.L", parent: "arm.L", tail: V3(0.2, 0, 0)), head: V3(0.9, 1.1, 0.2))
        XCTAssertEqual(try rig.mirror("arm.L"), ["arm.R", "hand.R"])
        let rest = rig.restWorld
        func world(_ name: String) throws -> GLTFAffine { rest[try XCTUnwrap(rig.index(of: name))] }
        for side in ["arm", "hand"] {
            let left = try world(side + ".L"), right = try world(side + ".R")
            XCTAssertLessThan(length(right.t - left.t * V3(-1, 1, 1)), 1e-6)
            // Rest frames are exact reflections: X turns back, Y and Z mirror.
            XCTAssertLessThan(length(right.x - left.x * V3(1, -1, -1)), 1e-6)
            XCTAssertLessThan(length(right.y - left.y * V3(-1, 1, 1)), 1e-6)
        }
        // A turn about an axis in the mirror plane reverses, so its bounds swap.
        let limit = try XCTUnwrap(rig.joints.first { $0.name == "arm.R" }?.limit)
        XCTAssertEqual(limit.min, [-0.4, -0.2, -0.6])
        XCTAssertEqual(limit.max, [0.1, 0.5, 0.3])
        XCTAssertEqual(rig.joints.first { $0.name == "hand.R" }?.parent, "arm.R")
        // Mirroring again replaces the counterparts; a chain without a side cannot mirror.
        let once = rig
        try rig.mirror("arm.L")
        XCTAssertEqual(try rig.validated().joints.map(\.name).sorted(), once.joints.map(\.name).sorted())
        XCTAssertThrowsError(try rig.mirror("spine"))
    }

    func testSkeletonFromAnImportedModelBindsAModelledShape() throws {
        let game = try PoseClipTests.game()
        let rig = try game.skeleton(ofModel: "courier")
        XCTAssertEqual(try rig.validated(), rig)
        XCTAssertTrue(rig.joints.contains { $0.name == "mixamorig:RightForeArm" })
        let scene = try XCTUnwrap(game.model("courier")?.scene?.rig)
        for (joint, link) in zip(rig.restWorld, scene.links) { XCTAssertLessThan(length(joint.t - link.world.t), 1e-4) }
        try game.setSkeleton(rig, named: "courierRig")
        try game.modelShape(ShapeRecipe(kind: "capsule", radius: 0.3, height: 1.6, edits: [
            PolyEdit(kind: "transform", select: .all(.vertex), offset: V3(0, 0.9, 0))]), as: "blob")
        let report = try game.bind(shape: "blob", to: "courierRig", as: "puppet")
        XCTAssertGreaterThan(report.joints, 3)
        XCTAssertThrowsError(try game.skeleton(ofModel: "cube"))
        // The puppet plays a clip authored for the same joint names.
        try game.setPoseClip(PoseClip(model: "puppet", duration: 30, joints: [
            JointCurves(joint: "mixamorig:Spine", rotation: PoseClipTests.linear([(0, [0, 0, 0]), (30, [0, 0.5, 0])]))]), named: "Bow")
        try game.upsert(Entity(id: "puppet", mesh: "puppet", position: .zero, animation: "Bow"))
        let rest = try XCTUnwrap(game.model("puppet")).parts[0].mesh.vertices
        game.step(Input(), ticks: 29)
        let moved = try RigFixture.posed(game, "puppet")
        XCTAssertGreaterThan(zip(rest, moved).map { length($0.position - $1.position) }.max() ?? 0, 0.1)
        // It borrows the courier's imported clips by retargeting, like any skinned model.
        var borrowed = Entity(id: "borrowed", mesh: "puppet", position: D3(2, 0, 0))
        borrowed.retarget = Retarget(source: "courier", clip: "Wave")
        try game.upsert(borrowed)
        game.step(Input(), ticks: 40)
        let waved = try RigFixture.posed(game, "borrowed")
        XCTAssertGreaterThan(zip(rest, waved).map { length($0.position - $1.position) }.max() ?? 0, 0.05)
    }

    func testJointLimitsHoldUnderConstraintsAndJointEditsFollowBindings() throws {
        var rig = RigFixture.arm()
        rig.joints[1].limit = .init(min: [0, 0, 0], max: [0, 0.5, 0])
        let game = try RigFixture.game()
        try game.setSkeleton(rig, named: "rig")
        try game.setPoseClip(RigFixture.bend(), named: "Bend")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Bend"
        try game.upsert(hero)
        game.step(Input(), ticks: 45)
        func pitch() throws -> Double {
            let entity = try XCTUnwrap(game.presentedEntity("hero")), model = try XCTUnwrap(game.model("arm"))
            let scene = try XCTUnwrap(model.scene), node = scene.rig!.links[scene.rig!.byName["lower"]!].node
            let local = try model.pose(try XCTUnwrap(game.poseClock.sample(entity)), binding: nil, source: nil)
            return (TrackRotation(scene.poses[node].rotation).conjugate * TrackRotation(local[node].rotation)).normalized.angles[1]
        }
        // Clips alone are not limited; any constraint applies the joints' own limits.
        XCTAssertEqual(try pitch(), 0.9, accuracy: 1e-4)
        hero.poseStack = PoseStack(constraints: [PoseConstraint(kind: .limitRotation, limits: [
            JointLimit(joint: "upper", min: [-3, -3, -3], max: [3, 3, 3])])])
        try game.upsert(hero)
        XCTAssertEqual(try pitch(), 0.5, accuracy: 1e-4)
        hero.poseStack = nil
        try game.upsert(hero)

        // Renaming a joint carries weights and clip curves; removing one hands its weights to its parent.
        try game.renameJoint("lower", to: "forearm", in: "rig")
        XCTAssertEqual(game.bindings["arm"]?.weights.map(\.joint), ["forearm", "upper"])
        XCTAssertEqual(game.poseClips["Bend"]?.joints.map(\.joint), ["forearm"])
        XCTAssertEqual(try pitch2(game), 0.9, accuracy: 1e-4)
        XCTAssertThrowsError(try game.removeJoint("forearm", from: "rig")) // the clip still animates it
        hero.animation = nil
        try game.upsert(hero)
        try game.setPoseClip(nil, named: "Bend")
        try game.removeJoint("forearm", from: "rig")
        XCTAssertEqual(game.bindings["arm"]?.weights.map(\.joint), ["upper"])
        XCTAssertTrue(try game.weights(of: "arm").allSatisfy { $0.joints == ["upper"] && abs($0.weights[0] - 1) < 1e-6 })
        XCTAssertThrowsError(try game.removeJoint("upper", from: "rig"))
        XCTAssertThrowsError(try game.setSkeleton(nil, named: "rig")) { XCTAssertTrue("\($0)".contains("arm"), "\($0)") }
        try game.editSkeleton("rig") { try $0.add(SkeletonJoint(name: "tip", parent: "upper"), head: V3(0, 2, 0)) }
        XCTAssertEqual(game.model("arm")?.scene?.rig?.links.map(\.name), ["upper", "tip"])
    }

    private func pitch2(_ game: Game) throws -> Double {
        let entity = try XCTUnwrap(game.presentedEntity("hero")), model = try XCTUnwrap(game.model("arm"))
        let scene = try XCTUnwrap(model.scene), node = scene.rig!.links[scene.rig!.byName["forearm"]!].node
        let local = try model.pose(try XCTUnwrap(game.poseClock.sample(entity)), binding: nil, source: nil)
        return (TrackRotation(scene.poses[node].rotation).conjugate * TrackRotation(local[node].rotation)).normalized.angles[1]
    }
}
