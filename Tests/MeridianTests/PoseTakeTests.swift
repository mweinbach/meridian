import XCTest
@testable import Meridian

final class PoseTakeTests: XCTestCase {
    private let right = "mixamorig:RightHand", left = "mixamorig:LeftHand"

    private func scene() throws -> Game {
        let game = try PoseClipTests.game()
        let controls = [right, left].map {
            PoseConstraint(kind: .copyTransform, joint: $0, target: PoseTarget(offset: D3(1, 1, 0)), rotation: false)
        }
        try game.setPoseStack(PoseStack(constraints: controls), on: "hero")
        return game
    }

    private func sample(_ game: Game, at time: Double) throws -> PoseSample {
        let nearest = Int(time.rounded())
        var clock = try game.evaluationClock(sequence: nil, tick: nearest)
        clock.fraction = time - Double(nearest)
        return try XCTUnwrap(clock.sample(try XCTUnwrap(game.entities["hero"])))
    }

    func testTwoCorrectionsKeepSourceAndSubtickGapsAndRemoveIndependently() throws {
        let game = try scene()
        let source = try XCTUnwrap(game.entities["hero"]?.poseStack)
        try game.bakePose(of: "hero", from: 4, through: 12, name: "Pick", joints: [right])
        try game.bakePose(of: "hero", from: 13, through: 19, name: "Place", joints: [right])
        let stack = try XCTUnwrap(game.entities["hero"]?.poseStack)
        XCTAssertEqual(stack.constraints, source.constraints)
        XCTAssertEqual(stack.bakes.map(\.title), ["Pick", "Place"])
        XCTAssertEqual(stack.bakes[0].joints[0].translation?[0].keys.map(\.tick), [4, 12], "constant motion reduces to its endpoints")
        for (t, count) in [(3.999, 0), (4, 1), (11.875, 1), (12, 1), (12.001, 0), (12.875, 0), (13, 1), (19, 1), (19.01, 0)] {
            let pose = try sample(game, at: t)
            XCTAssertEqual(pose.worldBake.count, count, "tick \(t)")
            XCTAssertEqual(pose.constraints.count, 2 - count)
        }
        XCTAssertThrowsError(try game.removePoseBake(of: "hero"), "A removal must be unambiguous")
        let offset = JointOffset(translation: [0.125, 0, 0])
        try game.keyPose([right: offset], into: .stack(entity: "hero", sequence: nil), at: 6.25, channels: [.translation])
        let edited = try XCTUnwrap(game.entities["hero"]?.poseStack)
        XCTAssertEqual(edited.bakes[1], stack.bakes[1])
        XCTAssertNil(edited.joints)
        let solved = try XCTUnwrap(try sample(game, at: 6.25).worldBake.first?.translation)
        XCTAssertEqual(solved.x, 0.125, accuracy: 1e-6)

        let copy = try PoseClipTests.game()
        try copy.load(game.save(), assetRoot: PoseClipTests.folder)
        XCTAssertEqual(copy.entities["hero"]?.poseStack, edited)
        try copy.removePoseBake(of: "hero", named: "Pick")
        XCTAssertEqual(copy.entities["hero"]?.poseStack?.bakes, [stack.bakes[1]])
        XCTAssertTrue(try sample(copy, at: 6.25).worldBake.isEmpty)
        XCTAssertEqual(try sample(copy, at: 13).worldBake.map(\.joint), [right])
        try copy.removePoseBake(of: "hero", named: "Place")
        XCTAssertEqual(copy.entities["hero"]?.poseStack, source)
    }

    func testUnnamedCallsGenerateStableNamesAndDoNotBakeEachOther() throws {
        let game = try scene()
        try game.bakePose(of: "hero", from: 1, through: 2)
        try game.bakePose(of: "hero", from: 20, through: 25)
        let two = try XCTUnwrap(game.entities["hero"]?.poseStack)
        XCTAssertEqual(two.bakes.map(\.title), ["Bake", "Bake 2"])
        var conflicting = two
        conflicting.bakes[1].from = 2
        XCTAssertThrowsError(try game.setPoseStack(conflicting, on: "hero"))
        XCTAssertEqual(game.entities["hero"]?.poseStack, two)
        let restored = try JSONDecoder().decode(PoseStack.self, from: JSONEncoder().encode(two))
        XCTAssertEqual(restored, two)
        XCTAssertNil(restored.bakeTrack(for: right, at: 7.75))
        XCTAssertEqual(restored.bakeTrack(for: right, at: 21.5)?.take, 1)
        XCTAssertThrowsError(try game.bakePose(of: "hero", from: 2, through: 10))
    }

    func testOwnerCorrectionIsVisibleToTheOtherLimbsLiveTarget() throws {
        let game = try scene()
        var stack = try XCTUnwrap(game.entities["hero"]?.poseStack)
        stack.constraints![1].target = PoseTarget(joint: right)
        try game.setPoseStack(stack, on: "hero")
        try game.bakePose(of: "hero", from: 5, through: 10, name: "Lead", joints: [right])
        try game.keyPose([right: JointOffset(translation: [0.1, 0, 0])],
                         into: .stack(entity: "hero", sequence: nil), at: 6, channels: [.translation])
        let pose = try game.joints(of: "hero", tick: 6)
        let leader = try XCTUnwrap(pose.first { $0.name == right })
        let follower = try XCTUnwrap(pose.first { $0.name == left })
        for axis in 0..<3 { XCTAssertEqual(follower.world.translation[axis], leader.world.translation[axis], accuracy: 1e-4) }
        XCTAssertEqual(leader.offset.translation[0], 0.1, accuracy: 1e-5)
    }

    func testOverlapPolicyMutingAndIndependentLimbOwnership() throws {
        let game = try scene()
        try game.bakePose(of: "hero", from: 0, through: 10, name: "Grip", joints: [right])
        let grip = try XCTUnwrap(game.entities["hero"]?.poseStack?.bakes.first)
        XCTAssertThrowsError(try game.bakePose(of: "hero", from: 10, through: 13, name: "Contact", joints: [right]))
        XCTAssertThrowsError(try game.bakePose(of: "hero", from: 11, through: 15, name: "Grip", joints: [left]))
        XCTAssertThrowsError(try game.bakePose(of: "hero", from: 0, through: 2, name: "Miss", joints: ["unknown"]))
        XCTAssertEqual(game.entities["hero"]?.poseStack?.bakes, [grip])
        try game.bakePose(of: "hero", from: 5, through: 10, name: "Balance", joints: [left])
        XCTAssertEqual(try sample(game, at: 6).worldBake.map(\.joint), [right, left])

        var stack = try XCTUnwrap(game.entities["hero"]?.poseStack)
        stack.constraints![1].target = PoseTarget(offset: D3(-1, 1, 0))
        stack.bakes[1].muted = true
        try game.setPoseStack(stack, on: "hero")
        XCTAssertThrowsError(try game.bakePose(of: "hero", from: 6, through: 7, name: "Collision", joints: [left]))
        let current = try sample(game, at: 7)
        XCTAssertEqual(current.worldBake.map(\.joint), [right])
        XCTAssertEqual(current.constraints.map(\.joint), [left])
        let free = try XCTUnwrap(game.joints(of: "hero", tick: 7).first { $0.name == left })
        XCTAssertEqual(free.world.translation[0], -1, accuracy: 1e-4)

        let target = PoseKeyDestination.stack(entity: "hero", sequence: nil)
        try game.keyPose([left: JointOffset(rotation: [0, 0.1, 0])], into: target, at: 7)
        XCTAssertEqual(game.entities["hero"]?.poseStack?.bakes, stack.bakes, "Muted keys are not a hidden edit target")
        stack.bakes[1].muted = nil
        try game.setPoseStack(stack, on: "hero")
        try game.keyPose([left: JointOffset(translation: [0.3, 0, 0])], into: target, at: 7, channels: [.translation])
        let corrected = try XCTUnwrap(game.entities["hero"]?.poseStack)
        XCTAssertEqual(corrected.bakes[0], grip)
        XCTAssertNotEqual(corrected.bakes[1], stack.bakes[1])
        XCTAssertNil(corrected.joints)
        XCTAssertThrowsError(try game.bakePose(of: "hero", name: "Balance", joints: [right], replace: true))
        XCTAssertEqual(game.entities["hero"]?.poseStack, corrected)
        try game.bakePose(of: "hero", name: "Balance", replace: true)
        let replaced = try XCTUnwrap(game.entities["hero"]?.poseStack)
        XCTAssertEqual(replaced.bakes[0], grip)
        XCTAssertNotEqual(replaced.bakes[1], corrected.bakes[1])
        let live = try XCTUnwrap(game.joints(of: "hero", tick: 7).first { $0.name == left })
        XCTAssertEqual(live.world.translation[0], -1, accuracy: 1e-4, "Replacement samples the changed live target")
    }

    func testLegacyStackDecodesWithoutNewFieldsAndRoundTrips() throws {
        let game = try scene()
        try game.bakePose(of: "hero", from: 3, through: 3)
        let solved = try XCTUnwrap(game.entities["hero"]?.poseStack)
        var old = try XCTUnwrap(solved.bake)
        old.name = nil
        let encoded = try JSONEncoder().encode(old)
        let data = Data(("{\"bake\":" + String(decoding: encoded, as: UTF8.self) + "}").utf8)
        let legacy = try JSONDecoder().decode(PoseStack.self, from: data)
        XCTAssertEqual(legacy.bakes, [old])
        let resaved = try JSONEncoder().encode(legacy)
        XCTAssertEqual(try JSONDecoder().decode(PoseStack.self, from: resaved), legacy)
        XCTAssertNotNil(try XCTUnwrap(JSONSerialization.jsonObject(with: resaved) as? [String: Any])["bake"])
        var stack = legacy
        stack.constraints = solved.constraints
        try game.setPoseStack(stack, on: "hero")
        XCTAssertEqual(try sample(game, at: 3).worldBake.count, 2)
        XCTAssertTrue(try sample(game, at: 3).constraints.isEmpty)
        XCTAssertEqual(try sample(game, at: 3.001).constraints.count, 2)
    }

    func testSolveRangesOnIndependentClocks() throws {
        let game = try scene()
        try game.bakePose(of: "hero", from: 8, through: 12, name: "Grip", joints: [right])
        var shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 1.5, 4))])
        shot.poses = ["hero": game.entities["hero"]!.poseStack!]
        shot.poses!["hero"]!.bakes = []
        try game.setCutscene(shot, named: "shot")
        try game.bakePose(of: "hero", sequence: "shot", from: 22, through: 26, name: "Grip", joints: [right])
        var clock = try game.evaluationClock(sequence: "shot", tick: 22)
        let actor = try XCTUnwrap(game.entities["hero"])
        clock.fraction = -0.25
        XCTAssertTrue(try XCTUnwrap(clock.sample(actor)).sequenceBake.isEmpty)
        clock.fraction = 0.25
        let sample = try XCTUnwrap(clock.sample(actor))
        XCTAssertEqual(sample.sequenceBake.map(\.joint), [right])
        XCTAssertTrue(sample.worldBake.isEmpty)
        XCTAssertEqual(sample.constraints.filter { $0.joint == left }.count, 2)
        try game.removePoseBake(of: "hero", sequence: "shot", named: "Grip")
        XCTAssertEqual(game.entities["hero"]?.poseStack?.bakes.count, 1)
    }
}
