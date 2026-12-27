#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

/// The inspector's collider section and the viewport's collider overlay.
final class ColliderEditorTests: XCTestCase {
    @MainActor private func stage(_ recipe: ShapeRecipe? = nil, kind: Meridian.Body.Kind = .dynamic) throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        var mesh = "cube"
        if let recipe {
            try editor.game.modelShape(recipe, as: "part")
            mesh = "part"
        }
        try editor.game.upsert(Entity(id: "log", mesh: mesh, position: D3(0, 2, -6), scale: V3(1.6, 0.6, 0.6),
                                      body: Meridian.Body(kind: kind)))
        editor.game.camera = Camera(position: D3(0, 2, 0), yaw: 0, pitch: 0)
        editor.choose(.entity("log"))
        return editor
    }

    @MainActor func testChangingTheShapeKeepsOnlyTheSettingsItTakesAsOneUndoStep() throws {
        let editor = try stage()
        let steps = editor.history.undo.count
        XCTAssertNil(editor.setCollider(.capsule))
        XCTAssertNil(editor.setColliderSetting { $0.axis = .x })
        XCTAssertEqual(editor.entity?.body?.shape, .capsule)
        XCTAssertEqual(editor.entity?.body?.collider?.axis, .x)
        XCTAssertEqual(editor.history.undo.count, steps + 2)

        XCTAssertNil(editor.setColliderSetting { $0.axis = .y }, "the default axis")
        XCTAssertNil(editor.entity?.body?.collider, "a default is stored as absent")
        XCTAssertNil(editor.setColliderSetting { $0.axis = .z })
        XCTAssertNil(editor.setCollider(.hull))
        XCTAssertEqual(editor.entity?.body?.shape, .hull)
        XCTAssertNil(editor.entity?.body?.collider, "a hull takes no axis")
        XCTAssertNil(editor.setColliderSetting { $0.vertices = 8 })
        XCTAssertEqual(editor.entity?.body?.collider?.vertices, 8)

        editor.undo()
        editor.undo()
        XCTAssertEqual(editor.entity?.body?.shape, .capsule)
        XCTAssertEqual(editor.entity?.body?.collider?.axis, .z, "undo brings back the axis the hull dropped")
    }

    @MainActor func testARefusedShapeChangesNothingAndSaysWhyInPlainWords() throws {
        let editor = try stage()
        let steps = editor.history.undo.count, before = editor.entity
        let reason = try XCTUnwrap(editor.setCollider(.mesh))
        XCTAssertTrue(reason.contains("only a kinematic body"), reason)
        XCTAssertEqual(editor.entity, before)
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertNil(editor.message, "a refusal is shown beside the control, not as an alert")

        editor.setBodyKind(.kinematic)
        XCTAssertNil(editor.setCollider(.mesh))
        XCTAssertNil(editor.setColliderSetting { $0.twoSided = true })
        XCTAssertEqual(editor.entity?.body?.collider?.twoSided, true)

        let flat = try stage(ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4))
        let hull = try XCTUnwrap(flat.setCollider(.hull))
        XCTAssertTrue(hull.contains("encloses no volume"), hull)
        XCTAssertEqual(flat.entity?.body?.shape, nil)
    }

    @MainActor func testTheReportSaysWhatTheEngineKeptOfTheMesh() throws {
        let editor = try stage(ShapeRecipe(kind: "torus", radius: 1, thickness: 0.25, segments: 8))
        XCTAssertNil(editor.setCollider(.hull))
        let item = try XCTUnwrap(editor.entity)
        let hull = ColliderRules.summary(item, in: editor.game)
        XCTAssertTrue(hull[0].hasPrefix("Volume"), hull.joined(separator: "\n"))
        XCTAssertTrue(hull[0].contains("corners kept"))
        XCTAssertTrue(hull.contains { $0.contains("more space than the mesh") }, "a hull fills the ring's hole")

        XCTAssertNil(editor.setCollider(.decomposed))
        XCTAssertNil(editor.setColliderSetting { $0.parts = 4 })
        let pieces = ColliderRules.summary(try XCTUnwrap(editor.entity), in: editor.game)
        XCTAssertTrue(pieces[0].contains("4 convex pieces"), pieces.joined(separator: "\n"))

        let capsule = try stage()
        capsule.setCollider(.capsule)
        capsule.setColliderSetting { $0.axis = .x }
        let lines = ColliderRules.summary(try XCTUnwrap(capsule.entity), in: capsule.game)
        let r = 0.3, half = 0.8 - r
        XCTAssertEqual(lines, ["Volume \(String(format: "%.3g m³", Double.pi * r * r * (2 * half + 4.0 / 3 * r)))"])
    }

    @MainActor func testConcaveFitPreviewRefusalAndUndo() throws {
        let editor = try stage(ShapeRecipe(kind: "torus", radius: 1, thickness: 0.25, segments: 8))
        XCTAssertNil(editor.setCollider(.concave))
        XCTAssertNil(editor.setColliderSetting { $0.quality = .fine })
        let item = try XCTUnwrap(editor.entity)
        let report = try XCTUnwrap(editor.game.colliderReport(item.id))
        let wire = try XCTUnwrap(ColliderWire.build(try XCTUnwrap(editor.game.worldEntity(item.id)), in: editor.game, budget: 4096))
        XCTAssertEqual(wire.shape, .concave)
        XCTAssertEqual(Set(wire.edges.map(\.piece)).count, report.parts?.count)
        XCTAssertTrue(ColliderRules.summary(item, in: editor.game).contains { $0.contains("mm") })
        let steps = editor.history.undo.count
        XCTAssertNotNil(editor.setColliderSetting { $0.parts = 1 })
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertEqual(editor.entity, item)
        XCTAssertNil(editor.setCollider(.box))
        XCTAssertNil(editor.entity?.body?.collider)
        editor.undo()
        XCTAssertEqual(editor.entity, item)
        XCTAssertEqual(editor.game.colliderReport(item.id), report)
        editor.redo()
        XCTAssertNil(editor.entity?.body?.collider)
    }

    @MainActor func testWireframesFollowTheRealShape() throws {
        let editor = try stage()
        let game = editor.game
        func wire(_ shape: Meridian.Body.Shape, _ settings: ColliderSettings? = nil) throws -> ColliderWire {
            var item = try XCTUnwrap(game.entities["log"])
            item.body?.shape = shape
            item.body?.collider = settings
            try game.upsert(item)
            return try XCTUnwrap(ColliderWire.build(try XCTUnwrap(game.worldEntity("log")), in: game, budget: 4096))
        }
        XCTAssertEqual(try wire(.box).edges.count, 12)
        let capsule = try wire(.capsule, ColliderSettings(axis: .x))
        let reach = capsule.edges.map { max(abs($0.a.x), abs($0.b.x)) }.max() ?? 0
        XCTAssertEqual(reach, 0.8, accuracy: 1e-6, "the caps end at the scale along the axis")
        let radius = capsule.edges.map { ($0.a.y * $0.a.y + $0.a.z * $0.a.z).squareRoot() }.max() ?? 0
        XCTAssertEqual(radius, 0.3, accuracy: 1e-6)
        let hull = try wire(.hull)
        XCTAssertEqual(hull.edges.count, 12, "a cube's hull merges each face into one quad")
        XCTAssertEqual(Set(hull.edges.map(\.piece)), [0])

        try game.modelShape(ShapeRecipe(kind: "torus", radius: 1, thickness: 0.25, segments: 8), as: "ring")
        var ring = try XCTUnwrap(game.entities["log"])
        ring.mesh = "ring"
        ring.scale = V3(1, 1, 1)
        try game.upsert(ring)
        let parts = try wire(.decomposed, ColliderSettings(parts: 8))
        let report = try XCTUnwrap(game.colliderReport("log"))
        XCTAssertEqual(Set(parts.edges.map(\.piece)).count, report.parts?.count, "every piece is drawn, each with its own tint")
    }

    @MainActor func testTheOverlayFollowsTheBodyWhilePlaying() throws {
        let editor = try stage()
        editor.setCollider(.cylinder)
        editor.physicsTools.showColliders = true
        let view = ViewRays(camera: editor.game.camera, size: V2(1200, 800))
        func lowest() -> CGFloat {
            ColliderOverlay.lines(editor, view: view).values.flatMap { $0 }.map { max($0.0.y, $0.1.y) }.max() ?? 0
        }
        let before = lowest()
        XCTAssertGreaterThan(before, 0)
        editor.mode = .fly
        editor.togglePlay()
        XCTAssertTrue(editor.playing)
        editor.game.step(ticks: 20)
        XCTAssertGreaterThan(lowest(), before + 5, "the falling body's outline moves down the screen")
        editor.togglePlay()
        XCTAssertEqual(lowest(), before, accuracy: 0.001)
        XCTAssertTrue(editor.physicsTools.memory.wires.builds <= 1, "a moving body reuses its wire")
    }
}
#endif
