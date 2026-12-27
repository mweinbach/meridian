import XCTest
@testable import Meridian

final class CharacterRigTests: XCTestCase {
    private let id = "hero"
    private let right = ["mixamorig:RightArm", "mixamorig:RightForeArm", "mixamorig:RightHand"]
    private let left = ["mixamorig:LeftArm", "mixamorig:LeftForeArm", "mixamorig:LeftHand"]

    private func straight() throws -> Game {
        let game = Game(terrain: false)
        try game.modelShape(RigFixture.tube(), as: "tube")
        let skeleton = Skeleton(joints: [
            SkeletonJoint(name: "upper", tail: V3(0, 1, 0)),
            SkeletonJoint(name: "lower", parent: "upper", position: V3(0, 1, 0), tail: V3(0, 0.8, 0)),
            SkeletonJoint(name: "hand", parent: "lower", position: V3(0, 0.8, 0), tail: V3(0, 0.2, 0))
        ])
        try game.setSkeleton(skeleton, named: "rig")
        _ = try game.bind(shape: "tube", to: "rig", as: "arm")
        try game.upsert(Entity(id: id, mesh: "arm", position: .zero))
        return game
    }

    private func expectSamePose(_ a: [JointInfo], _ b: [JointInfo], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.map(\.name), b.map(\.name), file: file, line: line)
        func turn(_ angles: [Double]) -> TrackRotation { TrackRotation(yaw: angles[0], pitch: angles[1], roll: angles[2]) }
        for (old, new) in zip(a, b) {
            let delta = D3(old.world.translation) - D3(new.world.translation)
            XCTAssertLessThan((delta * delta).sum().squareRoot(), 0.0001, old.name, file: file, line: line)
            XCTAssertLessThan(turn(old.world.rotation).angle(to: turn(new.world.rotation)), 0.0002, old.name, file: file, line: line)
            for i in 0..<3 {
                XCTAssertEqual(old.world.scale[i], new.world.scale[i], accuracy: 0.0001, old.name, file: file, line: line)
            }
        }
    }

    func testStraightMatchAndHeldIKToFKPreserveSkinAndRest() throws {
        let game = try straight()
        let rest = game.skeletons["rig"], skin = game.bindings["arm"]
        let vertices = try RigFixture.posed(game).map(\.position)
        let group = CharacterGroup(.rightArm, joints: ["upper", "lower", "hand"])
        try game.configureCharacterRig(on: id, groups: [group])
        let original = try game.joints(of: id, tick: 0)
        let matched = try game.keyCharacterControl(on: id, part: .rightArm, at: 0, mode: .ik)
        let goal = try XCTUnwrap(matched.goal)
        XCTAssertGreaterThan(length(cross(goal.target, goal.pole)), 0.1)
        expectSamePose(original, try game.joints(of: id, tick: 0))
        XCTAssertEqual(try RigFixture.posed(game).map(\.position), vertices)
        let target = V3(0.4, 1.45, -0.2)
        try game.keyCharacterControl(on: id, part: .rightArm, at: 0, mode: .ik, target: target, pole: V3(1, 1, -1),
                                     rotation: D3(0.7, 0.2, 0.3))
        let bent = try game.joints(of: id, tick: 0)
        let wrist = try XCTUnwrap(bent.first { $0.name == "hand" })
        XCTAssertLessThan(length(V3(D3(wrist.model.translation)) - target), 0.0001)
        let solved = try RigFixture.posed(game).map(\.position)
        XCTAssertNotEqual(solved, vertices)
        try game.keyCharacterControl(on: id, part: .rightArm, at: 0, mode: .fk)
        expectSamePose(bent, try game.joints(of: id, tick: 0))
        let frozen = try RigFixture.posed(game).map(\.position)
        XCTAssertEqual(solved.count, frozen.count)
        for (a, b) in zip(solved, frozen) { XCTAssertLessThan(length(a - b), 1e-4) }
        XCTAssertEqual(game.skeletons["rig"], rest)
        XCTAssertEqual(game.bindings["arm"], skin)
    }

    func testCourierMatchesThroughAnimatedParentsAndLeavesOtherArmAlone() throws {
        let game = try PoseClipTests.game()
        try game.upsert(Entity(id: "carrier", position: D3(18, 3, -9), scale: V3(2, 1, 1.5), yaw: 0.8))
        var hero = try XCTUnwrap(game.entities[id])
        hero.parent = "carrier"
        hero.position = D3(1, 0.1, -0.5)
        hero.yaw = -0.57
        try game.upsert(hero)
        let suggestions = try game.suggestCharacterRig(on: id)
        let rig = try game.configureCharacterRig(on: id, groups: suggestions.filter { !$0.joints.contains("") })
        XCTAssertEqual(rig.group(.rightArm)?.joints, right)
        XCTAssertEqual(rig.group(.leftArm)?.joints, left)
        XCTAssertNotNil(rig.group(.leftLeg))
        XCTAssertNotNil(rig.group(.rightLeg))
        let chest = try XCTUnwrap(rig.group(.chest)?.joints.first)
        try game.keyPose([chest: JointOffset(rotation: [0.35, 0.12, -0.04]),
                          right[1]: JointOffset(rotation: [0.15, 0.2, 1.05]),
                          right[2]: JointOffset(rotation: [0.3, -0.1, 0.27])],
                         into: .stack(entity: id, sequence: nil), at: 0)
        let original = try game.joints(of: id, tick: 13)
        let beforeKeys = game.entities[id]?.poseStack?.joints
        let match = try game.keyCharacterControl(on: id, part: .rightArm, at: 13, mode: .ik)
        expectSamePose(original, try game.joints(of: id, tick: 13))
        XCTAssertNil(try game.characterRig(on: id)?.group(.rightArm)?.sample(at: 12.999))
        let goal = try XCTUnwrap(match.goal)
        try game.keyCharacterControl(on: id, part: .rightArm, at: 30, mode: .ik,
                                     target: goal.target + V3(0.04, -0.08, 0.06))
        let moving = try game.joints(of: id, tick: 22)
        let earlier = try game.joints(of: id, tick: 21)
        try game.keyCharacterControl(on: id, part: .rightArm, at: 22, mode: .fk)
        expectSamePose(moving, try game.joints(of: id, tick: 22))
        expectSamePose(earlier, try game.joints(of: id, tick: 21))
        let arm = try XCTUnwrap(game.characterRig(on: id)?.group(.rightArm))
        XCTAssertEqual(arm.sample(at: 21.9)?.mode, .ik)
        XCTAssertEqual(arm.sample(at: 22)?.mode, .fk)
        XCTAssertEqual(arm.sample(at: 30)?.mode, .ik)
        XCTAssertEqual(game.entities[id]?.poseStack?.joints, beforeKeys)
        XCTAssertEqual(original.filter { left.contains($0.name) }, moving.filter { left.contains($0.name) })
        let mirrored = try game.mirroredPose([right[1]: JointOffset(rotation: [0.1, -0.6, 0.12])], model: "courier")
        try game.keyCharacterControl(on: id, part: .leftArm, at: 24, mode: .fk)
        try game.keyPose([left[1]: try XCTUnwrap(mirrored[left[1]])], into: .stack(entity: id, sequence: nil), at: 24)
        let mirroredPose = try game.joints(of: id, tick: 24)
        try game.keyCharacterControl(on: id, part: .leftArm, at: 24, mode: .ik)
        expectSamePose(mirroredPose, try game.joints(of: id, tick: 24))
    }

    func testFootStaysPlantedAsBodyMovesAndUnkeyRevealsSourceTracks() throws {
        let game = try PoseClipTests.game()
        let maps = try game.suggestCharacterRig(on: id)
        let leg = try XCTUnwrap(maps.first { $0.part == .leftLeg })
        let hips = try XCTUnwrap(maps.first { $0.part == .hips })
        try game.configureCharacterRig(on: id, groups: [leg, hips])
        let foot = leg.joints[2]
        let initial = try game.joints(of: id, tick: 0)
        let match = try game.keyCharacterControl(on: id, part: .leftLeg, at: 0, mode: .ik)
        let goal = try XCTUnwrap(match.goal)
        let root = try XCTUnwrap(initial.first { $0.name == leg.joints[0] })
        let down = normalized(goal.target - V3(D3(root.model.translation)))
        try game.keyCharacterControl(on: id, part: .hips, at: 8, mode: .fk, translation: D3(down) * 0.025)
        let planted = try game.joints(of: id, tick: 8)
        let ankle = try XCTUnwrap(planted.first { $0.name == foot })
        XCTAssertLessThan(length(V3(D3(ankle.model.translation)) - goal.target), 0.0002)
        XCTAssertNotEqual(planted.first { $0.name == hips.joints[0] }, initial.first { $0.name == hips.joints[0] })
        try game.keyCharacterControl(on: id, part: .leftLeg, at: 8, mode: .fk)
        expectSamePose(planted, try game.joints(of: id, tick: 8))
        try game.keyPose([foot: JointOffset()], into: .stack(entity: id, sequence: nil), at: 8, delete: true)
        XCTAssertEqual(try game.characterRig(on: id)?.group(.leftLeg)?.keys.map(\.tick), [0])
        expectSamePose(planted, try game.joints(of: id, tick: 8))
    }

    func testMissingDuplicateAndReversedSlotsFailAtomically() throws {
        let game = try straight()
        let before = try game.save()
        for chain in [["upper", "lower"], ["upper", "missing", "hand"], ["upper", "upper", "hand"],
                      ["hand", "lower", "upper"], ["upper", "hand", "lower"]] {
            XCTAssertThrowsError(try game.configureCharacterRig(on: id, groups: [CharacterGroup(.rightArm, joints: chain)]))
            XCTAssertEqual(try game.save(), before)
        }
        try game.configureCharacterRig(on: id, groups: [CharacterGroup(.rightArm, joints: ["upper", "lower", "hand"])])
        let snapshot = try game.save()
        XCTAssertThrowsError(try game.keyCharacterControl(on: id, part: .rightArm, at: 5, mode: .ik,
                                                         target: V3(.nan, 1, 2)))
        XCTAssertThrowsError(try game.renameJoint("hand", to: "tip", in: "rig", rewriteReferences: false))
        XCTAssertThrowsError(try game.removeJoint("lower", from: "rig"))
        XCTAssertEqual(try game.save(), snapshot)
        try game.renameJoint("lower", to: "bend", in: "rig")
        XCTAssertEqual(try game.characterRig(on: id)?.group(.rightArm)?.joints, ["upper", "bend", "hand"])
        try game.removeCharacterRig(on: id)
        XCTAssertNil(game.entities[id]?.poseStack)
        try game.removeJoint("bend", from: "rig")
    }

    func testSequenceReopensAndUnkeyRestoresUnderlyingAnimation() throws {
        let game = try straight()
        try game.setCutscene(Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 1, 4))]), named: "take")
        let stored = game.entities[id]?.poseStack
        let original = try game.joints(of: id, sequence: "take", tick: 20)
        try game.configureCharacterRig(on: id, sequence: "take", groups: [
            CharacterGroup(.rightArm, joints: ["upper", "lower", "hand"], visible: false, selectable: false)
        ])
        try game.keyCharacterControl(on: id, sequence: "take", part: .rightArm, at: 20, mode: .ik, target: V3(0.35, 1.3, 0))
        let rig = try XCTUnwrap(game.characterRig(on: id, sequence: "take"))
        XCTAssertEqual(game.entities[id]?.poseStack, stored)
        XCTAssertFalse(try XCTUnwrap(rig.group(.rightArm)).canPick)
        let before = try game.joints(of: id, sequence: "take", tick: 20)
        XCTAssertNotEqual(original, before)
        let image = try game.save()
        let copy = Game(terrain: false)
        try copy.load(image)
        XCTAssertEqual(try copy.characterRig(on: id, sequence: "take"), rig)
        expectSamePose(before, try copy.joints(of: id, sequence: "take", tick: 20))
        XCTAssertThrowsError(try copy.keyCharacterControl(on: id, sequence: "take", part: .rightArm, at: 61, mode: .fk))
        try copy.deleteCharacterKey(on: id, sequence: "take", part: .rightArm, at: 20)
        expectSamePose(original, try copy.joints(of: id, sequence: "take", tick: 20))
    }
}
