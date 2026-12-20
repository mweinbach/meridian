#if os(macOS)
import Foundation
import Meridian
import XCTest
@testable import MeridianStudio

final class WorkspacePresetsTests: XCTestCase {
    @MainActor
    private func makeEditor() throws -> (Editor, URL) {
        let editor = try Editor(url: nil, audioEnabled: false)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let game = Game(seed: 2, terrain: false)
        try game.upsert(Entity(id: "Box", mesh: "cube", position: .zero))
        editor.install(game, url: nil, root: root, name: "PresetsTest", selection: .world)
        return (editor, root)
    }

    @MainActor
    func testDefaultLaunchStateUnchangedAndPresetMetadata() async throws {
        let (editor, root) = try makeEditor()
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertEqual(WorkspacePreset.allCases.count, 6)
        for preset in WorkspacePreset.allCases {
            XCTAssertFalse(preset.title.isEmpty)
            XCTAssertFalse(preset.symbol.isEmpty)
            XCTAssertFalse(preset.summary.isEmpty)
        }
        XCTAssertEqual(editor.activeWorkspacePreset, .layout)
        XCTAssertTrue(editor.showingOutliner)
        XCTAssertTrue(editor.showingInspector)
        XCTAssertFalse(editor.showingTimeline)
        XCTAssertFalse(editor.showingAssetBrowser)
        XCTAssertFalse(editor.showingCompositor)
        XCTAssertFalse(editor.showingDrivers)
        XCTAssertFalse(editor.showingMaterials)
        XCTAssertEqual(editor.viewportRender.mode, .raster)
    }

    @MainActor
    func testApplyAllWorkspacePresets() async throws {
        let (editor, root) = try makeEditor()
        defer { try? FileManager.default.removeItem(at: root) }

        editor.applyWorkspacePreset(.compositing)
        XCTAssertEqual(editor.activeWorkspacePreset, .compositing)
        XCTAssertFalse(editor.showingOutliner)
        XCTAssertTrue(editor.showingInspector)
        XCTAssertTrue(editor.showingCompositor)
        XCTAssertTrue(editor.showingAssetBrowser)
        XCTAssertTrue(editor.viewportRender.liveGrade)

        editor.applyWorkspacePreset(.animation)
        XCTAssertEqual(editor.activeWorkspacePreset, .animation)
        XCTAssertTrue(editor.showingOutliner)
        XCTAssertTrue(editor.showingTimeline)
        XCTAssertTrue(editor.showingDrivers)
        XCTAssertFalse(editor.showingCompositor)
        XCTAssertFalse(editor.showingAssetBrowser)

        editor.applyWorkspacePreset(.lookdev)
        XCTAssertEqual(editor.activeWorkspacePreset, .lookdev)
        XCTAssertTrue(editor.showingMaterials)
        XCTAssertTrue(editor.viewportRender.liveGrade)
        XCTAssertFalse(editor.showingTimeline)
        if MetalRayRenderer.isSupported {
            XCTAssertEqual(editor.viewportRender.mode, .pathTrace)
        }

        editor.applyWorkspacePreset(.sculpting)
        XCTAssertEqual(editor.activeWorkspacePreset, .sculpting)
        XCTAssertFalse(editor.showingOutliner)
        XCTAssertTrue(editor.showingInspector)
        XCTAssertEqual(editor.viewportRender.mode, .raster)

        editor.choose(.entity("Box"))
        editor.applyWorkspacePreset(.modeling)
        XCTAssertEqual(editor.activeWorkspacePreset, .modeling)
        XCTAssertTrue(editor.showingOutliner)
        XCTAssertTrue(editor.showingInspector)
        XCTAssertNotNil(editor.meshEdit)

        editor.applyWorkspacePreset(.layout)
        XCTAssertEqual(editor.activeWorkspacePreset, .layout)
        XCTAssertTrue(editor.showingOutliner)
        XCTAssertTrue(editor.showingInspector)
        XCTAssertFalse(editor.showingTimeline)
        XCTAssertFalse(editor.showingAssetBrowser)
        XCTAssertFalse(editor.showingCompositor)
        XCTAssertFalse(editor.showingDrivers)
        XCTAssertFalse(editor.showingMaterials)
        XCTAssertNil(editor.meshEdit)
        XCTAssertEqual(editor.viewportRender.mode, .raster)
    }
}
#endif
