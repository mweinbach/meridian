#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

final class GradeTargetTests: XCTestCase {
    @MainActor func testClipAndMasterNeverWriteOtherScopesAndSurviveReload() throws {
        let editor = try ShotFixture.editor()
        editor.sequenceTick = 5
        let scene = CompositeStack(exposure: -0.5), shot = CompositeStack(exposure: -1)
        let master = CompositeStack(exposure: 0.5), first = CompositeStack(exposure: 0.25)
        CompositorOperations.setStack(scene, for: .scene, in: editor, label: "Scene")
        CompositorOperations.setStack(shot, for: .shot, in: editor, label: "Shot")
        editor.newEdit()
        let name = try XCTUnwrap(editor.shots.edit)
        XCTAssertEqual(editor.openEdit?.clips.count, 2)
        editor.setEditGrade(master)
        editor.setClipGrade(first, on: 0)
        editor.shots.clip = 1
        editor.showingInspector = false
        editor.shots.showingShots = true
        editor.openGrade(.clip)

        XCTAssertTrue(editor.showingInspector && editor.showingCompositor)
        XCTAssertFalse(editor.shots.showingShots)
        XCTAssertEqual(editor.gradeScope, .clip)
        let target = try XCTUnwrap(editor.gradeScope.editPreview(in: editor))
        XCTAssertEqual(target.clip, 1)
        XCTAssertTrue(try XCTUnwrap(editor.openEditTimeline).spans[1].record.contains(target.tick))

        let graph = CompositeGraph(nodes: [
            .init(id: "stack", kind: .stack),
            .init(id: "key", kind: .layer, input: "stack", layer: .init(kind: .exposure(.init(stops: 2))))
        ], output: "key")
        CompositorOperations.setGraph(graph, scope: editor.gradeScope, in: editor, label: "Graph clip 2")
        XCTAssertEqual(editor.openEdit?.clips[1].grade?.graph, graph)
        XCTAssertEqual(editor.openEdit?.clips[0].grade, first)
        XCTAssertEqual(editor.openEdit?.grade, master)
        XCTAssertEqual(editor.game.environment.grade, scene)
        XCTAssertEqual(editor.game.cutscenes["scene"]?.shot(named: "wide")?.grade, shot)
        XCTAssertNil(editor.game.cutscenes["scene"]?.shot(named: "close")?.grade)

        var invalid = graph
        invalid.nodes[1].input = "key"
        CompositorOperations.setGraph(invalid, scope: .clip, in: editor, label: "Invalid cycle")
        XCTAssertEqual(editor.openEdit?.clips[1].grade?.graph, graph)

        editor.undo()
        XCTAssertNil(editor.openEdit?.clips[1].grade)
        editor.redo()
        XCTAssertEqual(editor.openEdit?.clips[1].grade?.graph, graph)
        editor.openGrade(.master)
        XCTAssertEqual(CompositorOperations.stack(for: editor.gradeScope, in: editor), master)
        CompositorOperations.setGraph(CompositeGraph(), scope: editor.gradeScope, in: editor, label: "Graph master")
        XCTAssertEqual(editor.openEdit?.grade?.graph, CompositeGraph())
        XCTAssertEqual(editor.openEdit?.clips[1].grade?.graph, graph)
        editor.undo()
        XCTAssertEqual(editor.openEdit?.grade, master)
        editor.redo()
        let copy = Game(terrain: false)
        try copy.load(try editor.game.save(), assetRoot: editor.root)
        XCTAssertEqual(copy.edits[name], editor.openEdit)
        XCTAssertEqual(copy.environment.grade, scene)
        XCTAssertEqual(copy.cutscenes["scene"]?.shot(named: "wide")?.grade, shot)

        let snapshot = editor.openEdit
        editor.shots.clip = nil
        CompositorOperations.setStack(nil, for: .clip, in: editor, label: "No selected clip")
        editor.shots.edit = nil
        CompositorOperations.setStack(nil, for: .master, in: editor, label: "No open edit")
        XCTAssertEqual(editor.game.edits[name], snapshot)
        XCTAssertEqual(editor.game.environment.grade, scene)
    }

    @MainActor func testNodeEditorLayoutAndPreviewMatchEditPlayerPixels() throws {
        let editor = try ShotFixture.editor()
        editor.newEdit()
        editor.shots.clip = 0
        editor.openGrade(.clip)
        let graph = CompositeGraph(nodes: [
            .init(id: "finish", kind: .blend, input: "stack", foreground: "light", opacity: 0.75),
            .init(id: "stack", kind: .stack),
            .init(id: "light", kind: .layer, input: "stack",
                  layer: .init(kind: .cdl(CDLGrade(offset: V3(repeating: 0.5)))))
        ], output: "finish")
        CompositorOperations.setGraph(graph, scope: .clip, in: editor, label: "Graph clip")
        editor.setEditGrade(CompositeStack(exposure: -0.25))
        let cut = try XCTUnwrap(editor.openEdit)
        let layout = CompositeGraphEditor.layout(graph)
        XCTAssertLessThan(try XCTUnwrap(layout["light"]?.x), try XCTUnwrap(layout["finish"]?.x))
        let panel = CompositorPanel(editor: editor).frame(width: 295, height: 580)
        XCTAssertNotNil(ImageRenderer(content: panel).cgImage)

        let size = try RenderSettings(width: 32, height: 18)
        let preview = try CompositorOperations.renderEditPreview(
            editor.game, edit: cut, tick: 0, clip: 0, exposure: 0, assetRoot: editor.root, width: 32, height: 18
        )
        let renderer = try FrameRenderer.portable(.software, samples: 1, bounces: 1)
        let player = try EditPlayer(editor.game, edit: cut)
        let exported = try player.picture(renderer, settings: size, display: true, assetRoot: editor.root)
        let reference = CompositorOperations.cgImage(rgb: DisplayTransform.filmic.rgb8(exported, settings: size),
                                                      width: 32, height: 18)
        func bytes(_ image: CGImage) throws -> Data {
            try XCTUnwrap(image.dataProvider?.data) as Data
        }
        XCTAssertEqual(try bytes(preview.after), try bytes(reference))
        XCTAssertNotEqual(try bytes(preview.before), try bytes(preview.after))
    }
}
#endif
