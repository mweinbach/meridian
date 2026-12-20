#if os(macOS)
import Foundation
import Meridian
import XCTest
@testable import MeridianStudio

final class CommandPaletteTests: XCTestCase {
    func testMatcherRankingDeterminismAndRecents() {
        let items = [
            CommandPaletteItem(id: "view.quad", title: "Enable Quad-View", category: "View", keywords: ["four", "split"]),
            CommandPaletteItem(id: "create.cube", title: "Add Cube", category: "Create", keywords: ["box", "primitive"]),
            CommandPaletteItem(id: "create.camera", title: "Add Camera", category: "Create", keywords: ["lens"]),
            CommandPaletteItem(id: "render.toggle", title: "Switch Viewport to Rendered", category: "Render", keywords: ["path trace"]),
            CommandPaletteItem(id: "edit.undo", title: "Undo", category: "Edit", isEnabled: false),
            CommandPaletteItem(id: "workspace.lookdev", title: "Workspace: Lookdev", category: "Workspace", keywords: ["preset"]),
        ]

        // Empty query puts recents first, then enabled before disabled, sorted deterministically.
        let empty = CommandPaletteMatcher.rank(query: "   ", items: items, recentIDs: ["render.toggle", "create.cube"])
        XCTAssertEqual(Array(empty.prefix(2).map(\.id)), ["render.toggle", "create.cube"])
        XCTAssertEqual(empty.last?.id, "edit.undo")

        // Prefix / exact matches rank above subsequence matches.
        let cube = CommandPaletteMatcher.rank(query: "add cube", items: items)
        XCTAssertEqual(cube.first?.id, "create.cube")

        // Keyword multi-token matching.
        let split = CommandPaletteMatcher.rank(query: "view split", items: items)
        XCTAssertEqual(split.map(\.id), ["view.quad"])

        // Subsequence matching.
        let sub = CommandPaletteMatcher.rank(query: "eqv", items: items)
        XCTAssertTrue(sub.contains { $0.id == "view.quad" })

        // Non-matching token filters item out.
        XCTAssertTrue(CommandPaletteMatcher.rank(query: "add unicorn", items: items).isEmpty)

        // Determinism across reversed input order.
        let a = CommandPaletteMatcher.rank(query: "add", items: items).map(\.id)
        let b = CommandPaletteMatcher.rank(query: "add", items: items.reversed()).map(\.id)
        XCTAssertEqual(a, b)

        // Recent boost breaks close matches.
        let boosted = CommandPaletteMatcher.rank(query: "a", items: [
            CommandPaletteItem(id: "z", title: "Alpha", category: "Edit"),
            CommandPaletteItem(id: "a", title: "Alpha", category: "Edit"),
        ], recentIDs: ["z"])
        XCTAssertEqual(boosted.first?.id, "z")
    }

    @MainActor
    func testCatalogCoversCoreCommandsAndTracksRecents() async throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        editor.install(Game(seed: 1, terrain: false), url: nil, root: root, name: "PaletteTest", selection: .world)

        let items = CommandPaletteCatalog.items(for: editor)
        let ids = Set(items.map(\.id))
        for required in [
            "file.open", "file.save", "edit.undo", "edit.redo",
            "create.cube", "create.sphere", "create.plane", "create.light", "create.areaLight",
            "create.camera", "create.forceField", "create.smokeDomain", "create.smokeEmitter",
            "create.particles", "create.collection",
            "mode.object", "mode.mesh", "mode.sculpt", "mode.paint", "mode.pose",
            "mode.bone", "mode.weight", "mode.groom", "mode.curve", "mode.uv",
            "render.toggleMode", "panel.inspector", "panel.outliner", "panel.assetBrowser",
            "panel.timeline", "panel.graphEditor", "panel.edit", "panel.textureGraph",
            "panel.compositor", "panel.drivers", "panel.renderQueue", "panel.cache",
            "workspace.layout", "workspace.modeling", "workspace.sculpting",
            "workspace.lookdev", "workspace.animation", "workspace.compositing",
            "view.quadView", "view.frameSelection", "guides.toggleAll",
            "edit.hide", "edit.unhide", "edit.delete", "playback.toggle",
        ] {
            XCTAssertTrue(ids.contains(required), "Missing command palette entry: \(required)")
        }

        // Execute a real command and verify palette closes + recents update.
        editor.openCommandPalette()
        XCTAssertTrue(editor.showingCommandPalette)
        let addCube = try XCTUnwrap(items.first { $0.id == "create.cube" })
        let beforeCount = editor.game.entities.count
        editor.executeCommand(addCube)
        XCTAssertFalse(editor.showingCommandPalette)
        XCTAssertEqual(editor.game.entities.count, beforeCount + 1)
        XCTAssertEqual(editor.recentCommandIDs.first, "create.cube")

        // Recents deduplicate and cap at maximumRecents.
        for i in 0..<(CommandPaletteMatcher.maximumRecents + 5) {
            editor.recordCommand("cmd.\(i)")
        }
        XCTAssertEqual(editor.recentCommandIDs.count, CommandPaletteMatcher.maximumRecents)
        editor.recordCommand("cmd.10")
        XCTAssertEqual(editor.recentCommandIDs.first, "cmd.10")
        XCTAssertEqual(editor.recentCommandIDs.filter { $0 == "cmd.10" }.count, 1)
    }
}
#endif
