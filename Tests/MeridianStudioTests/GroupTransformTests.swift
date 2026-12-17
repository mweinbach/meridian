#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

private func near(_ a: D3, _ b: D3, _ tolerance: Double = 1e-4, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThan(((a - b) * (a - b)).sum().squareRoot(), tolerance, "\(a) ≠ \(b)", file: file, line: line)
}

final class GroupTransformTests: XCTestCase {
    func testPoseMatchesTheEngineHierarchyAndInvertsExactly() throws {
        let game = Game(terrain: false)
        var root = Entity(id: "root", position: D3(3, 1, -2), scale: V3(2, 1, 0.5), yaw: 0.7)
        root.pitch = 0.3
        root.roll = -0.2
        try game.upsert(root)
        var child = Entity(id: "child", position: D3(0.5, 2, 1), scale: V3(1, 3, 1), yaw: -0.4, parent: "root")
        child.pitch = 0.9
        try game.upsert(child)
        let engine = try XCTUnwrap(game.worldEntity("child"))
        let world = try XCTUnwrap(Pose.world("child", in: game.entities))
        near(world.position, engine.position)
        near(world.scale, D3(engine.scale))
        let expected = Mat3(pitch: engine.pitch ?? 0, yaw: engine.yaw, roll: engine.roll ?? 0)
        for i in 0..<3 { near(world.rotation[i], expected[i]) }
        let parent = try XCTUnwrap(Pose.world("root", in: game.entities))
        let local = parent.local(world)
        near(local.position, child.position)
        var written = child
        local.write(to: &written)
        XCTAssertEqual(written.yaw, child.yaw, accuracy: 1e-5)
        XCTAssertEqual(written.pitch ?? 0, 0.9, accuracy: 1e-5)
        XCTAssertNil(written.roll.map { abs($0) > 1e-5 ? $0 : nil } ?? nil)
    }

    @MainActor private func session(_ editor: Editor, _ kind: TransformKind, pivot: PivotMode = .median,
                                    orientation: TransformOrientation = .world) throws -> TransformSession {
        editor.pivot = pivot
        editor.orientation = orientation
        XCTAssertTrue(editor.beginTransform(kind))
        return try XCTUnwrap(editor.transform)
    }

    @MainActor func testMoveParentAndChildMovesTheChildOnce() throws {
        let editor = try stagedEditor()
        editor.setSelection([.entity("a"), .entity("child"), .entity("b"), .light(1)])
        XCTAssertEqual(editor.topLevelIDs, ["a", "b"])
        let before = try XCTUnwrap(editor.game.worldEntity("grandchild")).position
        var next = try session(editor, .move)
        next.delta = .move(D3(1, 2, 3))
        editor.applyTransform(next)
        editor.confirmTransform()
        near(try XCTUnwrap(editor.game.worldEntity("grandchild")).position, before + D3(1, 2, 3))
        near(try XCTUnwrap(editor.game.entities["child"]).position, D3(0, 1, 0))
        near(editor.game.environment.lights[1].position, D3(5, 5, -2))
        XCTAssertEqual(editor.history.undo.last?.label, "Move 3 objects")
        XCTAssertTrue(editor.history.undo.last?.isCompact == false, "A light is environment state")
        editor.undo()
        near(try XCTUnwrap(editor.game.worldEntity("grandchild")).position, before)
        near(editor.game.environment.lights[1].position, D3(4, 3, -5))
    }

    @MainActor func testRotateAndScaleAboutEachPivot() throws {
        let editor = try stagedEditor()
        editor.setSelection([.entity("a"), .entity("c")], active: .entity("c"))
        editor.cursor3D = D3(0, 1, -10)
        let turn = TransformDelta.rotate(axis: D3(0, 1, 0), angle: .pi / 2)
        // Median of a (-2,1,-5) and c (2,1,-5) is (0,1,-5): a quarter turn swaps them across Z.
        var next = try session(editor, .rotate)
        next.delta = turn
        var result = next.result().entities
        near(result.first { $0.id == "a" }!.position, D3(0, 1, -3))
        near(result.first { $0.id == "c" }!.position, D3(0, 1, -7))
        XCTAssertEqual(result[0].yaw, -.pi / 2, accuracy: 1e-5)
        editor.cancelTransform()
        next = try session(editor, .rotate, pivot: .active)
        next.delta = turn
        near(next.result().entities.first { $0.id == "a" }!.position, D3(2, 1, -1))
        editor.cancelTransform()
        next = try session(editor, .rotate, pivot: .cursor)
        next.delta = turn
        near(next.result().entities.first { $0.id == "c" }!.position, D3(5, 1, -12))
        editor.cancelTransform()
        next = try session(editor, .rotate, pivot: .individual)
        next.delta = turn
        result = next.result().entities
        near(result.first { $0.id == "a" }!.position, D3(-2, 1, -5))
        editor.cancelTransform()
        next = try session(editor, .scale, pivot: .bounds)
        next.delta = .scale(D3(2, 1, 1))
        result = next.result().entities
        near(result.first { $0.id == "a" }!.position, D3(-4, 1, -5))
        XCTAssertEqual(result.first { $0.id == "a" }!.scale, V3(2, 1, 1))
        editor.cancelTransform()
        XCTAssertFalse(editor.canUndo, "Cancelled sessions leave no history")
        XCTAssertEqual(editor.game.entities["a"]?.position, D3(-2, 1, -5))
    }

    @MainActor func testLocalOrientationScalesAlongTheActiveObjectsAxes() throws {
        let editor = try stagedEditor()
        var turned = try XCTUnwrap(editor.game.entities["b"])
        turned.yaw = .pi / 2
        try editor.game.upsert(turned)
        editor.setSelection([.entity("b")])
        var next = try session(editor, .scale, orientation: .local)
        next.constraint = .axis(0)
        next.delta = .scale(TransformSession.factors(3, .axis(0)))
        let scaled = try XCTUnwrap(next.result().entities.first)
        XCTAssertEqual(scaled.scale.x, 3, accuracy: 1e-5)
        XCTAssertEqual(scaled.scale.z, 1, accuracy: 1e-5)
        editor.cancelTransform()
        next = try session(editor, .scale, orientation: .world)
        next.delta = .scale(TransformSession.factors(3, .axis(0)))
        let world = try XCTUnwrap(next.result().entities.first)
        XCTAssertEqual(world.scale.z, 3, accuracy: 1e-4, "World X runs along the turned object's local Z")
        editor.cancelTransform()
    }

    @MainActor func testModalGrammarConstrainsAndTypesValues() throws {
        let editor = try stagedEditor()
        editor.setSelection([.entity("b")])
        editor.orientation = .local
        XCTAssertTrue(editor.beginTransform(.move))
        XCTAssertEqual(editor.transformKey("z", shift: false), .handled)
        XCTAssertEqual(editor.transform?.constraint, .axis(2))
        XCTAssertEqual(editor.transform?.orientation, .local)
        editor.transformKey("z", shift: false)
        XCTAssertEqual(editor.transform?.orientation, .world)
        editor.transformKey("z", shift: false)
        XCTAssertEqual(editor.transform?.constraint, .free)
        editor.transformKey("x", shift: true)
        XCTAssertEqual(editor.transform?.constraint, .plane(0))
        editor.transformKey("y", shift: false)
        for key in ["-", "2", ".", ".", "5"] { editor.transformKey(key, shift: false) }
        XCTAssertEqual(editor.transform?.typed, "-2.5")
        near(try XCTUnwrap(editor.game.entities["b"]).position, D3(0, -1.5, -5))
        editor.transformKey("\u{7f}", shift: false)
        near(try XCTUnwrap(editor.game.entities["b"]).position, D3(0, -1, -5))
        XCTAssertEqual(editor.transformKey("\r", shift: false), .confirm)
        XCTAssertNil(editor.transform)
        XCTAssertEqual(editor.history.undo.count, 1)
        XCTAssertTrue(editor.beginTransform(.rotate))
        editor.transformKey("y", shift: false)
        editor.transformKey("9", shift: false)
        editor.transformKey("0", shift: false)
        XCTAssertEqual(try XCTUnwrap(editor.game.entities["b"]).yaw, -.pi / 2, accuracy: 1e-5)
        XCTAssertEqual(editor.transformKey("\u{1b}", shift: false), .cancel)
        XCTAssertEqual(try XCTUnwrap(editor.game.entities["b"]).yaw, 0)
        XCTAssertEqual(editor.history.undo.count, 1)
    }

    @MainActor func testPointerDrivesMoveRotateAndScaleWithIncrements() throws {
        let editor = try stagedEditor()
        editor.game.camera = Camera(position: D3(0, 1, 5))
        let view = ViewRays(camera: editor.game.camera, size: V2(800, 600))
        let center = try XCTUnwrap(view.project(D3(0, 1, -5)))
        XCTAssertEqual(center.x, 400, accuracy: 0.01)
        editor.setSelection([.entity("b")])
        editor.snapping.increments = true
        XCTAssertTrue(editor.beginTransform(.move, constraint: .axis(0)))
        editor.drive(from: center, to: center + V2(37, 20), view: view)
        let moved = try XCTUnwrap(editor.game.entities["b"]).position
        XCTAssertEqual(moved.y, 1)
        XCTAssertEqual(moved.x.truncatingRemainder(dividingBy: 0.25), 0, accuracy: 1e-9)
        XCTAssertGreaterThan(moved.x, 0.5)
        editor.drive(from: center, to: center + V2(37, 20), view: view, invertIncrements: true)
        XCTAssertNotEqual(try XCTUnwrap(editor.game.entities["b"]).position.x.truncatingRemainder(dividingBy: 0.25), 0)
        editor.confirmTransform()
        editor.setSelection([.entity("a"), .entity("c")])
        XCTAssertTrue(editor.beginTransform(.rotate))
        // A clockwise quarter sweep on screen is a negative turn about the axis toward the viewer.
        editor.drive(from: center + V2(100, 0), to: center + V2(0, 100), view: view)
        guard case .rotate(let axis, let angle) = editor.transform?.delta else { return XCTFail() }
        XCTAssertEqual(axis.z, 1, accuracy: 1e-6)
        XCTAssertEqual(angle, -.pi / 2, accuracy: 1e-6)
        editor.cancelTransform()
        XCTAssertTrue(editor.beginTransform(.scale))
        editor.drive(from: center + V2(50, 0), to: center + V2(130, 0), view: view)
        guard case .scale(let factors) = editor.transform?.delta else { return XCTFail() }
        XCTAssertEqual(factors.x, 2.6, accuracy: 1e-9, "Increments round 2.6× to the 0.1 step")
        editor.cancelTransform()
    }

    func testViewRaysMapDragsOntoAxesAndPlanes() {
        let view = ViewRays(camera: Camera(position: D3(0, 0, 10)), size: V2(1000, 1000))
        let start = V2(500, 500)
        let free = view.offset(from: start, to: V2(600, 500), pivot: .zero, constraint: .free, frame: .identity)
        XCTAssertEqual(free.y, 0, accuracy: 1e-9)
        XCTAssertGreaterThan(free.x, 0)
        let axis = view.offset(from: start, to: V2(600, 450), pivot: .zero, constraint: .axis(1), frame: .identity)
        XCTAssertEqual(axis.x, 0)
        XCTAssertGreaterThan(axis.y, 0)
        let floor = ViewRays(camera: Camera(position: D3(0, 10, 10), pitch: -.pi / 4), size: V2(1000, 1000))
        let plane = floor.offset(from: start, to: V2(500, 400), pivot: .zero, constraint: .plane(1), frame: .identity)
        XCTAssertEqual(plane.y, 0, accuracy: 1e-9)
        XCTAssertLessThan(plane.z, 0)
        XCTAssertEqual(Constraint.plane(2).label, "XY")
    }

    @MainActor func testGroupUnparentAlignAndDistribute() throws {
        let editor = try stagedEditor()
        let world = try XCTUnwrap(editor.game.worldEntity("grandchild")).position
        editor.setSelection([.entity("b"), .entity("c")])
        editor.groupSelection()
        let group = try XCTUnwrap(editor.selection.entityID)
        XCTAssertEqual(editor.game.entities["b"]?.parent, group)
        XCTAssertEqual(editor.game.worldEntity("b")?.position, D3(0, 1, -5))
        XCTAssertEqual(editor.game.entities[group]?.position, D3(1, 1, -5))
        editor.undo()
        XCTAssertNil(editor.game.entities[group])
        XCTAssertNil(editor.game.entities["b"]?.parent)
        editor.setSelection([.entity("grandchild")])
        editor.unparentSelection()
        XCTAssertNil(editor.game.entities["grandchild"]?.parent)
        near(try XCTUnwrap(editor.game.entities["grandchild"]).position, world)
        editor.setSelection([.entity("a"), .entity("b"), .entity("c")], active: .entity("c"))
        editor.align(axis: 1, to: .high)
        editor.align(axis: 0, to: .active)
        XCTAssertEqual(Set(editor.selectedIDs.map { editor.game.entities[$0]!.position.x }), [2])
        editor.undo()
        try editor.game.upsert(Entity(id: "d", position: D3(9, 0, 0)))
        editor.setSelection([.entity("a"), .entity("b"), .entity("c"), .entity("d")])
        editor.distribute(axis: 0)
        XCTAssertEqual(["a", "b", "c", "d"].map { editor.game.entities[$0]!.position.x }, [-2, 1 + 2.0 / 3, 16.0 / 3, 9].map { $0 }, accuracy: 1e-9)
        editor.setSelection([.entity("a"), .entity("b")])
        editor.duplicateSelection()
        XCTAssertEqual(editor.selectedIDs, ["a 2", "b 2"])
        XCTAssertNotNil(editor.game.entities["a 2/child"])
    }
}

private func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}
#endif
