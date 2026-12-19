#if os(macOS)
import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
import Meridian
@testable import MeridianStudio

final class StudioRigEditTests: XCTestCase {
    @MainActor private func makeEditor(rings: Int = 17, segments: Int = 12) throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        let spine = (0..<rings).map { V3(0, -0.9 + 1.8 * Float($0) / Float(rings - 1), 0) }
        try editor.game.modelShape(ShapeRecipe(kind: "sweep", radius: 0.25, segments: segments, spine: spine), as: "tube")
        let rig = Skeleton(joints: [
            SkeletonJoint(name: "root", position: V3(0, -0.6, 0)),
            SkeletonJoint(name: "spine", parent: "root", position: V3(0, 0.6, 0)),
            SkeletonJoint(name: "arm.L", parent: "spine", position: V3(0.28, 0.3, 0), tail: V3(0.25, 0, 0)),
            SkeletonJoint(name: "arm.R", parent: "spine", position: V3(-0.28, 0.3, 0), tail: V3(-0.25, 0, 0)),
            SkeletonJoint(name: "head", parent: "spine", position: V3(0, 0.6, 0), tail: V3(0, 0.25, 0))
        ])
        try editor.game.setSkeleton(rig, named: "rig")
        _ = try editor.game.bind(shape: "tube", to: "rig", as: "arm", weights: AutoWeights(method: .distance))
        try editor.game.upsert(Entity(id: "Arm", mesh: "arm", position: .zero, color: V3(0.75, 0.62, 0.56), roughness: 0.65))
        try editor.game.upsert(Entity(id: "Prop", mesh: "cube", position: D3(2, 0, 0), scale: V3(repeating: 0.3)))
        editor.game.camera = Camera(position: D3(0, 0.2, 2.8), yaw: 0, pitch: 0)
        editor.choose(.entity("Arm"))
        return editor
    }

    @MainActor func testBoneEditModeMutualExclusion() throws {
        let editor = try makeEditor()
        XCTAssertTrue(editor.canEditBones)

        editor.enterPoseMode()
        XCTAssertNotNil(editor.posed)
        editor.enterBoneEdit()
        XCTAssertNotNil(editor.boneEditing)
        XCTAssertNil(editor.posed)

        editor.enterWeightPaint()
        XCTAssertNotNil(editor.weightPainting)
        XCTAssertNil(editor.boneEdit)
        XCTAssertNil(editor.boneEditing)

        editor.enterBoneEdit()
        XCTAssertNotNil(editor.boneEditing)
        XCTAssertNil(editor.weightPaint)

        // Switching to a plain shape and entering mesh edit exits bone edit.
        try editor.game.modelShape(ShapeRecipe(kind: "box"), as: "crate")
        try editor.game.upsert(Entity(id: "Crate", mesh: "crate", position: D3(-2, 0, 0)))
        editor.choose(.entity("Crate"))
        editor.enterMeshEdit()
        XCTAssertNotNil(editor.meshEdit)
        XCTAssertNil(editor.boneEdit)
        editor.leaveMeshEdit()

        editor.choose(.entity("Arm"))
        editor.enterBoneEdit()
        XCTAssertNotNil(editor.boneEditing)
        editor.enterPoseMode()
        XCTAssertNotNil(editor.posed)
        XCTAssertNil(editor.boneEdit)

        editor.exitPoseMode()
        editor.enterBoneEdit()
        editor.leaveBoneEdit()
        XCTAssertNil(editor.boneEdit)
    }

    @MainActor func testBoneEditOperationsAndUndoRedo() throws {
        let editor = try makeEditor()
        // Attach a pose stack and a child entity to verify rename rewrites them.
        try editor.game.setPoseClip(PoseClip(model: "arm", duration: 30, joints: [
            JointCurves(joint: "head", rotation: (0..<3).map { _ in Curve(keys: [CurveKey(tick: 0, value: 0), CurveKey(tick: 30, value: 0.2)]) })
        ]), named: "Nod")
        try editor.game.setPoseStack(PoseStack(
            layers: [PoseLayer(clip: "Nod", mask: PoseMask(include: ["head"], weights: ["head": 1]))],
            joints: [JointTrack(joint: "head", rotation: (0..<3).map { _ in Curve(keys: [CurveKey(tick: 0, value: 0)]) })]
        ), on: "Arm")
        var hat = Entity(id: "Hat", mesh: "cube", position: D3(0, 0.2, 0), scale: V3(repeating: 0.2), parent: "Arm")
        hat.joint = "head"
        try editor.game.upsert(hat)

        editor.enterBoneEdit()
        let initialSkeleton = try XCTUnwrap(editor.game.skeletons["rig"])
        let view = ViewRays(camera: editor.game.camera, size: V2(800, 600))

        // Select head and extrude a child.
        editor.clickEditJoint("head", mode: .replace)
        let tip = try XCTUnwrap(editor.extrudeEditJoint(offset: V3(0, 0.3, 0), named: "crown"))
        XCTAssertEqual(tip, "crown")
        XCTAssertEqual(editor.boneEditing?.active, "crown")
        XCTAssertEqual(editor.game.skeletons["rig"]?.joints.first(where: { $0.name == "crown" })?.parent, "head")

        // Move with X-mirror enabled.
        editor.boneEdit?.mirror = true
        editor.clickEditJoint("arm.L", mode: .replace)
        editor.moveEditJoint("arm.L", to: V3(0.45, 0.35, 0.05))
        let skelAfterMove = try XCTUnwrap(editor.game.skeletons["rig"])
        let leftPos = skelAfterMove.restPositions[try XCTUnwrap(skelAfterMove.index(of: "arm.L"))]
        let rightPos = skelAfterMove.restPositions[try XCTUnwrap(skelAfterMove.index(of: "arm.R"))]
        XCTAssertLessThan(length(leftPos - V3(0.45, 0.35, 0.05)), 1e-5)
        XCTAssertLessThan(length(rightPos - V3(-0.45, 0.35, 0.05)), 1e-5)

        // Modal move with X-axis lock and confirm is one undo step.
        let beforeModalSteps = editor.history.undo.count
        let anchor = V2(400, 300)
        XCTAssertTrue(editor.beginBoneEditMove(at: anchor))
        XCTAssertEqual(editor.boneEditSessionKey("x", shift: false, view: view), .handled)
        XCTAssertEqual(editor.boneEditSessionKey("0", shift: false, view: view), .handled)
        XCTAssertEqual(editor.boneEditSessionKey(".", shift: false, view: view), .handled)
        XCTAssertEqual(editor.boneEditSessionKey("1", shift: false, view: view), .handled)
        editor.confirmBoneEditSession()
        XCTAssertEqual(editor.history.undo.count, beforeModalSteps + 1)
        let movedModal = editor.game.skeletons["rig"]!.restPositions[try XCTUnwrap(editor.game.skeletons["rig"]!.index(of: "arm.L"))]
        XCTAssertLessThan(length(movedModal - V3(0.55, 0.35, 0.05)), 1e-4)
        editor.undo()
        XCTAssertLessThan(length(editor.game.skeletons["rig"]!.restPositions[try XCTUnwrap(editor.game.skeletons["rig"]!.index(of: "arm.L"))] - V3(0.45, 0.35, 0.05)), 1e-5)

        // Subdivide spine.
        let mid = try XCTUnwrap(editor.subdivideEditJoint("spine", named: "chest"))
        XCTAssertEqual(mid, "chest")
        XCTAssertNotNil(editor.game.skeletons["rig"]?.index(of: "chest"))

        // Roll head.
        let frameBefore = editor.game.skeletons["rig"]!.restFrames[try XCTUnwrap(editor.game.skeletons["rig"]!.index(of: "head"))]
        editor.rollEditJoint("head", by: .pi / 2)
        let frameAfter = editor.game.skeletons["rig"]!.restFrames[try XCTUnwrap(editor.game.skeletons["rig"]!.index(of: "head"))]
        XCTAssertLessThan(abs(dot(frameBefore.x, frameAfter.x)), 1e-4)

        // Reparent crown under spine, then reject cycle (spine under crown).
        editor.clickEditJoint("crown", mode: .replace)
        editor.clickEditJoint("spine", mode: .extend)
        editor.reparentEditJoints()
        XCTAssertEqual(editor.game.skeletons["rig"]?.joints.first(where: { $0.name == "crown" })?.parent, "spine")
        editor.message = nil
        editor.clickEditJoint("spine", mode: .replace)
        editor.clickEditJoint("crown", mode: .extend)
        editor.reparentEditJoints()
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.game.skeletons["rig"]?.joints.first(where: { $0.name == "spine" })?.parent, "root")

        // Unparent crown to root.
        editor.clickEditJoint("crown", mode: .replace)
        editor.unparentEditJoints()
        XCTAssertNil(editor.game.skeletons["rig"]?.joints.first(where: { $0.name == "crown" })?.parent)

        // Rename head -> skull rewrites pose stack and Hat attachment.
        editor.renameEditJoint("head", to: "skull")
        XCTAssertEqual(editor.game.entities["Arm"]?.poseStack?.joints?[0].joint, "skull")
        XCTAssertEqual(editor.game.entities["Arm"]?.poseStack?.layers?[0].mask?.include, ["skull"])
        XCTAssertEqual(editor.game.entities["Hat"]?.joint, "skull")
        XCTAssertEqual(editor.game.poseClips["Nod"]?.joints[0].joint, "skull")

        // Delete crown.
        editor.clickEditJoint("crown", mode: .replace)
        editor.deleteEditJoints()
        XCTAssertNil(editor.game.skeletons["rig"]?.index(of: "crown"))

        // Undo everything back to initialSkeleton.
        while editor.game.skeletons["rig"] != initialSkeleton, editor.canUndo {
            editor.undo()
        }
        XCTAssertEqual(editor.game.skeletons["rig"], initialSkeleton)
    }

    @MainActor func testShapeKeyParityRenameDuplicateFromCageMirrorSoloAndUndo() throws {
        let editor = try makeEditor()
        let baseCage = try editor.game.bindingCage("arm")

        // Create a new key from the mesh-edit cage workflow (begin -> edit -> commit).
        let beforeSteps = editor.history.undo.count
        editor.beginShapeKeyFromMeshEditCage(for: "arm", on: "Arm", named: "swell.L")
        let draft = try XCTUnwrap(editor.shapeKeyDraft)
        XCTAssertNotNil(editor.meshEdit)
        XCTAssertEqual(editor.game.entities["Arm"]?.hidden, true)

        // Move vertices on +X side of the draft shape without changing topology.
        var recipe = try XCTUnwrap(editor.game.shapes[draft.draftShape])
        let pull = PolyEdit(kind: "transform",
                            select: PolySelector(kind: "box", element: .vertex, low: V3(0.05, -0.3, -1), high: V3(1, 0.3, 1)),
                            offset: V3(0.12, 0, 0))
        recipe.edits = [pull]
        try editor.game.modelShape(recipe, as: draft.draftShape)
        _ = editor.meshSession // refreshes mesh preview to edited cage

        let createdName = try XCTUnwrap(editor.commitShapeKeyFromMeshEditCage())
        XCTAssertEqual(createdName, "swell.L")
        XCTAssertNil(editor.shapeKeyDraft)
        XCTAssertNil(editor.meshEdit)
        XCTAssertNil(editor.game.entities[draft.draftEntity])
        XCTAssertNil(editor.game.shapes[draft.draftShape])
        XCTAssertNil(editor.game.entities["Arm"]?.hidden)
        XCTAssertEqual(editor.selection, .entity("Arm"))
        XCTAssertEqual(editor.history.undo.count, beforeSteps + 1)
        let key = try XCTUnwrap(editor.game.bindings["arm"]?.keys?.first(where: { $0.name == "swell.L" }))
        XCTAssertFalse(key.vertices.isEmpty)
        XCTAssertTrue(key.offsets.allSatisfy { abs($0.x - 0.12) < 1e-5 })

        // Verify cancel cleans up without creating a key.
        editor.beginShapeKeyFromMeshEditCage(for: "arm", on: "Arm", named: "discarded")
        let cancelledDraft = try XCTUnwrap(editor.shapeKeyDraft)
        editor.cancelShapeKeyFromMeshEditCage()
        XCTAssertNil(editor.shapeKeyDraft)
        XCTAssertNil(editor.game.entities[cancelledDraft.draftEntity])
        XCTAssertNil(editor.game.shapes[cancelledDraft.draftShape])
        XCTAssertEqual(editor.game.bindings["arm"]?.keys?.count, 1)

        // Duplicate, rename, mirror across X/Y/Z.
        let dup = try XCTUnwrap(editor.duplicateShapeKey("swell.L", in: "arm"))
        XCTAssertEqual(dup, "swell.L copy")
        editor.renameShapeKey("swell.L copy", to: "bump", in: "arm")
        XCTAssertEqual(editor.game.bindings["arm"]?.keys?.map(\.name), ["swell.L", "bump"])
        editor.mirrorShapeKey("swell.L", axis: 0, in: "arm")
        XCTAssertEqual(editor.game.bindings["arm"]?.keys?.map(\.name), ["swell.L", "bump", "swell.R"])
        editor.mirrorShapeKey("bump", axis: 1, in: "arm")
        editor.mirrorShapeKey("bump", axis: 2, in: "arm")
        let bumpAfter = try XCTUnwrap(editor.game.bindings["arm"]?.keys?.first(where: { $0.name == "bump" }))
        XCTAssertEqual(bumpAfter.vertices.count, key.vertices.count)

        // Solo / Pin preview toggle (with undo/redo).
        editor.setShapeKeyValue("swell.L", 0.3, on: "Arm")
        editor.setShapeKeyValue("bump", 0.7, on: "Arm")
        editor.toggleSoloShapeKey("swell.L", on: "Arm")
        XCTAssertTrue(editor.isShapeKeySolo("swell.L", on: "Arm"))
        XCTAssertEqual(editor.game.entities["Arm"]?.shapeKeys?["swell.L"], 1)
        XCTAssertEqual(editor.game.entities["Arm"]?.shapeKeys?["bump"], 0)
        editor.toggleSoloShapeKey("swell.L", on: "Arm")
        XCTAssertFalse(editor.isShapeKeySolo("swell.L", on: "Arm"))
        XCTAssertEqual(editor.game.entities["Arm"]?.shapeKeys?["swell.L"] ?? -1, 0.3, accuracy: 1e-6)
        XCTAssertEqual(editor.game.entities["Arm"]?.shapeKeys?["bump"] ?? -1, 0.7, accuracy: 1e-6)
        editor.undo()
        XCTAssertEqual(editor.game.entities["Arm"]?.shapeKeys?["swell.L"], 1)
        editor.redo()
        XCTAssertEqual(editor.game.entities["Arm"]?.shapeKeys?["swell.L"] ?? -1, 0.3, accuracy: 1e-6)

        // Clear entity values, remove keys, undo/redo.
        editor.clearShapeKeyValue("swell.L", on: "Arm")
        editor.clearShapeKeyValue("bump", on: "Arm")
        editor.clearShapeKeyValue("swell.R", on: "Arm")
        editor.removeShapeKey("bump", from: "arm")
        XCTAssertFalse(editor.game.bindings["arm"]?.keys?.contains(where: { $0.name == "bump" }) == true)
        editor.undo()
        XCTAssertTrue(editor.game.bindings["arm"]?.keys?.contains(where: { $0.name == "bump" }) == true)
        XCTAssertEqual(try editor.game.bindingCage("arm").vertexCount, baseCage.vertexCount)
    }

    @MainActor func testWeightPaintMultiAxisMirrorSessionAndUndoRedo() throws {
        let editor = try makeEditor(rings: 21, segments: 16)
        let count = try editor.game.bindingCage("arm").vertexCount
        let all = JointWeights(joint: "root", vertices: Array(0..<count), weights: [Float](repeating: 1, count: count))
        try editor.game.setBinding(SkinBinding(shape: "tube", skeleton: "rig", vertices: count, weights: [all]), named: "arm")
        let original = try XCTUnwrap(editor.game.bindings["arm"])

        editor.enterWeightPaint()
        editor.weightPaint?.joint = "arm.L"
        editor.weightPaint?.mirrorAxes = ["x", "z"]
        editor.weightPaint?.radius = 0.22
        editor.weightPaint?.strength = 0.5
        let steps = editor.history.undo.count

        editor.beginWeightStroke(at: V3(0.25, 0.1, 0.1))
        XCTAssertEqual(editor.game.bindings["arm"], original, "binding rebuild deferred until stroke end")
        let liveMid = try XCTUnwrap(editor.activeWeightValues(for: "arm.L"))
        XCTAssertGreaterThan(liveMid.max() ?? 0, 0)
        // LiveMesh tint was updated immediately.
        let bench = try XCTUnwrap(editor.weightBench)
        XCTAssertTrue(bench.live.hasTints)

        editor.continueWeightStroke(to: V3(0.25, 0.3, 0.1))
        editor.endWeightStroke()
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        let committed = try XCTUnwrap(editor.game.bindings["arm"])
        XCTAssertNotEqual(committed, original)
        // X-mirror painted arm.R as well.
        let rightWeights = try editor.game.jointWeights(of: "arm", joint: "arm.R")
        XCTAssertGreaterThan(rightWeights.max() ?? 0, 0.1)

        // Undo / redo restore exact weights.
        editor.undo()
        XCTAssertEqual(editor.game.bindings["arm"], original)
        editor.redo()
        XCTAssertEqual(editor.game.bindings["arm"], committed)

        // Y-mirror test on root-less joint "head" (stays "head" on -Y).
        editor.weightPaint?.joint = "head"
        editor.weightPaint?.mirrorAxes = ["y"]
        editor.beginWeightStroke(at: V3(0, 0.6, 0.25))
        editor.endWeightStroke()
        let headW = try editor.game.jointWeights(of: "arm", joint: "head")
        let cage = try editor.game.bindingCage("arm")
        let posY = try XCTUnwrap(cage.positions.indices.min { length(cage.positions[$0] - V3(0, 0.6, 0.25)) < length(cage.positions[$1] - V3(0, 0.6, 0.25)) })
        let negY = try XCTUnwrap(cage.positions.indices.min { length(cage.positions[$0] - V3(0, -0.6, 0.25)) < length(cage.positions[$1] - V3(0, -0.6, 0.25)) })
        XCTAssertGreaterThan(headW[posY], 0.1)
        XCTAssertGreaterThan(headW[negY], 0.1)

        // Cancelled stroke leaves binding unchanged and adds no undo step.
        let beforeCancel = editor.game.bindings["arm"]
        let beforeCancelSteps = editor.history.undo.count
        editor.beginWeightStroke(at: V3(0.25, -0.4, 0))
        editor.endWeightStroke(cancel: true)
        XCTAssertEqual(editor.game.bindings["arm"], beforeCancel)
        XCTAssertEqual(editor.history.undo.count, beforeCancelSteps)

        // Also verify sequence-staged viewport updates cleanly on stroke end.
        editor.newSequence("Shot")
        editor.toggleTimeline()
        _ = editor.presentedScene(aspect: 4.0 / 3.0)
        editor.beginWeightStroke(at: V3(0, -0.5, 0.25))
        editor.endWeightStroke()
        let staged = try XCTUnwrap(editor.stagedGame())
        XCTAssertEqual(staged.bindings["arm"], editor.game.bindings["arm"])

        editor.leaveWeightPaint()
        XCTAssertNil(editor.weightBench)
    }

    @MainActor func testRenderVisualVerificationPNGs() throws {
        guard let dir = ProcessInfo.processInfo.environment["MERIDIAN_RIG_VISUAL_DIR"], !dir.isEmpty else {
            throw XCTSkip("Set MERIDIAN_RIG_VISUAL_DIR to render visual verification PNGs")
        }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let width = 640, height = 480
        let renderer = SoftwareRenderer()
        let settings = try RenderSettings(width: width, height: height)
        let aspect = Float(width) / Float(height)

        func pngError(_ text: String) -> NSError {
            NSError(domain: "StudioRigEditTests", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
        }

        func writePNG(_ image: CGImage, name: String) throws {
            let url = folder.appendingPathComponent(name)
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw pngError("Could not create PNG destination \(url.path)")
            }
            CGImageDestinationAddImage(dest, image, nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest), "Failed to write \(url.path)")
        }

        func renderImage(_ scene: RenderScene) throws -> CGImage {
            let frame = renderer.render(scene, settings: settings)
            let data = try frame.png(settings: settings)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let img = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw pngError("Could not decode CGImage from rendered frame")
            }
            return img
        }

        func composite(base: CGImage, draw: (CGContext) -> Void) throws -> CGImage {
            guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw pngError("Could not create bitmap context")
            }
            ctx.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))
            ctx.saveGState()
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ns
            draw(ctx)
            NSGraphicsContext.restoreGraphicsState()
            ctx.restoreGState()
            return try XCTUnwrap(ctx.makeImage())
        }

        func drawBadge(_ text: String, _ color: NSColor) {
            let attr = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: color
            ])
            let sz = attr.size()
            let rect = CGRect(x: 16, y: 16, width: sz.width + 16, height: sz.height + 10)
            NSColor.black.withAlphaComponent(0.72).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            attr.draw(at: CGPoint(x: 24, y: 21))
        }

        // 1. Bone Edit viewport overlay on a rigged figure.
        let boneEditor = try makeEditor(rings: 25, segments: 20)
        try boneEditor.game.editSkeleton("rig") { skel in
            try skel.add(SkeletonJoint(name: "hand.L", parent: "arm.L", tail: V3(0.22, 0.05, 0)), head: V3(0.62, 0.35, 0))
            try skel.add(SkeletonJoint(name: "hand.R", parent: "arm.R", tail: V3(-0.22, 0.05, 0)), head: V3(-0.62, 0.35, 0))
            try skel.add(SkeletonJoint(name: "leg.L", parent: "root", tail: V3(0.05, -0.4, 0)), head: V3(0.18, -0.8, 0))
            try skel.add(SkeletonJoint(name: "leg.R", parent: "root", tail: V3(-0.05, -0.4, 0)), head: V3(-0.18, -0.8, 0))
            try skel.roll("arm.L", by: 0.55)
        }
        try boneEditor.game.upsert(Entity(id: "Floor", mesh: "cube", position: D3(0, -1.45, 0),
                                          scale: V3(8, 0.1, 8), color: V3(0.22, 0.24, 0.28), roughness: 0.9))
        boneEditor.game.camera = Camera(position: D3(0.25, 0.15, 3.0), yaw: -0.08, pitch: -0.05)
        boneEditor.enterBoneEdit()
        boneEditor.clickEditJoint("spine", mode: .replace)
        boneEditor.clickEditJoint("arm.L", mode: .extend)
        boneEditor.boneEdit?.hover = "hand.L"
        boneEditor.boneEdit?.showAxes = true
        boneEditor.boneEdit?.showNames = true
        boneEditor.boneEdit?.mirror = true
        let boneBase = try renderImage(boneEditor.presentedScene(aspect: aspect))
        let boneView = ViewRays(camera: boneEditor.game.camera, size: V2(Float(width), Float(height)))
        let boneImg = try composite(base: boneBase) { _ in
            boneEditor.drawBoneEdit(view: boneView, badge: drawBadge)
        }
        try writePNG(boneImg, name: "01_bone_edit_overlay.png")

        // 2. Weight paint heatmap across a dense (~25k-tri) mesh after mirrored X and Y dabs.
        let wpEditor = try makeEditor(rings: 181, segments: 72)
        let wpCount = try wpEditor.game.bindingCage("arm").vertexCount
        let wpAll = JointWeights(joint: "root", vertices: Array(0..<wpCount), weights: [Float](repeating: 1, count: wpCount))
        try wpEditor.game.setBinding(SkinBinding(shape: "tube", skeleton: "rig", vertices: wpCount, weights: [wpAll]), named: "arm")
        wpEditor.game.camera = Camera(position: D3(0, 0.05, 2.3), yaw: 0, pitch: 0)
        wpEditor.enterWeightPaint()
        wpEditor.weightPaint?.joint = "head"
        wpEditor.weightPaint?.mirrorAxes = ["x", "y"]
        wpEditor.weightPaint?.radius = 0.22
        wpEditor.weightPaint?.strength = 0.85
        wpEditor.beginWeightStroke(at: V3(0.18, 0.45, 0.17))
        wpEditor.continueWeightStroke(to: V3(0.12, 0.30, 0.22))
        wpEditor.endWeightStroke()
        let wpView = ViewRays(camera: wpEditor.game.camera, size: V2(Float(width), Float(height)))
        wpEditor.weightPaint?.cursor = wpView.project(D3(0.12, 0.30, 0.22))
        let wpBase = try renderImage(wpEditor.presentedScene(aspect: aspect))
        let wpImg = try composite(base: wpBase) { _ in
            _ = wpEditor.drawWeights(view: wpView, in: CGRect(x: 0, y: 0, width: width, height: height))
            drawBadge("Weight paint  ·  Mirror X + Y  ·  \(wpCount) verts", .white)
        }
        try writePNG(wpImg, name: "02_weight_paint_heatmap.png")

        // 3. Shape key created from edited mesh cage blended from 0 -> 0.5 -> 1.0 side by side.
        let skEditor = try makeEditor(rings: 25, segments: 24)
        skEditor.beginShapeKeyFromMeshEditCage(for: "arm", on: "Arm", named: "bulge")
        let draft = try XCTUnwrap(skEditor.shapeKeyDraft)
        var recipe = try XCTUnwrap(skEditor.game.shapes[draft.draftShape])
        var swell = PolyEdit(kind: "transform",
                             select: PolySelector(kind: "nearest", element: .vertex, point: V3(0, 0.2, 0.25)),
                             offset: V3(0.28, 0, 0.22))
        swell.radius = 0.65
        recipe.edits = [swell]
        try skEditor.game.modelShape(recipe, as: draft.draftShape)
        _ = skEditor.meshSession
        _ = try XCTUnwrap(skEditor.commitShapeKeyFromMeshEditCage())

        try skEditor.game.upsert(Entity(id: "Arm0", mesh: "arm", position: D3(-1.05, 0, 0), color: V3(0.62, 0.72, 0.85), roughness: 0.5))
        try skEditor.game.upsert(Entity(id: "Arm5", mesh: "arm", position: D3(0.0, 0, 0), color: V3(0.55, 0.85, 0.75), roughness: 0.5))
        try skEditor.game.upsert(Entity(id: "Arm1", mesh: "arm", position: D3(1.05, 0, 0), color: V3(0.92, 0.66, 0.45), roughness: 0.5))
        skEditor.game.remove("Arm")
        skEditor.game.remove("Prop")
        try skEditor.game.upsert(Entity(id: "Floor", mesh: "cube", position: D3(0, -1.0, 0),
                                        scale: V3(10, 0.1, 10), color: V3(0.2, 0.22, 0.26), roughness: 0.9))
        try skEditor.game.setShapeKeyValue("bulge", 0.0, on: "arm", entity: "Arm0")
        try skEditor.game.setShapeKeyValue("bulge", 0.5, on: "arm", entity: "Arm5")
        try skEditor.game.setShapeKeyValue("bulge", 1.0, on: "arm", entity: "Arm1")
        skEditor.game.camera = Camera(position: D3(0, 0.3, 3.8), yaw: 0, pitch: -0.05)
        let skBase = try renderImage(skEditor.game.scene(from: nil, aspect: aspect))
        let skView = ViewRays(camera: skEditor.game.camera, size: V2(Float(width), Float(height)))
        let skImg = try composite(base: skBase) { _ in
            drawBadge("Shape key 'bulge' (from mesh-edit cage)  ·  0.0  →  0.5  →  1.0", .white)
            for (pos, text) in [(D3(-1.05, -0.78, 0.3), "0.0"), (D3(0.0, -0.78, 0.3), "0.5"), (D3(1.05, -0.78, 0.3), "1.0")] {
                if let p = skView.project(pos) {
                    let attr = NSAttributedString(string: text, attributes: [
                        .font: NSFont.systemFont(ofSize: 13, weight: .bold),
                        .foregroundColor: NSColor.white
                    ])
                    attr.draw(at: CGPoint(x: CGFloat(p.x) - 10, y: CGFloat(p.y) + 4))
                }
            }
        }
        try writePNG(skImg, name: "03_shape_key_blend.png")
    }
}
#endif
