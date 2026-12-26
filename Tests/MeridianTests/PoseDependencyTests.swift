import XCTest
@testable import Meridian

final class PoseDependencyTests: XCTestCase {
    func testNestedCameraFollowUsesSequenceClockAndUnwindsCameraCycle() throws {
        let game = try PoseClipTests.game()
        for id in ["holder", "viewer"] { try game.upsert(Entity(id: id, position: .zero)) }
        let eye = D3(3, 2, 4)
        var shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: eye, target: "viewer")])
        shot.poses = [
            "viewer": PoseStack(constraints: [copy("holder")]),
            "holder": PoseStack(constraints: [PoseConstraint(kind: .copyTransform, target: PoseTarget(camera: true))])
        ]
        try game.setCutscene(shot, named: "view")
        try game.playCutscene("view")
        for _ in 0..<3 {
            XCTAssertEqual(game.presentedEntity("viewer")?.position, eye)
            XCTAssertTrue(game.resolvingPoseTargets.isEmpty)
        }
    }

    private func copy(_ target: String, joint: String? = nil, offset: D3 = .zero) -> PoseConstraint {
        PoseConstraint(kind: .copyTransform, target: PoseTarget(entity: target, joint: joint, offset: offset))
    }

    func testWorldLocalAndJointTargetsFollowNestedConstraints() throws {
        let game = try PoseClipTests.game()
        let hand = "mixamorig:RightHand"
        try game.upsert(Entity(id: "goal", position: D3(1, 1, 1)))
        try game.upsert(Entity(id: "handle", position: .zero))
        try game.setPoseStack(PoseStack(constraints: [copy("goal", offset: D3(1, 0, 0))]), on: "handle")
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .copyTransform, joint: hand, target: PoseTarget(entity: "handle"), rotation: false)
        ]), on: "hero")
        try game.upsert(Entity(id: "prop", position: .zero))
        try game.setPoseStack(PoseStack(constraints: [copy("hero", joint: hand)]), on: "prop")
        try game.upsert(Entity(id: "follower", position: .zero))
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .copyLocation, target: PoseTarget(entity: "prop"), targetSpace: .local)
        ]), on: "follower")
        for id in ["follower", "prop"] {
            let point = try XCTUnwrap(game.presentedEntity(id)).position
            XCTAssertLessThan((point - D3(2, 1, 1)).norm, 1e-4, id)
        }
        XCTAssertEqual(game.worldEntity("prop")?.position, .zero)
    }

    func testCycleSkipsOnlyClosingRequestAndDoesNotLeakToOtherQueries() throws {
        let game = try PoseClipTests.game()
        for (i, name) in ["a", "b", "c", "goal"].enumerated() {
            try game.upsert(Entity(id: name, position: D3(Double(i), 0, 0)))
        }
        try game.setPoseStack(PoseStack(constraints: [copy("b")]), on: "a")
        try game.setPoseStack(PoseStack(constraints: [copy("c")]), on: "b")
        // When queried from a, c still evaluates its first, independent target.
        try game.setPoseStack(PoseStack(constraints: [copy("goal"), copy("a")]), on: "c")
        for _ in 0..<3 {
            XCTAssertEqual(game.presentedEntity("a")?.position, D3(3, 0, 0))
            // From b the closing edge is a -> b. The stored origin of a wins.
            XCTAssertEqual(game.presentedEntity("b")?.position, D3.zero)
            XCTAssertTrue(game.resolvingPoseTargets.isEmpty)
        }
        try game.setPoseStack(PoseStack(constraints: [copy("goal")]), on: "c")
        XCTAssertEqual(game.presentedEntity("b")?.position, D3(3, 0, 0))
    }

    func testCupAndHandCycleRetainsOtherJointConstraints() throws {
        let game = try PoseClipTests.game()
        let hand = "mixamorig:RightHand"
        try game.upsert(Entity(id: "cup", position: D3(3, 0, 0)))
        try game.setPoseStack(PoseStack(constraints: [copy("hero", joint: hand)]), on: "cup")
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .copyTransform, joint: hand, target: PoseTarget(offset: D3(1, 1, 0))),
            PoseConstraint(kind: .copyTransform, joint: hand, target: PoseTarget(entity: "cup"))
        ]), on: "hero")
        let at = try XCTUnwrap(game.presentedEntity("cup")).position
        XCTAssertLessThan((at - D3(1, 1, 0)).norm, 1e-4)
        // From the hand, the cup cannot read the unfinished hand. It stays
        // at its authored position, which the hand can still copy.
        let held = try XCTUnwrap(game.jointPosition(hand, on: "hero"))
        XCTAssertLessThan((held - D3(3, 0, 0)).norm, 1e-4)
        XCTAssertEqual(game.presentedEntity("cup")?.position, at)
        XCTAssertTrue(game.resolvingPoseTargets.isEmpty)
    }
}
