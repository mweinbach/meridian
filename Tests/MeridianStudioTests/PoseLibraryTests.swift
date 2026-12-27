#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

/// Where pose keys land, bone rows on the timeline, and the clip, layer and
/// constraint panels' editor model.
final class PoseLibraryTests: XCTestCase {
    typealias T = PoseModeTests
    let courier = AnimationTarget.entity("Courier")

    @MainActor func turn(_ editor: Editor, _ name: String, yaw: Double) {
        editor.setBoneOffset(name, .rotation, [yaw, 0, 0])
    }

    @MainActor func testSequenceTargetKeysOnlyWhenAskedOrAlreadyKeyed() throws {
        let editor = try T.posingEditor(enter: false)
        editor.newSequence("Shot")
        editor.toggleTimeline()
        editor.choose(.entity("Courier"))
        editor.enterPoseMode()
        XCTAssertEqual(editor.posed?.target, .sequence)
        editor.clickBone(T.fore, mode: .replace)

        turn(editor, T.fore, yaw: 0.4)
        XCTAssertEqual(editor.game.entities["Courier"]?.poseStack?.joints?.first?.joint, T.fore, "an unkeyed edit changes the stored pose")
        XCTAssertNil(editor.sequence?.poses?["Courier"])

        editor.setPlayhead(30)
        editor.keyBones()
        let lane = KeyLane.channel(courier, PoseLane.joint(T.fore, .rotation).path, 0)
        XCTAssertEqual(editor.timelineDocument?.ticks(in: lane), [30])
        XCTAssertEqual(editor.timelineName, "Shot")

        editor.setPlayhead(90)
        turn(editor, T.fore, yaw: -0.3)
        XCTAssertEqual(editor.timelineDocument?.ticks(in: lane), [30, 90], "a keyed channel keys again")
        XCTAssertEqual(editor.presentedRig()?[T.fore]?.info.offset.rotation[0] ?? 0, -0.3, accuracy: 1e-6)

        let rows = TimelineRows.build(try XCTUnwrap(editor.timelineDocument), expanded: ["\(courier)"])
        XCTAssertTrue(rows.contains { $0.title == "RightForeArm · rotation" }, "\(rows.map(\.title))")

        // Dope-sheet moves and deletes go back into the sequence's pose stack.
        let steps = editor.history.undo.count
        editor.timeline.selection = [KeyRef(lane: lane, tick: 90)]
        editor.moveKeys(by: 10)
        XCTAssertEqual(editor.timelineDocument?.ticks(in: lane), [30, 100])
        let track = try XCTUnwrap(editor.sequence?.poses?["Courier"]?.joints?.first { $0.joint == T.fore })
        XCTAssertEqual(track.rotation?.first?.keys.map(\.tick), [30, 100])
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        editor.timeline.selection = [KeyRef(lane: lane, tick: 100)]
        editor.deleteKeys()
        XCTAssertEqual(editor.timelineDocument?.ticks(in: lane), [30])
        editor.undo(); editor.undo()
        XCTAssertEqual(editor.timelineDocument?.ticks(in: lane), [30, 90])
    }

    @MainActor func testAutoKeyStartsSequenceKeys() throws {
        let editor = try T.posingEditor(enter: false)
        editor.newSequence("Shot")
        editor.toggleTimeline()
        editor.choose(.entity("Courier"))
        editor.enterPoseMode()
        editor.timeline.autoKey = true
        editor.setPlayhead(12)
        turn(editor, T.hand, yaw: 0.2)
        XCTAssertNil(editor.game.entities["Courier"]?.poseStack)
        XCTAssertEqual(editor.sequence?.poses?["Courier"]?.joints?.first?.joint, T.hand)
    }

    @MainActor func testClipLifecycleAndPreviewLeaveTheSceneAlone() throws {
        let editor = try T.posingEditor()
        editor.newPoseClip()
        let name = try XCTUnwrap(editor.editedClip)
        XCTAssertEqual(editor.modelClips, [name])
        XCTAssertEqual(editor.timelineName, name)
        editor.clickBone(T.fore, mode: .replace)
        editor.setClipTick(20)
        turn(editor, T.fore, yaw: 0.5)
        XCTAssertEqual(editor.game.poseClips[name]?.joints.map(\.joint), [T.fore])
        XCTAssertNil(editor.game.entities["Courier"]?.poseStack, "clip edits stay in the clip")
        let lane = KeyLane.channel(courier, PoseLane.joint(T.fore, .rotation).path, 0)
        XCTAssertEqual(editor.timelineDocument?.ticks(in: lane), [20])

        // The viewport previews the clip while the saved scene is unchanged.
        let saved = try editor.game.save()
        XCTAssertEqual(editor.presentedRig()?[T.fore]?.info.offset.rotation[0] ?? 0, 0.5, accuracy: 1e-5)
        XCTAssertEqual(try editor.game.joints(of: "Courier").first { $0.name == T.fore }?.offset.rotation[0] ?? 1, 0, accuracy: 1e-9)
        editor.setClipTick(40)
        XCTAssertEqual(try editor.game.save(), saved)

        editor.setClipLength(name, ticks: 90)
        editor.updatePoseClip(name, "Loop") { $0.loop = nil }
        XCTAssertEqual(editor.game.poseClips[name]?.duration, 90)
        XCTAssertNil(editor.game.poseClips[name]?.loop)
        editor.setClipRootMotion(name, joint: "mixamorig:Hips")
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.game.poseClips[name]?.rootMotion?.joint, "mixamorig:Hips")

        editor.addPoseLayer(name)
        editor.renamePoseClip(name, to: "Greet")
        XCTAssertNil(editor.message)
        XCTAssertNil(editor.game.poseClips[name])
        XCTAssertEqual(editor.editedClip, "Greet")
        XCTAssertEqual(editor.game.entities["Courier"]?.poseStack?.layers?.first?.clip, "Greet", "layers follow a rename")

        editor.mirrorPoseClip("Greet")
        let mirrored = try XCTUnwrap(editor.game.poseClips["Greet mirrored"])
        XCTAssertEqual(mirrored.joints.map(\.joint).sorted(), ["mixamorig:Hips", "mixamorig:LeftForeArm"])
        editor.duplicatePoseClip("Greet")
        XCTAssertNotNil(editor.game.poseClips["Greet copy"])
        editor.updatePoseClip("Greet copy", "Retime") { $0 = try $0.retimed(by: 2) }
        XCTAssertEqual(editor.game.poseClips["Greet copy"]?.duration, 180)
        editor.deletePoseClip("Greet copy")
        XCTAssertNil(editor.game.poseClips["Greet copy"])

        editor.message = nil
        editor.deletePoseClip("Greet")
        XCTAssertNotNil(editor.game.poseClips["Greet"], "a clip a layer plays can't go")
        XCTAssertNotNil(editor.message)

        let glb = try editor.animatedGLB()
        XCTAssertEqual(String(decoding: glb.prefix(4), as: UTF8.self), "glTF")
    }

    @MainActor func testConvertingAnImportedClip() throws {
        let editor = try T.posingEditor()
        let source = try XCTUnwrap(editor.importedClips.first, "Courier ships animations")
        editor.convertImportedClip(source)
        let name = try XCTUnwrap(editor.editedClip)
        XCTAssertFalse(try XCTUnwrap(editor.game.poseClips[name]).joints.isEmpty)
    }

    @MainActor func testConstraintRangeBakesToSeparateEditableLanesAndUndoes() throws {
        let editor = try T.posingEditor(enter: false)
        editor.newSequence("Shot")
        editor.toggleTimeline()
        editor.choose(.entity("Courier"))
        editor.enterPoseMode()
        editor.clickBone(T.fore, mode: .replace)
        editor.setPlayhead(30)
        editor.keyBones()
        editor.editPoseStack("Set up chain") { stack in
            stack.constraints = [PoseConstraint(kind: .chain, joint: T.hand, root: T.arm,
                                                target: PoseTarget(offset: D3(0.3, 1.3, 0.4)))]
        }
        let source = editor.editedStack
        editor.bakePoseConstraints(from: 10, through: 50)
        let solved = editor.editedStack
        XCTAssertEqual(solved.joints, source.joints)
        XCTAssertEqual(solved.constraints, source.constraints)
        XCTAssertEqual(solved.bake?.from, 10)
        XCTAssertEqual(solved.bake?.to, 50)
        let path = PoseLane.baked(T.fore, .rotation).path
        XCTAssertEqual(PoseLane(path: path), .baked(T.fore, .rotation))
        let lane = KeyLane.channel(courier, path, 0)
        let ticks = try XCTUnwrap(editor.timelineDocument?.ticks(in: lane))
        XCTAssertEqual(ticks.first, 10)
        XCTAssertEqual(ticks.last, 50)
        let shown = try XCTUnwrap(editor.sequence).presentingPoses()
        XCTAssertEqual(try shown.storingPoses().poses?["Courier"], solved)

        turn(editor, T.fore, yaw: 0.25)
        let edited = editor.editedStack
        XCTAssertEqual(edited.joints, source.joints)
        XCTAssertNotEqual(edited.bake, solved.bake)
        XCTAssertTrue(editor.timelineDocument?.ticks(in: lane).contains(30) == true)
        editor.removePoseBake()
        XCTAssertEqual(editor.editedStack, source)
        editor.undo()
        XCTAssertEqual(editor.editedStack, edited)
        editor.undo()
        XCTAssertEqual(editor.editedStack, solved)
        editor.undo()
        XCTAssertEqual(editor.editedStack, source)
    }

    @MainActor func testLayerAndConstraintPanels() throws {
        let editor = try T.posingEditor()
        editor.newPoseClip()
        let clip = try XCTUnwrap(editor.editedClip)
        editor.setPoseTarget(.entity)
        editor.addPoseLayer(clip)
        editor.addPoseLayer(clip)
        editor.updatePoseLayer(1, "Blend") { $0.blend = .additive }
        editor.movePoseLayer(1, by: -1)
        XCTAssertEqual(editor.editedStack.layers?.map { $0.blend }, [.additive, nil])
        editor.selectBones([T.arm, T.fore, T.hand], mode: .replace, active: T.hand)
        editor.maskLayerToSelection(0)
        XCTAssertEqual(editor.editedStack.layers?[0].mask?.include, [T.arm], "a mask names the topmost selected bones")
        editor.setLayerWeight(0, 0.5)
        XCTAssertEqual(editor.editedStack.layers?[0].weight?.keys.count, 1)
        editor.setLayerWeight(0, 0.25, key: true)
        XCTAssertEqual(editor.editedStack.layers?[0].weight?.value(at: 0) ?? 0, 0.25, accuracy: 1e-9)
        editor.removePoseLayer(1)
        XCTAssertEqual(editor.editedStack.layers?.count, 1)

        editor.message = nil
        for kind in PoseConstraintKind.allCases { editor.addPoseConstraint(kind) }
        XCTAssertNil(editor.message)
        let list = try XCTUnwrap(editor.editedStack.constraints)
        XCTAssertEqual(list.map(\.kind), PoseConstraintKind.allCases)
        XCTAssertEqual(list[0].root, T.fore)
        XCTAssertEqual(list[3].limits?.map(\.joint).sorted(), [T.arm, T.fore, T.hand].sorted())
        editor.setConstraintInfluence(0, 0.3)
        XCTAssertEqual(editor.editedStack.constraints?[0].influence?.value(at: 0) ?? 0, 0.3, accuracy: 1e-9)
        let total = PoseConstraintKind.allCases.count
        let steps = editor.history.undo.count
        editor.removePoseConstraint(1)
        XCTAssertEqual(editor.editedStack.constraints?.count, total - 1)
        editor.undo()
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertEqual(editor.editedStack.constraints?.count, total)
    }
}
#endif
