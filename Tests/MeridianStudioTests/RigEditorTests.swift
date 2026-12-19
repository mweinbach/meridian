#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

/// Weight paint and shape-key sliders on a bound tube: both are thin clients
/// of the core weight and shape-key operations.
final class RigEditorTests: XCTestCase {
    /// A 2 m tube along +Y bound to a root and a left and right joint, every vertex on the root.
    @MainActor private func riggedEditor() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        let spine = (0...16).map { V3(0, Float($0) / 8, 0) }
        try editor.game.modelShape(ShapeRecipe(kind: "sweep", radius: 0.2, segments: 12, spine: spine), as: "tube")
        try editor.game.setSkeleton(Skeleton(joints: [
            SkeletonJoint(name: "root"), SkeletonJoint(name: "side.L", parent: "root", position: V3(0.2, 1, 0)),
            SkeletonJoint(name: "side.R", parent: "root", position: V3(-0.2, 1, 0))
        ]), named: "rig")
        let count = try editor.game.cage(ofShape: "tube").vertexCount
        let all = JointWeights(joint: "root", vertices: Array(0..<count), weights: [Float](repeating: 1, count: count))
        try editor.game.setBinding(SkinBinding(shape: "tube", skeleton: "rig", vertices: count, weights: [all]), named: "arm")
        try editor.game.upsert(Entity(id: "Arm", mesh: "arm", position: .zero))
        try editor.game.upsert(Entity(id: "Box", position: D3(3, 0, 0)))
        editor.game.camera = Camera(position: D3(0, 1, 3.2), yaw: 0, pitch: 0)
        editor.choose(.entity("Arm"))
        return editor
    }

    @MainActor private func view(_ editor: Editor) -> ViewRays { ViewRays(camera: editor.game.camera, size: V2(800, 600)) }

    @MainActor private func weight(_ editor: Editor, _ joint: String, near point: V3) throws -> Float {
        let cage = try editor.game.bindingCage("arm")
        let v = try XCTUnwrap(cage.positions.indices.min { length(cage.positions[$0] - point) < length(cage.positions[$1] - point) })
        return try editor.game.jointWeights(of: "arm", joint: joint)[v]
    }

    @MainActor func testWeightPaintEntersOnlyOnBoundObjects() throws {
        let editor = try riggedEditor()
        editor.choose(.entity("Box"))
        XCTAssertNil(editor.selectedBinding)
        editor.enterWeightPaint()
        XCTAssertNil(editor.weightPaint)
        editor.choose(.entity("Arm"))
        editor.toggleWeightPaint()
        XCTAssertEqual(editor.weightPainting?.binding, "arm")
        XCTAssertEqual(editor.weightPainting?.joint, "root")
        // Removing the object ends the mode without anyone telling it.
        editor.edit { try $0.remove("Arm") }
        XCTAssertNil(editor.weightPainting)
        editor.undo()
        XCTAssertNotNil(editor.weightPainting)
        editor.toggleWeightPaint()
        XCTAssertNil(editor.weightPaint)
    }

    @MainActor func testAStrokeIsOneUndoStepAndFollowsItsPath() throws {
        let editor = try riggedEditor()
        editor.enterWeightPaint()
        editor.weightPaint?.joint = "side.L"
        editor.weightPaint?.strength = 0.5
        editor.weightPaint?.radius = 0.3
        let original = try XCTUnwrap(editor.game.bindings["arm"]), steps = editor.history.undo.count
        editor.beginWeightStroke(at: V3(0.2, 1.9, 0))
        // Mid-stroke, live weights update immediately while the persisted binding waits for endWeightStroke.
        XCTAssertEqual(editor.game.bindings["arm"], original)
        let first = try XCTUnwrap(editor.activeWeightValues(for: "side.L"))
        XCTAssertGreaterThan(first.max() ?? 0, 0)
        // A move shorter than a quarter of the radius does not dab again.
        editor.continueWeightStroke(to: V3(0.2, 1.85, 0))
        XCTAssertEqual(editor.activeWeightValues(for: "side.L"), first)
        editor.continueWeightStroke(to: V3(0.2, 1.9, 0))
        XCTAssertEqual(editor.activeWeightValues(for: "side.L"), first)
        for y in stride(from: Float(1.8), to: 1.25, by: -0.1) { editor.continueWeightStroke(to: V3(0.2, y, 0)) }
        editor.continueWeightStroke(to: V3(0.2, 1.2, 0))
        editor.endWeightStroke()
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertEqual(editor.history.undo.last?.label, "Paint weights")
        let painted = try XCTUnwrap(editor.game.bindings["arm"])
        XCTAssertGreaterThan(try weight(editor, "side.L", near: V3(0.2, 1.5, 0)), 0.3)
        XCTAssertEqual(try weight(editor, "side.L", near: V3(0, 0, 0.2)), 0)
        for row in try editor.game.weights(of: "arm") {
            XCTAssertEqual(row.weights.reduce(0, +), 1, accuracy: 1e-5)
            XCTAssertLessThanOrEqual(row.weights.count, 4)
        }
        editor.undo()
        XCTAssertEqual(editor.game.bindings["arm"], original)
        XCTAssertNotNil(editor.weightPainting, "undo keeps the mode")
        editor.redo()
        XCTAssertEqual(editor.game.bindings["arm"], painted)

        // The same path gives the same weights however the pointer reported it.
        editor.undo()
        editor.beginWeightStroke(at: V3(0.2, 1.9, 0))
        for y in stride(from: Float(1.875), to: 1.21, by: -0.025) { editor.continueWeightStroke(to: V3(0.2, y, 0)) }
        editor.continueWeightStroke(to: V3(0.2, 1.2, 0))
        editor.endWeightStroke()
        XCTAssertEqual(editor.game.bindings["arm"], painted)
    }

    @MainActor func testMirrorPaintsTheCounterpartJointOnTheOtherSide() throws {
        let editor = try riggedEditor()
        editor.enterWeightPaint()
        editor.weightPaint?.joint = "side.L"
        editor.weightPaint?.mirror = true
        editor.weightPaint?.radius = 0.15
        editor.weightPaint?.strength = 0.6
        let steps = editor.history.undo.count
        editor.beginWeightStroke(at: V3(0.2, 1, 0))
        editor.continueWeightStroke(to: V3(0.2, 1.2, 0))
        editor.endWeightStroke()
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        let cage = try editor.game.bindingCage("arm")
        let left = try editor.game.jointWeights(of: "arm", joint: "side.L"), right = try editor.game.jointWeights(of: "arm", joint: "side.R")
        XCTAssertGreaterThan(left.max() ?? 0, 0.5)
        var compared = 0
        for (v, p) in cage.positions.enumerated() {
            guard let twin = cage.positions.firstIndex(where: { length($0 - V3(-p.x, p.y, p.z)) < 1e-5 }) else { continue }
            XCTAssertEqual(left[v], right[twin], accuracy: 1e-5)
            compared += 1
        }
        XCTAssertEqual(compared, cage.vertexCount)
        XCTAssertEqual(try weight(editor, "side.R", near: V3(0.2, 1, 0)), 0, "each side keeps its own joint")
        // Without a counterpart the dab lands on the same joint.
        XCTAssertEqual(WeightPaint(entity: "Arm", binding: "arm", joint: "root", mirror: true).dab(at: V3(0.1, 1, 0), joints: ["root"]).map(\.joint), ["root", "root"])
    }

    @MainActor func testThePointerPaintsAndPicksThroughTheViewport() throws {
        let editor = try riggedEditor()
        editor.enterWeightPaint()
        editor.weightPaint?.joint = "side.L"
        let view = view(editor)
        let front = try XCTUnwrap(view.project(D3(0, 1.5, 0.2))), lower = try XCTUnwrap(view.project(D3(0, 1.2, 0.2)))
        let hit = try XCTUnwrap(editor.weightHit(front, view: view))
        XCTAssertLessThan(length(hit.point - V3(0, 1.5, 0.2)), 0.02, "the hit comes back in the shape's rest space")
        let steps = editor.history.undo.count
        XCTAssertTrue(editor.weightPointerDown(front, view: view, shift: false, option: false))
        XCTAssertTrue(editor.weightPointerDragged(lower, view: view))
        XCTAssertTrue(editor.weightPointerUp())
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertGreaterThan(try weight(editor, "side.L", near: V3(0, 1.5, 0.2)), 0.1)
        // Option leaves the click to the camera; empty space is swallowed so the object stays selected.
        XCTAssertFalse(editor.weightPointerDown(front, view: view, shift: false, option: true))
        XCTAssertTrue(editor.weightPointerDown(V2(5, 5), view: view, shift: false, option: false))
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        _ = editor.weightPointerUp()

        // Select mode picks vertices; numbers then set their weights exactly.
        editor.weightPaint?.mode = .select
        XCTAssertTrue(editor.weightPointerDown(front, view: view, shift: false, option: false))
        XCTAssertTrue(editor.weightPointerDown(lower, view: view, shift: true, option: false))
        let picked = try XCTUnwrap(editor.weightPainting?.selected)
        XCTAssertEqual(picked.count, 2)
        XCTAssertEqual(editor.history.undo.count, steps + 1, "picking is not an edit")
        editor.setPickedWeight(1, joint: "side.R")
        XCTAssertEqual(editor.history.undo.count, steps + 2)
        XCTAssertEqual(editor.pickedWeights.first?.joint, "side.R")
        XCTAssertEqual(editor.pickedWeights.first?.weight ?? 0, 1, accuracy: 1e-6)
        let column = try editor.game.jointWeights(of: "arm", joint: "side.R")
        XCTAssertEqual(column.indices.filter { column[$0] > 0 }, picked)
        // Clean-up buttons act on the picks.
        editor.applyWeightEdits([WeightEdit(kind: "set", joint: "root", amount: 1)], label: "Reset")
        XCTAssertEqual(try editor.game.jointWeights(of: "arm", joint: "side.R").max(), 0)
        XCTAssertGreaterThan(try weight(editor, "side.L", near: V3(0, 1.35, 0.2)), 0, "unpicked vertices keep their paint")
        XCTAssertTrue(editor.weightPointerDown(front, view: view, shift: true, option: false))
        XCTAssertEqual(editor.weightPainting?.selected.count, 1)
    }

    @MainActor func testTheWeightViewShadesTheVisibleSurface() throws {
        let editor = try riggedEditor()
        let cage = try XCTUnwrap(editor.game.presentedCage(of: "Arm")), geometry = MeshGeometry(cage)
        let view = view(editor)
        let projection = MeshProjection(geometry, pose: Pose(editor.game.entities["Arm"]!), camera: view.camera, size: view.size)
        let weights = cage.positions.map { $0.y > 1 ? Float(1) : 0 }
        let pixels = WeightOverlay.pixels(geometry, projection, weights: weights)
        func pixel(_ world: D3) throws -> (r: UInt32, g: UInt32, b: UInt32, a: UInt32) {
            let p = try XCTUnwrap(view.project(world)), value = pixels[Int(p.y) * projection.width + Int(p.x)]
            return (value & 0xff, (value >> 8) & 0xff, (value >> 16) & 0xff, value >> 24)
        }
        let hot = try pixel(D3(0.03, 1.7, 0.2)), cold = try pixel(D3(0.03, 0.3, 0.2)), middle = try pixel(D3(0.03, 1.0625, 0.2))
        XCTAssertGreaterThan(hot.r, hot.b * 3, "full weight is red")
        XCTAssertGreaterThan(cold.b, cold.r * 3, "no weight is blue")
        XCTAssertGreaterThan(middle.g, max(middle.r, middle.b), "the ring between them blends through green")
        XCTAssertEqual(hot.a, 204)
        XCTAssertEqual(pixels[5 * projection.width + 5], 0, "nothing is drawn off the mesh")
        let hit = try XCTUnwrap(WeightOverlay.hit(at: try XCTUnwrap(view.project(D3(0.03, 1.7, 0.2))), geometry: geometry, projection: projection))
        XCTAssertEqual(hit.weights.sum(), 1, accuracy: 1e-5)
        XCTAssertLessThan(length(hit.point(in: cage.positions) - V3(0.03, 1.7, 0.2)), 0.02)
        XCTAssertNil(WeightOverlay.hit(at: V2(5, 5), geometry: geometry, projection: projection))
        XCTAssertLessThan(length(WeightOverlay.heat(-1) - V3(0.05, 0.1, 0.55)), 1e-6, "the ramp clamps")
        XCTAssertLessThan(length(WeightOverlay.heat(2) - V3(0.95, 0.12, 0.08)), 1e-6)
    }

    @MainActor func testAutomaticWeightsAndSkinningAreUndoable() throws {
        let editor = try riggedEditor()
        let original = editor.game.bindings["arm"], steps = editor.history.undo.count
        editor.autoWeights(.distance, binding: "arm")
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertGreaterThan(try weight(editor, "side.L", near: V3(0.2, 1, 0)), 0.3)
        editor.undo()
        XCTAssertEqual(editor.game.bindings["arm"], original)
    }

    @MainActor func testShapeKeySlidersStoreValuesAndKeyUnderTheTimeline() throws {
        let editor = try riggedEditor()
        try editor.game.setShapeKey("bulge", on: "arm", from: .offsets(vertices: [0, 1], offsets: [V3(0, 0, 0.1), V3(0, 0, 0.1)]))
        let key = try XCTUnwrap(editor.game.bindings["arm"]?.keys?.first), target = AnimationTarget.entity("Arm")
        let path = AnimationRegistry.shapeKeyPath("bulge")
        XCTAssertEqual(editor.shapeKeyValue(key, on: editor.game.entities["Arm"]!), 0)
        var steps = editor.history.undo.count
        editor.setShapeKeyValue("bulge", 0.4, on: "Arm")
        XCTAssertEqual(editor.game.entities["Arm"]?.shapeKeys, ["bulge": 0.4])
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        editor.setShapeKeyValue("bulge", 7, on: "Arm")
        XCTAssertEqual(editor.game.entities["Arm"]?.shapeKeys, ["bulge": 1], "a slider stays in the key's range")
        // A drag is one step.
        steps = editor.history.undo.count
        editor.beginGesture()
        for value in [Float(0.9), 0.6, 0.4] { editor.setShapeKeyValue("bulge", value, on: "Arm") }
        editor.finishGesture()
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertEqual(editor.game.entities["Arm"]?.shapeKeys, ["bulge": 0.4])

        editor.newSequence("Shot")
        editor.toggleTimeline()
        XCTAssertTrue(editor.keyingActive)
        XCTAssertEqual(editor.keyState(target, path), .none)
        editor.toggleShapeKeyKey("bulge", on: "Arm")
        XCTAssertEqual(editor.keyState(target, path), .keyed)
        XCTAssertEqual(editor.sequence?.track(target, path)?.sample(at: 0)?.first ?? 0, 0.4, accuracy: 1e-6)
        editor.setPlayhead(60)
        XCTAssertEqual(editor.keyState(target, path), .animated)
        editor.setShapeKeyValue("bulge", 1, on: "Arm")
        XCTAssertEqual(editor.keyState(target, path), .keyed)
        XCTAssertEqual(editor.game.entities["Arm"]?.shapeKeys, ["bulge": 0.4], "the scene keeps its stored value")
        XCTAssertEqual(editor.shapeKeyValue(key, on: editor.game.entities["Arm"]!), 1)
        editor.setPlayhead(30)
        let between = editor.shapeKeyValue(key, on: editor.game.entities["Arm"]!)
        XCTAssertGreaterThan(between, 0.4)
        XCTAssertLessThan(between, 1)
        // Editing another field at the playhead does not write the staged key value into the scene.
        editor.modify { $0.metallic = 0.7 }
        XCTAssertEqual(editor.game.entities["Arm"]?.metallic, 0.7)
        XCTAssertEqual(editor.game.entities["Arm"]?.shapeKeys, ["bulge": 0.4])
        // The staged copy the viewport draws shows the animated key.
        let staged = try XCTUnwrap(editor.stagedGame())
        let base = try editor.game.bindingCage("arm").positions[0]
        XCTAssertEqual(try XCTUnwrap(staged.presentedCage(of: "Arm")).positions[0].z - base.z, 0.1 * between, accuracy: 1e-5)
        // A track holds the object's own value in place.
        editor.message = nil
        editor.clearShapeKeyValue("bulge", on: "Arm")
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.game.entities["Arm"]?.shapeKeys, ["bulge": 0.4])
        editor.toggleShapeKeyKey("bulge", on: "Arm")
        XCTAssertEqual(editor.keyState(target, path), .keyed, "between keys the diamond adds one")
        editor.toggleShapeKeyKey("bulge", on: "Arm")
        XCTAssertEqual(editor.keyState(target, path), .animated)

        // An object without its own value gets one with its first key, in one step; auto-key keys a plain slider move.
        try editor.game.upsert(Entity(id: "Twin", mesh: "arm", position: D3(1, 0, 0)))
        steps = editor.history.undo.count
        editor.toggleShapeKeyKey("bulge", on: "Twin")
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertEqual(editor.game.entities["Twin"]?.shapeKeys, ["bulge": 0])
        XCTAssertEqual(editor.keyState(.entity("Twin"), path), .keyed)
        editor.undo()
        XCTAssertNil(editor.game.entities["Twin"]?.shapeKeys)
        XCTAssertNil(editor.sequence?.track(.entity("Twin"), path))
        editor.timeline.autoKey = true
        editor.setShapeKeyValue("bulge", 0.8, on: "Twin")
        XCTAssertEqual(editor.sequence?.track(.entity("Twin"), path)?.sample(at: 30)?.first ?? 0, 0.8, accuracy: 1e-6)
        XCTAssertEqual(editor.game.entities["Twin"]?.shapeKeys, ["bulge": 0])
    }

    @MainActor func testShapeKeyListAddsMirrorsReordersAndRemoves() throws {
        let editor = try riggedEditor()
        let spine = (0...16).map { V3(0, Float($0) / 8, 0) }
        let swollen = PolyEdit(kind: "transform", select: PolySelector(kind: "box", element: .vertex, low: V3(0.05, 0.4, -1), high: V3(1, 0.6, 1)),
                               offset: V3(0.1, 0, 0))
        try editor.game.modelShape(ShapeRecipe(kind: "sweep", radius: 0.2, segments: 12, spine: spine, edits: [swollen]), as: "swell.L")
        try editor.game.modelShape(ShapeRecipe(kind: "box"), as: "crate")
        XCTAssertEqual(editor.shapeKeySources(for: "arm"), ["swell.L"])
        let steps = editor.history.undo.count
        editor.addShapeKey(from: "swell.L", to: "arm")
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertEqual(editor.game.bindings["arm"]?.keys?.map(\.name), ["swell.L"])
        editor.addShapeKey(from: "swell.L", to: "arm")
        XCTAssertEqual(editor.game.bindings["arm"]?.keys?.map(\.name), ["swell.L", "swell.L 2"])
        editor.mirrorShapeKey("swell.L", in: "arm")
        XCTAssertEqual(editor.game.bindings["arm"]?.keys?.map(\.name), ["swell.L", "swell.L 2", "swell.R"])
        let keys = try XCTUnwrap(editor.game.bindings["arm"]?.keys)
        XCTAssertEqual(keys[2].vertices.count, keys[0].vertices.count)
        XCTAssertTrue(keys[2].offsets.allSatisfy { $0.x < 0 })
        // Mirroring again replaces the counterpart instead of failing.
        editor.mirrorShapeKey("swell.L", in: "arm")
        XCTAssertEqual(editor.game.bindings["arm"]?.keys?.count, 3)
        editor.moveShapeKey("swell.R", by: -2, in: "arm")
        XCTAssertEqual(editor.game.bindings["arm"]?.keys?.map(\.name), ["swell.R", "swell.L", "swell.L 2"])
        editor.moveShapeKey("swell.R", by: -1, in: "arm")
        editor.removeShapeKey("swell.L 2", from: "arm")
        XCTAssertEqual(editor.game.bindings["arm"]?.keys?.map(\.name), ["swell.R", "swell.L"])
        editor.undo()
        XCTAssertEqual(editor.game.bindings["arm"]?.keys?.count, 3)
    }
}
#endif
