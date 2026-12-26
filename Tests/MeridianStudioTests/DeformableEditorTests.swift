#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

/// The inspector's cloth, rope and soft body section: making one, its
/// settings, refusals in plain words, the report, and mesh edits under it.
final class DeformableEditorTests: XCTestCase {
    /// A 2 m sheet of 441 points at 1.5 m, selected, seen from above and in front.
    @MainActor static func stage(segments: Int = 20) throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try editor.game.modelShape(ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: segments), as: "sheet")
        try editor.game.upsert(Entity(id: "cover", mesh: "sheet", position: D3(0, 1.5, 0)))
        editor.game.camera = Camera(position: D3(0, 5, 3), yaw: 0, pitch: -0.9)
        editor.choose(.entity("cover"))
        return editor
    }

    @MainActor func testMakingClothOrASoftBodyIsOneUndoStepAndARefusalChangesNothing() throws {
        let editor = try Self.stage()
        let steps = editor.history.undo.count
        XCTAssertTrue(DeformablePanel.shows(try XCTUnwrap(editor.entity), in: editor.game))
        XCTAssertNil(editor.setDeformableKind(.cloth))
        XCTAssertEqual(editor.entity?.deformable, Deformable(kind: .cloth), "a new cloth stores no settings")
        XCTAssertEqual(editor.history.undo.count, steps + 1)

        let reason = try XCTUnwrap(editor.setDeformableKind(.soft))
        XCTAssertTrue(reason.contains("closed mesh"), reason)
        XCTAssertEqual(editor.entity?.deformable?.kind, .cloth, "the refused change left the cloth")
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertNil(editor.message, "a refusal is shown beside the control, not as an alert")

        try editor.game.upsert(Entity(id: "crate", position: D3(3, 1, 0), body: Meridian.Body(kind: .dynamic)))
        editor.choose(.entity("crate"))
        let body = try XCTUnwrap(editor.setDeformableKind(.soft))
        XCTAssertTrue(body.contains("cannot also have a body"), body)
        XCTAssertNil(editor.entity?.deformable)

        editor.choose(.entity("cover"))
        XCTAssertNil(editor.setDeformableKind(nil))
        XCTAssertNil(editor.entity?.deformable)
        editor.undo()
        XCTAssertEqual(editor.entity?.deformable?.kind, .cloth)
    }

    @MainActor func testEachKindShowsOnlyItsOwnSettingsWithUnitsAndDefaults() throws {
        let cloth = DeformableRules.fields(.cloth).map(\.label)
        XCTAssertEqual(cloth.first, "Density · kg/m²")
        XCTAssertFalse(cloth.contains("Volume held · ×"), "volume is a soft body's")
        XCTAssertFalse(cloth.contains("Firmness"))
        let soft = DeformableRules.fields(.soft).map(\.label)
        XCTAssertTrue(soft.contains("Firmness") && soft.contains("Volume held · ×") && soft.contains("Volume give · m³/Pa"))
        XCTAssertEqual(DeformableRules.fields(.rope).map(\.label)[1], "Radius · m")

        // The defaults shown are the engine's: a cloth left alone reports what they give.
        let editor = try Self.stage()
        editor.setDeformableKind(.cloth)
        let fields = Dictionary(uniqueKeysWithValues: DeformableRules.fields(.cloth).map { ($0.key, $0) })
        let density = try XCTUnwrap(fields["density"])
        let mass = try XCTUnwrap(editor.game.deformableReport("cover")).mass
        XCTAssertEqual(mass, density.defaults(.cloth) * 4, accuracy: 1e-9, "0.3 kg/m² over 4 m²")
        XCTAssertEqual(try XCTUnwrap(editor.game.deformableReport("cover")).substeps,
                       Int(try XCTUnwrap(fields["substeps"]).defaults(.cloth)))
    }

    @MainActor func testSettingsAreStoredOnlyWhenTheyDifferAndADragIsOneStep() throws {
        let editor = try Self.stage()
        editor.setDeformableKind(.cloth)
        let fields = Dictionary(uniqueKeysWithValues: DeformableRules.fields(.cloth).map { ($0.key, $0) })
        let thickness = try XCTUnwrap(fields["thickness"]), density = try XCTUnwrap(fields["density"])
        let steps = editor.history.undo.count
        XCTAssertNil(editor.setDeformableField(thickness, 0.02))
        XCTAssertNil(editor.setDeformableField(thickness, 0.03))
        XCTAssertEqual(editor.entity?.deformable?.thickness, 0.03)
        XCTAssertEqual(editor.history.undo.count, steps + 1, "quick changes of one field merge into one step")

        XCTAssertNil(editor.setDeformableField(density, 0.3))
        XCTAssertNil(editor.entity?.deformable?.density, "the default is stored as absent")
        XCTAssertNil(editor.setDeformableField(thickness, nil))
        XCTAssertNil(editor.entity?.deformable?.thickness)

        let reason = try XCTUnwrap(editor.setDeformableField(thickness, 50))
        XCTAssertEqual(reason, "Thickness takes 0.0001 to 10.")
        let substeps = try XCTUnwrap(fields["substeps"])
        XCTAssertEqual(editor.setDeformableField(substeps, 2.5), "Substeps is a whole number from 1 to 64.")
        XCTAssertNil(editor.setDeformableField(substeps, 4))
        XCTAssertEqual(editor.entity?.deformable?.substeps, 4)

        XCTAssertNil(editor.setDeformableSwitch { $0.selfCollision = true })
        XCTAssertEqual(editor.entity?.deformable?.selfCollision, true)
        XCTAssertNil(editor.setDeformableSwitch { $0.collisions = true })
        XCTAssertNil(editor.entity?.deformable?.collisions, "on is the default")
    }

    @MainActor func testDenseConversionSetsAnEditableParticleBudgetAndUndoesAsOneEdit() throws {
        let editor = try Self.stage(segments: 141)
        XCTAssertNil(editor.setDeformableKind(.cloth))
        XCTAssertEqual(editor.entity?.deformable?.particleBudget, 20_164)
        let field = DeformableRules.particleBudget
        XCTAssertNotNil(editor.setDeformableField(field, 20_163))
        XCTAssertNotNil(editor.setDeformableField(field, 21_000.5))
        XCTAssertNil(editor.setDeformableField(field, 25_000))
        XCTAssertEqual(editor.entity?.deformable?.particleBudget, 25_000)
        editor.undo()
        XCTAssertEqual(editor.entity?.deformable?.particleBudget, 20_164)
        editor.undo()
        XCTAssertNil(editor.entity?.deformable)
    }

    @MainActor func testTheReportCountsParticlesConstraintsAndPins() throws {
        let editor = try Self.stage()
        editor.setDeformableKind(.cloth)
        let lines = DeformableRules.summary("cover", in: editor.game)
        let layout = try XCTUnwrap(editor.game.deformableLayout("cover"))
        XCTAssertEqual(layout.links, 20 * 21 * 2 + 400, "edges of a 20 by 20 grid of split squares")
        XCTAssertEqual(lines[0], "441 particles · \(layout.constraints.formatted()) constraints")
        XCTAssertTrue(lines[1].hasPrefix("0 pinned"), lines[1])
        XCTAssertTrue(lines.contains { $0.hasPrefix("Area 4 m²") }, lines.joined(separator: "\n"))
        XCTAssertEqual(lines.last, "Still")
    }

    @MainActor func testAMeshEditTheClothCannotFollowIsRefusedInPlainWords() throws {
        let editor = try Self.stage()
        editor.setDeformableKind(.cloth)
        editor.togglePinMode()
        editor.pickParticles([440], mode: .replace)
        XCTAssertNil(editor.pinPicked())
        let steps = editor.history.undo.count
        editor.edit { try $0.modelShape(ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4), as: "sheet") }
        let message = try XCTUnwrap(editor.message)
        XCTAssertEqual(message, "cover is a cloth made from this mesh, and the change would leave a mesh it cannot be made from "
                       + "or take away a point one of its pins holds. Nothing was changed.")
        XCTAssertEqual(editor.game.shapes["sheet"]?.segments, 20)
        XCTAssertEqual(editor.history.undo.count, steps)
    }

    /// The section, for each kind, lays out in the 295-point inspector with
    /// every field inside its edge.
    @MainActor func testTheSectionFitsTheInspector() throws {
        let editor = try Self.stage()
        try editor.game.modelShape(ShapeRecipe(kind: "sphere", radius: 0.5, segments: 8), as: "ball")
        try editor.game.upsert(Entity(id: "jelly", mesh: "ball", position: D3(2, 1, 0)))
        editor.setDeformableKind(.cloth)
        editor.togglePinMode()
        editor.pickParticles([0, 1], mode: .replace)
        editor.pinPicked()
        editor.addRope()
        for id in ["cover", "Rope"] {
            editor.choose(.entity(id))
            if id == "Rope" { editor.togglePinMode() }
            try fits(DeformablePanel(editor: editor, item: try XCTUnwrap(editor.entity)))
        }
        editor.choose(.entity("jelly"))
        editor.setDeformableKind(.soft)
        XCTAssertEqual(editor.entity?.deformable?.kind, .soft)
        try fits(DeformablePanel(editor: editor, item: try XCTUnwrap(editor.entity)))
    }

    @MainActor private func fits(_ panel: some View, file: StaticString = #filePath, line: UInt = #line) throws {
        let view = NSHostingView(rootView: VStack(alignment: .leading, spacing: 0) { panel }.font(.system(size: 12))
            .frame(width: 295).fixedSize(horizontal: false, vertical: true))
        let size = view.fittingSize
        XCTAssertGreaterThan(size.height, 200, file: file, line: line)
        view.frame.size = size
        view.layoutSubtreeIfNeeded()
        func walk(_ parent: NSView) {
            for child in parent.subviews {
                if let field = child as? NSTextField, field.isEditable {
                    let bounds = field.convert(field.bounds, to: view)
                    XCTAssertGreaterThanOrEqual(bounds.minX, 0, file: file, line: line)
                    XCTAssertLessThanOrEqual(bounds.maxX, 295, file: file, line: line)
                    XCTAssertGreaterThan(bounds.width, 20, file: file, line: line)
                }
                walk(child)
            }
        }
        walk(view)
    }
}
#endif
