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

    @MainActor func testImportedMovieOfflinePreviewAndUndoableRelink() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Fixture encoding requires macOS 26") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = try Editor(url: nil, audioEnabled: false)
        editor.install(Game(terrain: false), url: nil, root: root, name: "LinkedVideo", selection: .world)
        let movie = root.appendingPathComponent("interview.mov")
        let frames = FrameRenderer(name: "cyan", indirect: false) { _, settings, _ in
            HDRFrame(width: settings.renderWidth, height: settings.renderHeight,
                     pixels: [V3](repeating: V3(0, 1, 1), count: settings.renderWidth * settings.renderHeight))
        }
        let settings = try RenderSettings(width: 192, height: 108)
        try await AppleMovie.export(Game(terrain: false), to: movie, frames: frames, settings: settings,
                                    ticks: 18, hud: false, audio: false)
        editor.importAsset(movie, kind: "video", assign: false)
        let key = try XCTUnwrap(editor.game.videos.keys.first)
        let imported = try XCTUnwrap(editor.game.meridianAssets[key])
        XCTAssertNotNil(imported.videoLink?.sourceSHA256)
        let ready = try await imported.makingVideoProxy(root: root)
        editor.edit("Preview") { try $0.register(ready, as: key, assetRoot: root) }
        try editor.game.setEdit(Edit(clips: [EditClip(video: key)]), named: "cut")
        editor.openEditNamed("cut")
        try FileManager.default.removeItem(at: SceneAsset.resolve(imported.path, root: root))
        let preview = try XCTUnwrap(editor.editPreview())
        XCTAssertGreaterThan(try preview.picture(frames, settings: settings).pixels[80].y, 0.25)
        XCTAssertThrowsError(try preview.player.picture(frames, settings: settings, display: true))
        editor.importAsset(movie, kind: "video", assign: false, relinkVideo: key)
        XCTAssertEqual(editor.game.videoStatus(key)?.source, .online)
        XCTAssertEqual(editor.game.videos.count, 1)
        XCTAssertNotEqual(editor.game.meridianAssets[key]?.path, imported.path)
        XCTAssertEqual(editor.game.meridianAssets[key]?.videoLink, ready.videoLink)
        editor.undo()
        XCTAssertEqual(editor.game.videoStatus(key)?.source, .missing)
        XCTAssertEqual(editor.game.videoStatus(key)?.proxy, .ready)
        editor.redo()
        XCTAssertEqual(editor.game.videoStatus(key)?.source, .online)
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
