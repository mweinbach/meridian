#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class EditVideoStudioTests: XCTestCase {
    @MainActor func testImportCreatesOneUndoableCutWithoutReplacingTheOpenEdit() throws {
        let editor = try ShotFixture.editor()
        let cut = Edit(clips: [EditClip(sequence: "scene", start: 0, end: 60)], fps: 30,
                       videoTracks: [.init(clip: EditClip(sequence: "scene", start: 4, end: 34), at: 50, track: 3)])
        try editor.game.setEdit(cut, named: "cut")
        editor.openEditNamed("cut")
        XCTAssertThrowsError(try editor.importOTIO(Data("{}".utf8)))
        XCTAssertEqual(editor.shots.edit, "cut")
        XCTAssertNil(editor.game.edits["cut 2"])
        let file = try EditExport.otio(cut, sequences: editor.game.cutscenes, conform: EditConform(title: "cut", fps: 30))
        try editor.importOTIO(file)
        XCTAssertEqual(editor.shots.edit, "cut 2")
        XCTAssertEqual(editor.openEdit, cut)
        editor.undo()
        XCTAssertNil(editor.game.edits["cut 2"])
        XCTAssertEqual(editor.game.edits["cut"], cut)
        editor.redo()
        XCTAssertEqual(editor.game.edits["cut 2"], cut)
    }

    @MainActor func testLayerAtPlayheadMixedPreviewAndUndo() throws {
        let editor = try ShotFixture.editor()
        let base = EditClip(sequence: "scene", start: 0, end: 90)
        try editor.game.setEdit(Edit(clips: [base]), named: "cut")
        editor.openEditNamed("cut")
        editor.setEditTick(17)
        editor.addPictureTrack(EditClip(sequence: "scene", start: 25, end: 55))
        let preview = try XCTUnwrap(editor.editPreview())
        XCTAssertNil(preview.single)
        XCTAssertEqual(preview.player.layers.map(\.tick), [17, 25])
        editor.changePictureTrack(0, "Trim and move") {
            $0.at = 20
            $0.clip.trimStart = 4
            $0.clip.speed = 2
            $0.opacity = 0.5
        }
        XCTAssertEqual(editor.openEditTimeline?.videoSpans.first?.record, 20..<33)
        let updated = try XCTUnwrap(editor.editPreview())
        XCTAssertNotNil(updated.single)
        try updated.seek(to: 23)
        XCTAssertEqual(updated.player.layers.map(\.tick), [23, 35])
        XCTAssertEqual(updated.player.layers.last?.weight, 0.5)
        let renderer = FrameRenderer(name: "source color", indirect: false) { _, settings, _ in
            HDRFrame(width: settings.renderWidth, height: settings.renderHeight,
                     pixels: [V3](repeating: V3(0.2, 0.3, 0.6), count: settings.renderWidth * settings.renderHeight))
        }
        let settings = try RenderSettings(width: 16, height: 10)
        let before = try updated.picture(renderer, settings: settings)
        try updated.seek(to: 3)
        try updated.seek(to: 23)
        XCTAssertEqual(try updated.picture(renderer, settings: settings).pixels, before.pixels)
        editor.undo()
        XCTAssertEqual(editor.openEditTimeline?.videoSpans.first?.record, 17..<47)
        editor.redo()
        XCTAssertEqual(editor.openEditTimeline?.videoSpans.first?.record, 20..<33)
    }
}
#endif
