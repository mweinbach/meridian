#if os(macOS)
import AppKit
import Meridian
import XCTest
@testable import MeridianStudio

final class CompositeFootagePreviewTests: XCTestCase {
    @MainActor func testFrameOverrideMatchesEditExportAndGraphHistory() throws {
        let editor = try ShotFixture.editor()
        editor.newEdit()
        editor.openGrade(.master)
        let box = [V2(0.125, 0.25), V2(0.375, 0.25), V2(0.375, 0.75), V2(0.125, 0.75)]
        let shape = CompositeRoto(keys: [.init(frame: 0, points: box),
                                        .init(frame: 8, points: box.map { $0 + V2(0.5, 0) }, feather: 0.125)])
        let graph = CompositeGraph(nodes: [.init(id: "matte", kind: .roto, roto: shape)], output: "matte")
        CompositorOperations.setGraph(graph, scope: .master, in: editor, label: "Add animated matte")
        let edit = try XCTUnwrap(editor.openEdit)
        XCTAssertEqual(edit.grade?.graph, graph)
        editor.undo()
        XCTAssertNil(editor.openEdit?.grade?.graph)
        editor.redo()
        XCTAssertEqual(editor.openEdit?.grade?.graph, graph)

        let settings = try RenderSettings(width: 32, height: 18)
        let renderer = try FrameRenderer.portable(.software, samples: 1, bounces: 1)
        func bytes(_ image: CGImage) throws -> Data {
            try XCTUnwrap(image.dataProvider?.data) as Data
        }
        var pictures = [Data]()
        for frame in [0, 4, 8] {
            let preview = try CompositorOperations.renderEditPreview(
                editor.game, edit: edit, tick: 0, clip: nil, exposure: 0, assetRoot: editor.root,
                width: 32, height: 18, frameIndex: frame
            )
            let player = try EditPlayer(editor.game, edit: edit)
            let output = try player.picture(renderer, settings: settings, display: true, frameIndex: frame,
                                            assetRoot: editor.root)
            let rgb = DisplayTransform.filmic.rgb8(output, settings: settings)
            let expected = CompositorOperations.cgImage(rgb: rgb, width: 32, height: 18)
            XCTAssertEqual(try bytes(preview.after), try bytes(expected))
            pictures.append(try bytes(preview.after))
        }
        XCTAssertEqual(Set(pictures).count, 3)
    }
}
#endif
