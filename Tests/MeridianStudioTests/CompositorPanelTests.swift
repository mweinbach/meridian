#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import Meridian
@testable import MeridianStudio

final class CompositorPanelTests: XCTestCase {
    @MainActor func testAddReorderDuplicateEditAndUndoRedo() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try editor.game.upsert(Entity(id: "hero", position: D3(0, 0, -4)))

        XCTAssertNil(editor.game.environment.grade)
        let i0 = CompositorOperations.addLayer(.exposure, scope: .scene, in: editor)
        XCTAssertEqual(i0, 0)
        let i1 = CompositorOperations.addLayer(.glare, scope: .scene, in: editor)
        XCTAssertEqual(i1, 1)
        XCTAssertEqual(editor.game.environment.grade?.layers.map(\.kind.tag), [.exposure, .glare])

        let moved = CompositorOperations.moveLayer(at: 1, by: -1, scope: .scene, in: editor)
        XCTAssertEqual(moved, 0)
        XCTAssertEqual(editor.game.environment.grade?.layers.map(\.kind.tag), [.glare, .exposure])

        let dup = CompositorOperations.duplicateLayer(at: 0, scope: .scene, in: editor)
        XCTAssertEqual(dup, 1)
        XCTAssertEqual(editor.game.environment.grade?.layers.count, 3)

        CompositorOperations.mutate(for: .scene, in: editor, label: "Set AgX") { $0.transform = .agx }
        XCTAssertEqual(editor.game.environment.grade?.transform, .agx)

        editor.undo()
        XCTAssertNil(editor.game.environment.grade?.transform)
        editor.undo()
        XCTAssertEqual(editor.game.environment.grade?.layers.count, 2)
        editor.redo()
        XCTAssertEqual(editor.game.environment.grade?.layers.count, 3)

        CompositorOperations.removeLayer(at: 0, scope: .scene, in: editor)
        XCTAssertEqual(editor.game.environment.grade?.layers.count, 2)

        // Shot scope override when a shot is active.
        var seq = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 0, 5))])
        seq.shots = [Shot(name: "wide", start: 0, end: 60)]
        try editor.game.setCutscene(seq, named: "main")
        editor.sequenceName = "main"
        editor.sequenceTick = 10
        XCTAssertEqual(editor.activeShot?.name, "wide")
        _ = CompositorOperations.addLayer(.lens, scope: .shot, in: editor)
        XCTAssertEqual(editor.activeShot?.grade?.layers.map(\.kind.tag), [.lens])
        XCTAssertEqual(editor.game.environment.grade?.layers.count, 2)
    }

    @MainActor func testPreviewAndPanelRender() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try editor.game.upsert(Entity(id: "hero", mesh: "sphere", position: D3(0, 0, -4), color: V3(0.8, 0.2, 0.2)))
        let stack = CompositeStack(transform: .agx, layers: [
            CompositeLayer(mask: CompositeMask(objects: ["hero"]), kind: .exposure(ExposureGrade(stops: 1.5))),
            CompositeLayer(kind: .lens(LensGrade(vignette: 0.4)))
        ])
        let scene = editor.game.scene(indirect: true, aspect: 16.0 / 9.0, forRender: true)
        let preview = try CompositorOperations.renderPreview(
            scene: scene, names: ["hero"], stack: stack, exposure: 0, assetRoot: editor.root, width: 128, height: 72
        )
        let split = preview.composite(mode: .split, split: 0.5)
        let side = preview.composite(mode: .sideBySide, split: 0.5)
        XCTAssertEqual(split.width, 128)
        XCTAssertEqual(split.height, 72)
        XCTAssertEqual(side.width, 258)
        XCTAssertEqual(side.height, 72)

        // Render CompositorPanel with SwiftUI ImageRenderer to verify view layout compiles and renders.
        CompositorOperations.setStack(stack, for: .scene, in: editor, label: "Set grade")
        let panel = CompositorPanel(editor: editor).frame(width: 295, height: 520).preferredColorScheme(.dark)
        let renderer = ImageRenderer(content: panel)
        renderer.scale = 1
        XCTAssertNotNil(renderer.cgImage)
    }
}
#endif
