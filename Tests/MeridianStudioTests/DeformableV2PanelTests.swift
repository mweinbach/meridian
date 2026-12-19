#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

final class DeformableV2PanelTests: XCTestCase {
    @MainActor func testEditingV2FieldsAndUndoRedoAndKindSwitch() async throws {
        let editor = try DeformableEditorTests.stage(segments: 8)
        try editor.game.modelShape(ShapeRecipe(kind: "sphere", radius: 0.5, segments: 8), as: "ball")
        try editor.game.upsert(Entity(id: "jelly", mesh: "ball", position: D3(2, 1, 0)))

        // Cloth: collideOthers, plasticity, tearStrain.
        XCTAssertNil(editor.setDeformableKind(.cloth))
        XCTAssertNil(editor.setDeformableSwitch { $0.collideOthers = true })
        XCTAssertEqual(editor.entity?.deformable?.collideOthers, true)
        editor.undo()
        XCTAssertNil(editor.entity?.deformable?.collideOthers)
        editor.redo()
        XCTAssertEqual(editor.entity?.deformable?.collideOthers, true)
        XCTAssertNil(editor.setDeformableSwitch { $0.collideOthers = false })
        XCTAssertNil(editor.entity?.deformable?.collideOthers, "false is stored as absent")

        XCTAssertNil(editor.setDeformableField(DeformableRules.plasticYield, 0.05))
        XCTAssertEqual(editor.entity?.deformable?.plasticYield, 0.05, "default enable stays stored")
        XCTAssertNil(editor.setDeformableField(DeformableRules.plasticYield, 0.0))
        XCTAssertEqual(editor.entity?.deformable?.plasticYield, 0.0, "explicit 0 yield is preserved")
        XCTAssertNil(editor.setDeformableField(DeformableRules.plasticRate, 0.4))
        XCTAssertEqual(editor.entity?.deformable?.plasticRate, 0.4)
        XCTAssertNil(editor.setDeformableField(DeformableRules.plasticRate, 0.25))
        XCTAssertNil(editor.entity?.deformable?.plasticRate, "default rate stored as absent")
        XCTAssertNil(editor.setDeformableField(DeformableRules.tearStrain, 0.35))
        XCTAssertEqual(editor.entity?.deformable?.tearStrain, 0.35)
        XCTAssertNotNil(editor.setDeformableField(DeformableRules.tearStrain, 0.001))
        editor.undo()
        XCTAssertNil(editor.entity?.deformable?.tearStrain)

        // Soft body: compliance & damping fields, plus kind switch clearing soft-only fields.
        editor.choose(.entity("jelly"))
        XCTAssertNil(editor.setDeformableKind(.soft))
        XCTAssertNil(editor.setDeformableField(DeformableRules.shapeCompliance, 1e-4))
        XCTAssertEqual(editor.entity?.deformable?.shapeCompliance, 1e-4)
        XCTAssertNil(editor.setDeformableField(DeformableRules.wobbleDamping, 1.0))
        XCTAssertNil(editor.setDeformableField(DeformableRules.rollResistance, 0.02))
        XCTAssertNil(editor.setDeformableField(DeformableRules.slideGrip, 0.03))
        XCTAssertNotNil(editor.setDeformableField(DeformableRules.wobbleDamping, 150))
        XCTAssertNil(editor.setDeformableKind(.cloth))
        XCTAssertNil(editor.entity?.deformable?.shapeCompliance)
        XCTAssertNil(editor.entity?.deformable?.wobbleDamping)
        XCTAssertNil(editor.entity?.deformable?.rollResistance)
        XCTAssertNil(editor.entity?.deformable?.slideGrip)
        editor.undo()
        XCTAssertEqual(editor.entity?.deformable?.kind, .soft)
        XCTAssertEqual(editor.entity?.deformable?.shapeCompliance, 1e-4)

        // Layout fits inside 295 pt inspector with v2 fields active.
        let panel = DeformablePanel(editor: editor, item: try XCTUnwrap(editor.entity))
        let view = NSHostingView(rootView: VStack(alignment: .leading, spacing: 0) { panel }.font(.system(size: 12))
            .frame(width: 295).fixedSize(horizontal: false, vertical: true))
        let size = view.fittingSize
        view.frame.size = size
        view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(size.height, 200)
        func check(_ parent: NSView) {
            for child in parent.subviews {
                if let field = child as? NSTextField, field.isEditable {
                    let rect = field.convert(field.bounds, to: view)
                    XCTAssertGreaterThanOrEqual(rect.minX, 0)
                    XCTAssertLessThanOrEqual(rect.maxX, 295)
                    XCTAssertGreaterThan(rect.width, 20)
                }
                check(child)
            }
        }
        check(view)
    }
}
#endif
