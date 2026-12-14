#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

/// Pinning in the viewport, ropes, trying a deformable with the physics
/// test, and the thickness overlay.
final class DeformablePinTests: XCTestCase {
    private let view = ViewRays(camera: Camera(position: D3(0, 5, 3), yaw: 0, pitch: -0.9), size: V2(1200, 800))

    @MainActor private func cloth() throws -> Editor {
        let editor = try DeformableEditorTests.stage()
        editor.setDeformableKind(.cloth)
        return editor
    }

    @MainActor func testABoxDraggedInPinModePicksTheParticlesInsideItAndLeavingRestoresSelection() throws {
        let editor = try cloth()
        let input = DeformableInput(editor: editor)
        let points = try XCTUnwrap(editor.game.deformableParticles("cover"))
        let near = Set(points.indices.filter { points[$0].z > 0.95 })
        XCTAssertEqual(near.count, 21)
        let screen = near.compactMap { view.project(points[$0]) }
        let low = screen.reduce(V2(repeating: .infinity)) { pointwiseMin($0, $1) } - 2
        let high = screen.reduce(V2(repeating: -.infinity)) { pointwiseMax($0, $1) } + 2

        XCTAssertFalse(input.mouseDown(low, view: view, mode: .replace), "outside pin mode a click selects objects")
        editor.togglePinMode()
        XCTAssertEqual(editor.pinTarget, "cover")
        XCTAssertTrue(input.mouseDown(low, view: view, mode: .replace))
        XCTAssertTrue(input.mouseDragged(high, view: view))
        XCTAssertTrue(input.mouseUp(view: view))
        XCTAssertEqual(editor.physicsTools.picked, near)

        let corner = try XCTUnwrap(view.project(points[0]))
        XCTAssertTrue(input.mouseDown(corner + 1, view: view, mode: .toggle))
        XCTAssertTrue(input.mouseUp(view: view))
        XCTAssertEqual(editor.physicsTools.picked, near.symmetricDifference([0]), "Command toggles the clicked point")

        editor.togglePinMode()
        XCTAssertNil(editor.pinTarget)
        XCTAssertFalse(input.mouseDown(low, view: view, mode: .replace), "leaving pin mode gives clicks back")
        editor.togglePinMode()
        editor.choose(.world)
        XCTAssertNil(editor.pinTarget, "pin mode ends with the selection")
    }

    @MainActor func testPinsHoldInPlaceFollowOrAttachAndAPointIsHeldOnce() throws {
        let editor = try cloth()
        try editor.game.upsert(Entity(id: "pole", position: D3(0, 2, 1.2), scale: V3(0.1, 3, 0.1), solid: true))
        try editor.game.upsert(Entity(id: "crate", position: D3(0, 0.5, -2), body: Meridian.Body(kind: .dynamic)))
        editor.choose(.entity("cover"))
        editor.togglePinMode()
        let steps = editor.history.undo.count
        XCTAssertEqual(editor.pinPicked(), "Pick points first: click them, or drag a box around them.")

        editor.pickParticles([0, 1, 2], mode: .replace)
        XCTAssertNil(editor.pinPicked())
        XCTAssertEqual(editor.entity?.deformable?.pins, [DeformablePin(vertices: [0, 1, 2])])
        XCTAssertEqual(editor.history.undo.count, steps + 1)

        editor.pickParticles([2, 3], mode: .replace)
        XCTAssertNil(editor.pinPicked(to: "pole"))
        let pins = try XCTUnwrap(editor.entity?.deformable?.pins)
        XCTAssertEqual(pins.map(\.vertices), [[0, 1], [2, 3]], "point 2 moved to the new pin")
        XCTAssertEqual(pins[1].offsets?.count, 2, "the engine bound the new pin where the points are")
        XCTAssertEqual(PinRules.target(pins[1]), "Follows pole")
        XCTAssertEqual(editor.game.deformableReport("cover")?.pinned, 4)

        editor.pickParticles([440], mode: .replace)
        let refused = try XCTUnwrap(editor.pinPicked(to: "pole", attach: true))
        XCTAssertTrue(refused.hasPrefix("pole is not a dynamic body"), refused)
        XCTAssertEqual(editor.entity?.deformable?.pins?.count, 2)
        XCTAssertNil(editor.pinPicked(to: "crate", attach: true))
        XCTAssertEqual(editor.game.deformableReport("cover")?.attached, 1)
        let layout = try XCTUnwrap(editor.game.deformableLayout("cover"))
        XCTAssertEqual(PinRules.holds(try XCTUnwrap(editor.entity?.deformable), layout: layout)[440], .attached)

        editor.pickParticles([1, 3], mode: .replace)
        XCTAssertNil(editor.releasePicked())
        XCTAssertEqual(editor.entity?.deformable?.pins?.map(\.vertices), [[0], [2], [440]])
        XCTAssertEqual(editor.entity?.deformable?.pins?[1].offsets?.count, 1, "offsets follow the points kept")
        XCTAssertNil(editor.removePin(0))
        XCTAssertEqual(editor.entity?.deformable?.pins?.count, 2)
        editor.undo()
        XCTAssertEqual(editor.entity?.deformable?.pins?.count, 3)
    }

    @MainActor func testANewRopeHangsBetweenTwoHeldEndsAndItsPathCanBeShaped() throws {
        let editor = try cloth()
        editor.addRope()
        let rope = try XCTUnwrap(editor.entity)
        XCTAssertEqual(rope.deformable?.kind, .rope)
        XCTAssertEqual(rope.deformable?.pins?.map(\.vertices), [[0], [24]])
        let world = try XCTUnwrap(editor.game.worldEntity(rope.id))
        let ends = RopeRules.points(world)
        XCTAssertEqual(((ends[1] - ends[0]) * (ends[1] - ends[0])).sum().squareRoot(), 2, accuracy: 1e-9)
        XCTAssertEqual(editor.game.deformableReport(rope.id)?.pinned, 2)

        XCTAssertNil(editor.changeRope("segments") { RopeRules.resegmenting($0, to: 12) })
        XCTAssertEqual(editor.entity?.deformable?.pins?.map(\.vertices), [[0], [12]], "the end stays the end")
        XCTAssertNil(editor.changeRope { RopeRules.inserting($0, after: 0) })
        XCTAssertEqual(editor.entity?.deformable?.rope?.points.count, 3)
        XCTAssertEqual(editor.changeRope { RopeRules.length($0, 1000) }, "A rope can be at most 8 times as long as its path.")

        // Dragging the middle ring is one step, and a path longer than the rope makes it taut.
        let input = DeformableInput(editor: editor)
        let middle = RopeRules.points(try XCTUnwrap(editor.game.worldEntity(rope.id)))[1]
        let grab = try XCTUnwrap(view.project(middle))
        let steps = editor.history.undo.count
        XCTAssertTrue(input.mouseDown(grab, view: view, mode: .replace))
        XCTAssertTrue(input.mouseDragged(grab + V2(0, 60), view: view))
        XCTAssertTrue(input.mouseDragged(grab + V2(0, 400), view: view))
        XCTAssertTrue(input.mouseUp(view: view))
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        let path = try XCTUnwrap(editor.entity?.deformable?.rope)
        XCTAssertLessThan(path.points[1].y, middle.y - rope.position.y - 0.5, "the point moved down")
        XCTAssertGreaterThanOrEqual(path.length ?? .infinity, RopeRules.length(of: path) - 1e-9)

        XCTAssertNil(editor.changeRope { RopeRules.removing($0, point: 1) })
        XCTAssertEqual(editor.entity?.deformable?.rope?.points.count, 2)
        XCTAssertNil(editor.changeRope { RopeRules.removing($0, point: 1) }, "a rope keeps two points")
        XCTAssertEqual(editor.entity?.deformable?.rope?.points.count, 2)
    }

    @MainActor func testThePhysicsTestRunsTheClothAndEndingItRestoresTheRestShape() throws {
        let editor = try cloth()
        let rest = try XCTUnwrap(editor.game.deformableParticles("cover"))
        editor.testPhysics()
        XCTAssertTrue(editor.testingPhysics)
        editor.game.step(ticks: 30)
        let fallen = try XCTUnwrap(editor.game.deformableParticles("cover"))
        XCTAssertLessThan(fallen[0].y, rest[0].y - 0.5, "the cloth falls in the preview")
        editor.resetDeformableShape()
        XCTAssertEqual(editor.game.deformableParticles("cover"), rest, "reset in the preview puts it back")
        editor.game.step(ticks: 10)
        editor.stopPhysicsPreview(apply: false)
        XCTAssertFalse(editor.testingPhysics)
        XCTAssertEqual(editor.game.deformableParticles("cover"), rest, "ending the test restores the rest shape")

        // A scene saved mid-fall carries its particles; the button clears them as one step.
        editor.game.step(ticks: 20)
        XCTAssertNotEqual(editor.game.deformableParticles("cover"), rest)
        let steps = editor.history.undo.count
        editor.resetDeformableShape()
        XCTAssertEqual(editor.game.deformableParticles("cover"), rest)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        editor.undo()
        XCTAssertNotEqual(editor.game.deformableParticles("cover"), rest)
    }

    /// A cloth of 6,561 points under the thickness overlay: each frame draws at
    /// most the ring budget, spread over the whole cloth.
    @MainActor func testTheThicknessOverlayStaysWithinItsBudget() throws {
        let editor = try DeformableEditorTests.stage(segments: 80)
        editor.setDeformableKind(.cloth)
        editor.addRope()
        editor.setSelection([.entity("cover"), .entity("Rope")])
        XCTAssertTrue(DeformableOverlay.outline(editor, view: view).rings.isEmpty, "nothing without the collider overlay")
        editor.physicsTools.showColliders = true
        func milliseconds(_ body: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }
        var shape = DeformableOverlay.Outline()
        var frame = 0.0
        for _ in 0..<5 { frame += milliseconds { shape = DeformableOverlay.outline(editor, view: view) } }
        XCTAssertEqual(editor.game.deformableReport("cover")?.particles, 6561)
        XCTAssertLessThanOrEqual(shape.rings.count, DeformableOverlay.ringBudget)
        XCTAssertGreaterThan(shape.rings.count, DeformableOverlay.ringBudget / 2, "and uses most of it")
        XCTAssertEqual(shape.lines.count, 2 * 24, "two sides of each of the rope's links")
        let ys = shape.rings.map(\.center.y)
        XCTAssertGreaterThan((ys.max() ?? 0) - (ys.min() ?? 0), 100, "rings cover the whole cloth, not one corner")
        print(String(format: "DEFORMABLE OVERLAY  %.2f ms a frame, %d rings, %d lines", frame / 5, shape.rings.count, shape.lines.count))
        // Loose enough for a debug build on a busy machine; the printed time is the measurement.
        XCTAssertLessThan(frame / 5, 250)
    }
}
#endif
