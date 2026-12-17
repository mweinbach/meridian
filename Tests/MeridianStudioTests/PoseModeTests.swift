#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

/// Pose mode on the Courier rig: entering, picking, posing, IK and undo.
final class PoseModeTests: XCTestCase {
    static let models = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Models")
    static let arm = "mixamorig:RightArm", fore = "mixamorig:RightForeArm", hand = "mixamorig:RightHand"

    @MainActor static func posingEditor(enter: Bool = true) throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.importAsset(models.appendingPathComponent("Courier.gltf"), kind: "mesh")
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.entity?.id, "Courier")
        editor.game.camera = Camera(position: D3(0, 1, 3.2), yaw: 0, pitch: 0)
        if enter { editor.enterPoseMode() }
        return editor
    }

    /// A view of the rig from the front, 800 × 600 pixels.
    @MainActor static func view(_ editor: Editor) -> ViewRays { ViewRays(camera: editor.game.camera, size: V2(800, 600)) }

    @MainActor func world(_ editor: Editor, _ name: String) throws -> JointInfo {
        try XCTUnwrap(editor.presentedRig()?[name]?.info)
    }

    func assertTurn(_ a: Mat3, _ b: Mat3, accuracy: Double = 2e-4, file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<3 { for j in 0..<3 { XCTAssertEqual(a[i][j], b[i][j], accuracy: accuracy, file: file, line: line) } }
    }

    @MainActor func testPoseModeEntersOnlyOnRiggedObjects() throws {
        let editor = try Self.posingEditor(enter: false)
        try editor.game.upsert(Entity(id: "Box", position: D3(2, 0, 0)))
        editor.choose(.entity("Box"))
        XCTAssertFalse(editor.canPose)
        let view = Self.view(editor)
        XCTAssertFalse(editor.poseKey(code: 35, text: "p", shift: false, command: false, option: false, repeating: false, cursor: .zero, view: view))
        editor.choose(.entity("Courier"))
        XCTAssertTrue(editor.canPose)
        XCTAssertTrue(editor.poseKey(code: 35, text: "p", shift: false, command: false, option: false, repeating: false, cursor: .zero, view: view))
        XCTAssertEqual(editor.posed?.entity, "Courier")
        XCTAssertEqual(editor.posed?.target, .entity)
        let rig = try XCTUnwrap(editor.presentedRig())
        XCTAssertEqual(rig.names.count, try editor.game.jointNames(model: "Courier").count)
        XCTAssertEqual(rig[Self.fore]?.parent, Self.arm)
        XCTAssertEqual(rig[Self.arm]?.tail, rig[Self.fore]?.head, "a bone reaches its child")
        XCTAssertTrue(editor.poseKey(code: 35, text: "p", shift: false, command: false, option: false, repeating: false, cursor: .zero, view: view))
        XCTAssertNil(editor.poseMode)
    }

    @MainActor func testBoneMathMatchesTheEngine() throws {
        let editor = try Self.posingEditor()
        let start = try world(editor, Self.fore)
        let turn = Mat3(axis: D3(0.3, 0.8, -0.2), angle: 0.7)
        try editor.game.keyPose([Self.fore: BoneMath.rotated(start, by: turn)], into: .stack(entity: "Courier", sequence: nil), at: 0)
        let turned = try world(editor, Self.fore)
        assertTurn(BoneMath.world(turned), turn * BoneMath.world(start))
        XCTAssertEqual(BoneMath.point(turned.world.translation), BoneMath.point(start.world.translation))

        let push = D3(0.05, -0.02, 0.03)
        try editor.game.keyPose([Self.fore: BoneMath.moved(turned, by: push)], into: .stack(entity: "Courier", sequence: nil), at: 0,
                                channels: [.translation])
        let moved = BoneMath.point(try world(editor, Self.fore).world.translation)
        let expected = BoneMath.point(turned.world.translation) + push
        for i in 0..<3 { XCTAssertEqual(moved[i], expected[i], accuracy: 1e-4) }

        let scaled = BoneMath.scaled(try world(editor, Self.fore), by: D3(1, 2, 1))
        XCTAssertEqual(scaled.scale[1], 2, accuracy: 1e-5)
    }

    @MainActor func testRotatingABoneIsOneUndoStepInTheStoredPose() throws {
        let editor = try Self.posingEditor()
        let view = Self.view(editor)
        editor.clickBone(Self.fore, mode: .replace)
        let start = try world(editor, Self.fore)
        let steps = editor.history.undo.count
        XCTAssertTrue(editor.poseKey(code: 15, text: "r", shift: false, command: false, option: false, repeating: false,
                                     cursor: V2(400, 300), view: view))
        XCTAssertNotNil(editor.posed?.session)
        for key in ["x", "4", "5"] { XCTAssertEqual(editor.boneSessionKey(key, shift: false, view: view), .handled) }
        XCTAssertEqual(editor.boneSessionKey("\r", shift: false, view: view), .confirm)
        XCTAssertNil(editor.posed?.session)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertEqual(editor.history.undo.last?.label, "Rotate RightForeArm")
        let axis = BoneMath.world(start).x
        assertTurn(BoneMath.world(try world(editor, Self.fore)), Mat3(axis: axis, angle: .pi / 4) * BoneMath.world(start))
        XCTAssertEqual(editor.game.entities["Courier"]?.poseStack?.joints?.map(\.joint), [Self.fore])
        editor.undo()
        XCTAssertNil(editor.game.entities["Courier"]?.poseStack)
        assertTurn(BoneMath.world(try world(editor, Self.fore)), BoneMath.world(start))

        // Escape cancels a session without leaving a step.
        _ = editor.beginBoneSession(.move, at: V2(400, 300))
        editor.driveBoneSession(to: V2(460, 280), view: view)
        XCTAssertNotNil(editor.game.entities["Courier"]?.poseStack)
        XCTAssertEqual(editor.boneSessionKey("\u{1b}", shift: false, view: view), .cancel)
        XCTAssertNil(editor.game.entities["Courier"]?.poseStack)
        XCTAssertEqual(editor.history.undo.count, steps)
    }

    @MainActor func testIKDragPutsTheHandOnTheTargetAsKeysOrAConstraint() throws {
        let editor = try Self.posingEditor()
        editor.clickBone(Self.hand, mode: .replace)
        var mode = try XCTUnwrap(editor.poseMode)
        mode.ik = IKTool(enabled: true, chain: 3, pole: .bend, output: .keys)
        editor.poseMode = mode
        let view = Self.view(editor)
        let tip = try world(editor, Self.hand)
        let anchor = try XCTUnwrap(view.project(BoneMath.point(tip.world.translation)))
        XCTAssertTrue(editor.beginIKDrag(at: anchor))
        editor.driveBoneSession(to: anchor + V2(-40, -30), view: view)
        let goal = try XCTUnwrap(editor.posed?.session?.target(view: view))
        editor.confirmBoneSession()
        let reached = BoneMath.point(try world(editor, Self.hand).world.translation)
        XCTAssertLessThan(((reached - goal) * (reached - goal)).sum().squareRoot(), 2e-3)
        XCTAssertEqual(Set(editor.game.entities["Courier"]?.poseStack?.joints?.map(\.joint) ?? []), [Self.arm, Self.fore, Self.hand])
        assertTurn(BoneMath.world(try world(editor, Self.hand)), BoneMath.world(tip), accuracy: 2e-3)
        editor.undo()

        mode = try XCTUnwrap(editor.poseMode)
        mode.ik.output = .constraint
        editor.poseMode = mode
        XCTAssertTrue(editor.beginIKDrag(at: anchor))
        editor.driveBoneSession(to: anchor + V2(-40, -30), view: view)
        editor.confirmBoneSession()
        let chain = try XCTUnwrap(editor.game.entities["Courier"]?.poseStack?.constraints?.first)
        XCTAssertEqual(chain.kind, .chain)
        XCTAssertEqual(chain.joint, Self.hand)
        XCTAssertEqual(chain.root, Self.arm)
        let solved = BoneMath.point(try world(editor, Self.hand).world.translation)
        XCTAssertLessThan(((solved - goal) * (solved - goal)).sum().squareRoot(), 2e-3)
    }

    @MainActor func testSelectionWalksAndPicking() throws {
        let editor = try Self.posingEditor()
        editor.clickBone(Self.fore, mode: .replace)
        editor.selectBoneParent(extend: false)
        XCTAssertEqual(editor.posed?.bones, [Self.arm])
        editor.selectBoneChildren(extend: true)
        XCTAssertEqual(editor.posed?.bones, [Self.arm, Self.fore])
        editor.selectBoneMirror(extend: false)
        XCTAssertEqual(editor.posed?.bones, ["mixamorig:LeftArm", "mixamorig:LeftForeArm"])
        editor.clickBone(Self.hand, mode: .replace)
        var mode = try XCTUnwrap(editor.poseMode)
        mode.ik.chain = 3
        editor.poseMode = mode
        editor.selectBoneChain()
        XCTAssertEqual(editor.posed?.bones, [Self.arm, Self.fore, Self.hand])
        XCTAssertEqual(editor.posed?.active, Self.hand)

        let view = Self.view(editor), rig = try XCTUnwrap(editor.presentedRig())
        let bone = try XCTUnwrap(rig[Self.fore])
        let middle = try XCTUnwrap(view.project((bone.head + bone.tail) / 2))
        XCTAssertEqual(rig.hit(middle, project: view.project), Self.fore)
        editor.tool = .select
        XCTAssertTrue(editor.posePointerDown(middle, view: view, shift: false, command: false, option: false))
        XCTAssertTrue(editor.posePointerUp(middle, view: view, shift: false, command: false))
        XCTAssertEqual(editor.posed?.bones, [Self.fore])

        // A marquee around the right forearm and hand selects both origins.
        let a = try XCTUnwrap(view.project(bone.head)), b = try XCTUnwrap(view.project(rig[Self.hand]!.head))
        let low = pointwiseMin(a, b) - V2(2, 2), high = pointwiseMax(a, b) + V2(2, 2)
        XCTAssertTrue(Set(rig.inside(low, high, project: view.project)).isSuperset(of: [Self.fore, Self.hand]))
        XCTAssertTrue(editor.posePointerDown(V2(5, 5), view: view, shift: false, command: false, option: false))
        XCTAssertTrue(editor.posePointerDragged(V2(6, 595), view: view))
        XCTAssertTrue(editor.posePointerUp(V2(795, 595), view: view, shift: false, command: false))
        XCTAssertEqual(editor.posed?.bones.count, rig.names.filter { view.project(rig[$0]!.head) != nil }.count)
    }

    @MainActor func testCopyPasteMirroredAndReset() throws {
        let editor = try Self.posingEditor()
        editor.clickBone(Self.fore, mode: .replace)
        let start = try world(editor, Self.fore)
        editor.poseEdit("Bend", [Self.fore: BoneMath.rotated(start, by: Mat3(axis: BoneMath.world(start).x, angle: 0.8))], channels: [.rotation])
        editor.copyPose()
        XCTAssertEqual(editor.posed?.clipboard?.keys.sorted(), [Self.fore])
        editor.pastePose(mirrored: true)
        XCTAssertEqual(editor.posed?.bones, ["mixamorig:LeftForeArm"])
        let left = try XCTUnwrap(editor.game.mirroredPose(editor.posed!.clipboard!, model: "Courier")["mixamorig:LeftForeArm"])
        let shown = try world(editor, "mixamorig:LeftForeArm").offset
        for c in 0..<3 { XCTAssertEqual(shown.rotation[c], left.rotation[c], accuracy: 1e-4) }

        editor.resetPose(all: true)
        for name in [Self.fore, "mixamorig:LeftForeArm"] {
            let offset = try world(editor, name).offset
            XCTAssertLessThan(offset.rotation.map(abs).max()!, 1e-5)
        }
    }
}
#endif
