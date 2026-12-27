#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

/// The ragdoll panel's rules and edits, and the cost of the collider overlay.
final class RagdollEditorTests: XCTestCase {
    @MainActor private func courier() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models")
        try editor.game.register(SceneAsset(kind: "model", path: "Courier.gltf"), as: "courier", assetRoot: root)
        try editor.game.upsert(Entity(id: "hero", mesh: "courier", position: D3(0, 0, -4), animation: "Wave"))
        editor.game.camera = Camera(position: D3(0, 1, 0), yaw: 0, pitch: 0)
        editor.choose(.entity("hero"))
        return editor
    }

    @MainActor func testActiveBalanceGetUpAndStrikeAreUndoable() throws {
        let editor = try courier()
        let preset = try XCTUnwrap(RagdollAuthoring.humanoid(try XCTUnwrap(editor.entity), in: editor.game))
        editor.buildRagdoll("hero", preset)
        editor.setRagdollBalance("hero", enabled: true)
        XCTAssertEqual(editor.game.ragdolls["hero"]?.weight, 1)
        XCTAssertEqual(editor.game.ragdolls["hero"]?.balance?.recovery, .automatic)
        editor.directRagdoll("hero", down: true)
        XCTAssertEqual(editor.game.ragdolls["hero"]?.balance?.recovery, .stayDown)
        editor.directRagdoll("hero", down: false)
        XCTAssertEqual(editor.game.ragdolls["hero"]?.weight, 1)
        XCTAssertEqual(editor.game.ragdolls["hero"]?.balance?.recovery, .automatic)
        editor.pushRagdoll("hero", speed: 0.35)
        XCTAssertNotNil(editor.game.ragdolls["hero"]?.hit)
        editor.undo()
        XCTAssertNil(editor.game.ragdolls["hero"]?.hit)
        editor.undo()
        XCTAssertEqual(editor.game.ragdolls["hero"]?.balance?.recovery, .stayDown)
        editor.redo()
        XCTAssertEqual(editor.game.ragdolls["hero"]?.balance?.recovery, .automatic)
        XCTAssertNil(editor.message)
    }

    @MainActor func testRagdollJointsAreNotOfferedAsCouplingPartners() throws {
        let editor = try courier()
        try editor.game.upsert(Entity(id: "wheel", position: D3(3, 1, -4), body: Meridian.Body(kind: .dynamic, mass: 2)))
        try editor.game.setBodyJoint(editor.game.joint(.hinge, a: "wheel", anchor: D3(3, 1, -4)), named: "axle")
        let preset = try XCTUnwrap(RagdollAuthoring.humanoid(try XCTUnwrap(editor.entity), in: editor.game))
        editor.buildRagdoll("hero", preset)
        XCTAssertGreaterThan(editor.game.bodyJoints.count, 10, "the ragdoll's limbs are joints too")
        XCTAssertEqual(CouplingAuthoring.couplable(in: editor.game), ["axle"])
    }

    @MainActor func testRagdollBodiesFoldUnderTheirCharacterInTheOutliner() throws {
        let editor = try courier()
        try editor.game.upsert(Entity(id: "crate", position: D3(3, 1, -4)))
        let preset = try XCTUnwrap(RagdollAuthoring.humanoid(try XCTUnwrap(editor.entity), in: editor.game))
        editor.buildRagdoll("hero", preset)
        let bodies = try XCTUnwrap(editor.game.ragdolls["hero"]).bones.map(\.body)
        XCTAssertGreaterThan(bodies.count, 10)

        var rows = OutlineTree.rows(in: editor.game, collapsed: editor.collapsed)
        XCTAssertEqual(rows, [.init(id: "crate", depth: 0, branch: false), .init(id: "hero", depth: 0, branch: true)],
                       "a new ragdoll starts folded: its bodies are not sixteen loose rows")
        editor.choose(.entity(bodies[3]))
        rows = OutlineTree.rows(in: editor.game, collapsed: editor.collapsed)
        XCTAssertEqual(rows.filter { $0.depth == 1 }.map(\.id), bodies.sorted(), "picking a body opens its character")
        XCTAssertEqual(rows.count, bodies.count + 2)
        XCTAssertEqual(OutlineTree.rows(in: editor.game, collapsed: [], query: "crate").map(\.id), ["crate"])

        editor.removeRagdoll("hero")
        XCTAssertEqual(OutlineTree.rows(in: editor.game, collapsed: editor.collapsed).map(\.id), ["crate", "hero"])
    }

    @MainActor func testTheHumanoidPresetBuildsBlendsAndComesApartAsUndoSteps() throws {
        let editor = try courier()
        let hero = try XCTUnwrap(editor.entity)
        XCTAssertNil(RagdollAuthoring.refusal(hero, in: editor.game))
        let preset = try XCTUnwrap(RagdollAuthoring.humanoid(hero, in: editor.game), "the Courier has a person's joint names")
        let steps = editor.history.undo.count
        editor.buildRagdoll("hero", preset)
        let ragdoll = try XCTUnwrap(editor.game.ragdolls["hero"])
        XCTAssertEqual(ragdoll.bones.count, preset.bones.count)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertTrue(editor.physicsTools.showColliders, "building shows the bodies")
        XCTAssertEqual(ColliderOverlay.bodies(editor), ["hero"] + ragdoll.bones.map(\.body))
        let lines = ColliderOverlay.lines(editor, view: ViewRays(camera: editor.game.camera, size: V2(1200, 800)))
        XCTAssertGreaterThan(lines.values.reduce(0) { $0 + $1.count }, ragdoll.bones.count * 12, "every bone body is drawn")

        editor.changeRagdoll("hero") { $0.weight = 1 }
        XCTAssertEqual(editor.game.ragdolls["hero"]?.weight, 1, "knock down")
        editor.changeRagdoll("hero") { $0.drive.frequency = 8 }
        editor.changeRagdoll("hero") { $0.bones[1].mode = .limp }
        XCTAssertEqual(editor.game.ragdollState("hero")?.bones[1].mode, .limp)
        editor.changeRagdoll("hero") { $0.weight = 0 }
        XCTAssertEqual(editor.game.ragdolls["hero"]?.weight, 0, "get up")
        XCTAssertNil(editor.message)

        editor.removeRagdoll("hero")
        XCTAssertNil(editor.game.ragdolls["hero"])
        XCTAssertFalse(editor.game.entities.keys.contains { $0.hasPrefix("hero.") }, "its bodies leave with it")
        editor.undo()
        XCTAssertEqual(editor.game.ragdolls["hero"]?.bones.count, preset.bones.count)
    }

    @MainActor func testChosenBonesBuildAndRefusalsAreWorded() throws {
        let editor = try courier()
        let hero = try XCTUnwrap(editor.entity)
        let suggested = RagdollAuthoring.suggestedBones(hero, in: editor.game)
        XCTAssertFalse(suggested.isEmpty)
        XCTAssertLessThanOrEqual(suggested.count, RagdollAuthoring.suggestedLimit)
        let joints = try editor.game.joints(of: "hero")
        XCTAssertNil(joints.first { $0.name == suggested[0] }?.parent, "the first suggestion is the root")
        let parents = Set(joints.compactMap(\.parent))
        XCTAssertTrue(suggested.allSatisfy(parents.contains), "leaf bones are left out")

        let few = Array(suggested.prefix(4))
        editor.buildRagdoll("hero", RagdollAuthoring.custom(few.reversed(), in: hero, game: editor.game))
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.game.ragdolls["hero"]?.bones.map(\.joint), few, "bones are put in skeleton order")

        try editor.game.upsert(Entity(id: "box", position: D3(3, 0, -4), body: Meridian.Body()))
        XCTAssertNotNil(RagdollAuthoring.refusal(try XCTUnwrap(editor.game.entities["box"]), in: editor.game))
        var child = hero
        child.parent = "box"
        XCTAssertEqual(RagdollAuthoring.refusal(child, in: editor.game),
                       "A ragdoll's object stands at the top of the scene. Remove its parent first.")
    }

    /// Both ways of building give a limb a capsule and leave the rest boxes,
    /// and the overlay draws a capsule's rings and caps, not a box's twelve edges.
    @MainActor func testBothBuildersGiveLimbsCapsulesAndTheOverlayDrawsThem() throws {
        let editor = try courier()
        let hero = try XCTUnwrap(editor.entity)
        func shape(_ joint: String) -> Meridian.Body.Shape? { editor.game.entities["hero." + joint]?.body?.shape }
        editor.buildRagdoll("hero", try XCTUnwrap(RagdollAuthoring.humanoid(hero, in: editor.game)))
        for limb in ["LeftArm", "RightForeArm", "LeftUpLeg", "RightLeg"] { XCTAssertEqual(shape("mixamorig:" + limb), .capsule, limb) }
        XCTAssertNil(shape("mixamorig:Hips"))
        XCTAssertNil(shape("mixamorig:LeftHand"))
        let view = ViewRays(camera: editor.game.camera, size: V2(1200, 800))
        editor.choose(.entity("hero.mixamorig:LeftUpLeg"))
        let capsule = ColliderOverlay.lines(editor, view: view).values.reduce(0) { $0 + $1.count }
        editor.choose(.entity("hero.mixamorig:Hips"))
        let box = ColliderOverlay.lines(editor, view: view).values.reduce(0) { $0 + $1.count }
        XCTAssertEqual(box, 12)
        XCTAssertGreaterThan(capsule, 40, "rings, side lines and caps")

        editor.choose(.entity("hero"))
        let leg = ["mixamorig:Hips", "mixamorig:LeftUpLeg", "mixamorig:LeftLeg", "mixamorig:LeftFoot"]
        editor.buildRagdoll("hero", RagdollAuthoring.custom(leg, in: hero, game: editor.game))
        XCTAssertNil(editor.message)
        XCTAssertEqual(leg.map(shape), [nil, .capsule, .capsule, nil], "a thigh and a shin run to one chosen bone; a pelvis and a foot do not")
        XCTAssertTrue(RagdollAuthoring.custom(leg, in: hero, game: editor.game).bones.allSatisfy { $0.shape == nil },
                      "the panel names no shape and leaves each bone to its fit")
    }

    /// A kinematic floor of 100,000 triangles under the overlay: the wire is
    /// thinned to the body budget once, and each frame projects at most the frame budget.
    @MainActor func testADenseMeshColliderOverlayStaysWithinBudget() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try editor.game.modelShape(ShapeRecipe(kind: "plane", radius: 3, height: 6, segments: 224), as: "floor")
        try editor.game.upsert(Entity(id: "floor", mesh: "floor", position: D3(0, 0, -6),
                                      body: Meridian.Body(kind: .kinematic, shape: .mesh)))
        for i in 0..<40 {
            try editor.game.upsert(Entity(id: "crate \(i)", position: D3(Double(i % 8) - 4, 1 + Double(i / 8), -6),
                                          scale: V3(0.4, 0.4, 0.4), body: Meridian.Body(shape: .capsule)))
        }
        editor.setSelection(Set(editor.game.entities.keys.map(Selection.entity)))
        editor.physicsTools.showColliders = true
        let view = ViewRays(camera: Camera(position: D3(0, 4, 2), yaw: 0, pitch: -0.6), size: V2(1600, 1000))
        let report = try XCTUnwrap(editor.game.colliderReport("floor"))
        XCTAssertGreaterThan(report.triangles ?? 0, 100_000)

        func milliseconds(_ body: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }
        var drawn = 0
        let first = milliseconds { drawn = ColliderOverlay.lines(editor, view: view).values.reduce(0) { $0 + $1.count } }
        let wire = try XCTUnwrap(editor.physicsTools.memory.wires.wire(for: try XCTUnwrap(editor.game.worldEntity("floor")),
                                                                       in: editor.game, budget: ColliderOverlay.bodyBudget))
        XCTAssertLessThanOrEqual(wire.edges.count, ColliderOverlay.bodyBudget, "a dense mesh is thinned to the budget")
        XCTAssertGreaterThan(wire.edges.count, ColliderOverlay.bodyBudget * 9 / 10, "and uses most of it")
        XCTAssertGreaterThan(wire.omitted, 100_000)
        XCTAssertLessThanOrEqual(drawn, ColliderOverlay.frameBudget)
        let builds = editor.physicsTools.memory.wires.builds
        var frame = 0.0
        for _ in 0..<5 { frame += milliseconds { _ = ColliderOverlay.lines(editor, view: view) } }
        XCTAssertEqual(editor.physicsTools.memory.wires.builds, builds, "later frames reuse every wire")
        print(String(format: "COLLIDER OVERLAY  first frame %.2f ms, later frames %.2f ms, %d segments", first, frame / 5, drawn))
        // Loose enough for a debug build on a busy machine; the printed times are the measurement.
        XCTAssertLessThan(frame / 5, 250)
    }
}
#endif
