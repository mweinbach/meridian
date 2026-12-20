#if os(macOS)
import AppKit
@testable import Meridian
import XCTest
@testable import MeridianStudio

final class SculptGradientMaskStudioTests: XCTestCase {
    @MainActor func testGradientMaskToolDragDrawApplyUndoAndSubtract() throws {
        let (editor, view) = try SculptModeTests.sculptEditor(levels: 1)
        let name = try XCTUnwrap(editor.sculptMode?.name)
        let start = try XCTUnwrap(editor.game.sculpt(name))

        // Shift+6 selects gradientMask tool (keyCode 22).
        XCTAssertTrue(editor.sculptKey(code: 22, keys: [.shift], repeating: false, view: view))
        XCTAssertEqual(editor.sculptMode?.tool, .gradientMask)

        let a = V2(350, 300), b = V2(450, 300)
        XCTAssertTrue(editor.sculptPointerDown(a, view: view, keys: []))
        XCTAssertTrue(editor.sculptPointerDragged(b, view: view))
        if case .gradientMask? = editor.sculptBench?.gesture {
            // Expected live gesture.
        } else {
            XCTFail("Expected .gradientMask gesture during drag, got \(String(describing: editor.sculptBench?.gesture))")
        }

        // Offscreen draw renders the gradient drag guide.
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 600,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let ctx = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let drew = editor.drawSculptMode(view: view, in: CGRect(x: 0, y: 0, width: 800, height: 600))
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        XCTAssertTrue(drew)
        let alphaBytes = rep.bitmapData!
        var nonZero = 0
        for i in stride(from: 3, to: rep.bytesPerRow * 600, by: 4) {
            if alphaBytes[i] > 0 { nonZero += 1 }
        }
        XCTAssertGreaterThan(nonZero, 20, "Gradient overlay should draw visible pixels")

        // Pointer up applies gradient mask: right side > left side.
        XCTAssertTrue(editor.sculptPointerUp(b, view: view))
        let after = try XCTUnwrap(editor.game.sculpt(name))
        let leftMask = (0..<after.vertexCount).filter { after.position($0).x < -0.35 }.map { after.mask($0) }
        let rightMask = (0..<after.vertexCount).filter { after.position($0).x > 0.35 }.map { after.mask($0) }
        XCTAssertFalse(leftMask.isEmpty || rightMask.isEmpty)
        let leftMean = leftMask.reduce(0, +) / Float(leftMask.count)
        let rightMean = rightMask.reduce(0, +) / Float(rightMask.count)
        XCTAssertGreaterThan(rightMean, leftMean + 0.5, "Gradient should rise from left (\(leftMean)) to right (\(rightMean))")

        // Undo and redo round-trip.
        editor.undo()
        XCTAssertEqual(editor.game.sculpt(name)?.key, start.key)
        editor.redo()
        XCTAssertEqual(editor.game.sculpt(name)?.key, after.key)

        // Command-drag subtracts from the existing mask.
        let sumBefore = after.masks.reduce(0, +)
        XCTAssertTrue(editor.sculptPointerDown(a, view: view, keys: [.command]))
        XCTAssertTrue(editor.sculptPointerDragged(b, view: view))
        XCTAssertTrue(editor.sculptPointerUp(b, view: view))
        let sumAfter = try XCTUnwrap(editor.game.sculpt(name)).masks.reduce(0, +)
        XCTAssertLessThan(sumAfter, sumBefore - 5, "Command-drag should subtract gradient mask")
    }

    @MainActor func testClothShortcutFlattenFacetsMaterialAndExtrudeAlongPathUI() async throws {
        let (editor, view) = try SculptModeTests.sculptEditor(levels: 1)
        let name = try XCTUnwrap(editor.sculptMode?.name)
        let start = try XCTUnwrap(editor.game.sculpt(name))

        // Shift+5 picks cloth brush (keyCode 23).
        XCTAssertTrue(editor.sculptKey(code: 23, keys: [.shift], repeating: false, view: view))
        XCTAssertEqual(editor.sculptMode?.tool, .brush(.cloth))
        SculptModeTests.draw(.init(tool: .brush(.cloth), samples: SculptModeTests.arc(from: V2(370, 300), to: V2(430, 300), bend: 0, count: 6)),
                             in: editor, view: view)
        XCTAssertNotEqual(editor.game.sculpt(name)?.key, start.key)
        editor.undo()
        XCTAssertEqual(editor.game.sculpt(name)?.key, start.key)

        // flattenFacets filter apply & undo.
        let filter = editor.sculptFilter(SculptFilterDraft(kind: .flattenFacets, strength: 1, count: 3))
        editor.endSculptPreview(apply: true, .filter(filter))
        XCTAssertNotEqual(editor.game.sculpt(name)?.key, start.key)
        editor.undo()
        XCTAssertEqual(editor.game.sculpt(name)?.key, start.key)
        editor.leaveSculptMode()

        // New PBR material fields + swatch render + undo/redo.
        let matName = try XCTUnwrap(editor.createMaterial(from: "steel"))
        editor.updateMaterial(matName, field: "anisotropy") {
            $0.anisotropy = 0.85
            $0.anisotropyRotation = 0.25
            $0.energyCompensation = true
        }
        XCTAssertEqual(editor.game.visualMaterials[matName]?.anisotropy, 0.85)
        let look = try XCTUnwrap(editor.game.visualMaterials[matName])
        let swatch = await MaterialStudio.render(look, albedo: nil, size: 32)
        XCTAssertNotNil(swatch)
        editor.undo()
        XCTAssertNil(editor.game.visualMaterials[matName]?.anisotropy)
        editor.redo()
        XCTAssertEqual(editor.game.visualMaterials[matName]?.energyCompensation, true)

        // addMeshExtrudeAlongPath without a curve shows a clear message; with a curve appends the modifier.
        let meshEd = try meshEditor()
        meshEd.enterMeshEdit()
        meshEd.setMeshElement(.face)
        XCTAssertTrue(meshEd.meshSelect(.faces(facing: V3(0, 1, 0))))
        meshEd.addMeshExtrudeAlongPath()
        XCTAssertNotNil(meshEd.message)
        meshEd.message = nil
        var curveRecipe = ShapeRecipe(kind: "curve")
        curveRecipe.curve = CurveShape(splines: [Spline(.poly, points: [SplinePoint(.zero), SplinePoint(V3(0, 1, 0))])],
                                       bevel: CurveBevel(radius: 0.01))
        try meshEd.game.modelShape(curveRecipe, as: "rail")
        meshEd.addMeshExtrudeAlongPath()
        XCTAssertNil(meshEd.message, meshEd.message ?? "")
        XCTAssertEqual(meshEd.meshSession?.edits.last?.kind, "extrudeAlongPath")
        // spin edit exposes Duplicate, Auto merge, Merge distance fields.
        let spinLabels = PolyEdit(kind: "spin").fields.map(\.id)
        XCTAssertTrue(spinLabels.contains("Duplicate"), "\(spinLabels)")
        XCTAssertTrue(spinLabels.contains("Auto merge"), "\(spinLabels)")
        XCTAssertTrue(spinLabels.contains("Merge distance · m"), "\(spinLabels)")
    }
}
#endif
