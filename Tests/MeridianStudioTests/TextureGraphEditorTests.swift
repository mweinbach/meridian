#if os(macOS)
import AppKit
import Foundation
import Meridian
@testable import MeridianAgent
import SwiftUI
import XCTest
@testable import MeridianStudio

final class TextureGraphEditorTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDownWithError() throws {
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        tempDirs.removeAll()
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-tg-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    // MARK: - 1. Catalog Completeness & Presets

    func testCatalogCoversEveryEngineNodeKindAndDefaultNodesCompile() {
        let engineKinds = Set(TextureGraph.kinds)
        let specKinds = Set(TextureGraph.nodeSpecs.map(\.kind))
        let catalogKinds = Set(TextureGraphCatalog.entries.map(\.spec.kind))
        let mappedCategories = Set(TextureGraphCatalog.categoryByKind.keys)

        XCTAssertGreaterThanOrEqual(engineKinds.count, 49)
        XCTAssertEqual(specKinds, engineKinds, "TextureGraph.nodeSpecs must match TextureGraph.kinds")
        XCTAssertEqual(catalogKinds, engineKinds, "Editor catalog must list every engine node kind")
        XCTAssertEqual(mappedCategories, engineKinds, "Every engine node kind must have an explicit category")

        for kind in TextureGraph.kinds {
            let entry = TextureGraphCatalog.entry(for: kind)
            XCTAssertNotNil(entry, kind)
            XCTAssertFalse(entry?.displayName.isEmpty ?? true, kind)
            let node = TextureGraphCatalog.makeDefaultNode(kind: kind)
            let graph = TextureGraph(nodes: ["n": node], outputs: ["color": "n"], width: 64, height: 64, seed: 1)
            let validation = graph.validate()
            XCTAssertNil(validation.error, "Default \(kind) node failed to compile: \(validation.error ?? "")")
        }

        // Search helper filters cleanly by kind, display name and category.
        let noiseHits = TextureGraphCatalog.sections(matching: "fractal").flatMap(\.entries).map(\.spec.kind)
        XCTAssertTrue(noiseHits.contains("fractal"))
        let wearHits = TextureGraphCatalog.sections(matching: "edge wear").flatMap(\.entries).map(\.spec.kind)
        XCTAssertEqual(wearHits, ["edgeWear"])
        let terrainHits = TextureGraphCatalog.sections(matching: "terrain").flatMap(\.entries).map(\.spec.kind)
        XCTAssertEqual(Set(terrainHits), ["slope", "erode"])
    }

    func testAllStarterPresetsCompileCleanlyWithNoSeams() {
        for preset in TextureGraphPreset.allCases {
            let graph = preset.makeGraph()
            let validation = graph.validate()
            XCTAssertNil(validation.error, "Preset \(preset.rawValue) failed: \(validation.error ?? "")")
            XCTAssertEqual(validation.seams, [], "Preset \(preset.rawValue) reported unexpected seams")
            XCTAssertEqual(validation.unused, [], "Preset \(preset.rawValue) reported unused nodes")
        }
    }

    // MARK: - 2. Deterministic Auto-Layout

    func testAutoLayoutIsLeftToRightNonOverlappingAndDeterministic() {
        for preset in TextureGraphPreset.allCases {
            let graph = preset.makeGraph()
            let first = TextureGraphLayout.layout(graph: graph, showThumbnails: true)
            let second = TextureGraphLayout.layout(graph: graph, showThumbnails: true)
            XCTAssertEqual(first, second, "Layout must be deterministic for \(preset.rawValue)")

            let allIDs = Array(graph.nodes.keys).sorted() + [TextureGraphLayout.outputNodeID]
            XCTAssertEqual(Set(first.keys), Set(allIDs))

            for consumer in allIDs {
                let cx = first[consumer]!.x
                for producer in TextureGraphLayout.producers(of: consumer, in: graph) {
                    let px = first[producer]!.x
                    XCTAssertLessThan(px, cx, "\(preset.rawValue): producer \(producer) must sit left of \(consumer)")
                }
            }

            let rects = allIDs.map { TextureGraphNodeMetrics.rect(for: $0, origin: first[$0]!, graph: graph, showThumbnails: true) }
            for i in rects.indices {
                for j in (i + 1)..<rects.count {
                    XCTAssertFalse(rects[i].intersects(rects[j]),
                                   "\(preset.rawValue): \(allIDs[i]) overlaps \(allIDs[j])")
                }
            }
        }
    }

    func testLayoutMergeMissingPreservesExistingAndAvoidsOverlap() {
        var graph = TextureGraphPreset.blank.makeGraph()
        let saved: [String: CGPoint] = [
            "base": CGPoint(x: 40, y: 80),
            TextureGraphLayout.outputNodeID: CGPoint(x: 340, y: 20),
        ]
        graph.nodes["extra"] = TextureNode("noise")
        let merged = TextureGraphLayout.mergeMissing(graph: graph, existing: saved, showThumbnails: true)
        XCTAssertEqual(merged["base"], saved["base"])
        XCTAssertEqual(merged[TextureGraphLayout.outputNodeID], saved[TextureGraphLayout.outputNodeID])
        let extraRect = TextureGraphNodeMetrics.rect(for: "extra", origin: merged["extra"]!, graph: graph, showThumbnails: true)
        let baseRect = TextureGraphNodeMetrics.rect(for: "base", origin: merged["base"]!, graph: graph, showThumbnails: true)
        XCTAssertFalse(extraRect.intersects(baseRect))
    }

    func testLayoutHandlesCyclicGraphWithoutCrashing() {
        let cyclic = TextureGraph(
            nodes: [
                "a": TextureNode("add", ["a": "b", "b": 1]),
                "b": TextureNode("invert", ["input": "a"]),
            ],
            outputs: ["height": "a"]
        )
        let positions = TextureGraphLayout.layout(graph: cyclic, showThumbnails: true)
        XCTAssertEqual(Set(positions.keys), ["a", "b", TextureGraphLayout.outputNodeID])
    }

    // MARK: - 3. Wiring, Rename, Delete, Duplicate & Cycle Safety

    @MainActor func testWiringDisconnectReplaceDeleteRenameAndCycleRejection() {
        let state = TextureGraphEditorState(preset: .blank)
        let a = state.addNode(kind: "noise")
        let b = state.addNode(kind: "fractal")
        let mix = state.addNode(kind: "mix")
        let inv = state.addNode(kind: "invert")

        // Connect & replace.
        XCTAssertTrue(state.connect(from: a, toNode: mix, port: "a"))
        XCTAssertEqual(state.wireReference(in: mix, port: "a"), a)
        XCTAssertTrue(state.connect(from: b, toNode: mix, port: "a"))
        XCTAssertEqual(state.wireReference(in: mix, port: "a"), b)
        XCTAssertTrue(state.connect(from: mix, toNode: inv, port: "input"))
        XCTAssertTrue(state.connect(from: inv, toNode: TextureGraphLayout.outputNodeID, port: "height"))
        XCTAssertNil(state.validationError)

        // Self-loop rejected.
        XCTAssertFalse(state.connect(from: mix, toNode: mix, port: "b"))
        XCTAssertTrue(state.statusIsError)
        XCTAssertNotNil(state.statusMessage)

        // Indirect cycle rejected (inv -> mix.b while mix -> inv).
        XCTAssertFalse(state.connect(from: inv, toNode: mix, port: "b"))
        XCTAssertTrue(state.statusIsError)
        XCTAssertTrue(state.statusMessage?.contains("cycle") == true)

        // Rename updates both downstream node inputs and outputs.
        XCTAssertTrue(state.renameNode(inv, to: "heightInv"))
        XCTAssertNil(state.graph.nodes[inv])
        XCTAssertEqual(state.graph.outputs["height"], .text("heightInv"))
        XCTAssertTrue(state.renameNode(mix, to: "blended"))
        XCTAssertEqual(state.wireReference(in: "heightInv", port: "input"), "blended")

        // Invalid renames rejected cleanly.
        XCTAssertFalse(state.renameNode("heightInv", to: "#bad"))
        XCTAssertFalse(state.renameNode("heightInv", to: "blended"))
        XCTAssertFalse(state.renameNode("heightInv", to: "   "))

        // Disconnect resets required input back to a safe constant (no dangling ref).
        state.disconnect(node: "heightInv", port: "input")
        XCTAssertNil(state.wireReference(in: "heightInv", port: "input"))
        XCTAssertNil(state.validationError)

        // Rewire and delete upstream node cleans downstream nodes and outputs.
        XCTAssertTrue(state.connect(from: "blended", toNode: "heightInv", port: "input"))
        state.deleteNodes(["heightInv"])
        XCTAssertNil(state.graph.outputs["height"])
        state.deleteNodes([b])
        XCTAssertNil(state.wireReference(in: "blended", port: "a"))
        XCTAssertNil(state.validationError)
    }

    @MainActor func testDuplicateSelectionPreservesInternalWires() {
        let state = TextureGraphEditorState(preset: .blank)
        let n = state.addNode(kind: "noise")
        let inv = state.addNode(kind: "invert")
        XCTAssertTrue(state.connect(from: n, toNode: inv, port: "input"))
        state.setSelection([n, inv])
        let copies = state.duplicateSelection()
        XCTAssertEqual(copies.count, 2)
        let copyNoise = copies.first { $0.hasPrefix("noise") }!
        let copyInv = copies.first { $0.hasPrefix("invert") }!
        XCTAssertEqual(state.wireReference(in: copyInv, port: "input"), copyNoise)
    }

    @MainActor func testValidationErrorAttributionNamesOffendingNode() {
        let graph = TextureGraph(
            nodes: ["badCheck": TextureNode("checker", ["count": 3])],
            outputs: ["color": "badCheck"],
            width: 64, height: 64, seed: 1
        )
        let state = TextureGraphEditorState(name: "Broken", graph: graph)
        XCTAssertNotNil(state.validationError)
        XCTAssertNotNil(state.nodeErrors["badCheck"])
    }

    // MARK: - 4. Undo / Redo Exact Equality

    @MainActor func testUndoRedoExactGraphEquality() {
        let state = TextureGraphEditorState(preset: .blank)
        let g0 = state.graph

        let added = state.addNode(kind: "noise")
        let g1 = state.graph

        XCTAssertTrue(state.renameNode(added, to: "grain"))
        let g2 = state.graph

        let ramp = state.addNode(kind: "ramp")
        let g3 = state.graph

        XCTAssertTrue(state.connect(from: "grain", toNode: ramp, port: "input"))
        let g4 = state.graph

        state.setInput(.number(12), on: "grain", port: "scale")
        let g5 = state.graph

        state.deleteNodes(["grain"])
        let g6 = state.graph

        let history = [g0, g1, g2, g3, g4, g5, g6]
        for expected in history.dropLast().reversed() {
            XCTAssertTrue(state.canUndo)
            state.undo()
            XCTAssertEqual(state.graph, expected)
        }
        XCTAssertFalse(state.canUndo)

        for expected in history.dropFirst() {
            XCTAssertTrue(state.canRedo)
            state.redo()
            XCTAssertEqual(state.graph, expected)
        }
        XCTAssertFalse(state.canRedo)
    }

    // MARK: - 5. JSON Round-Trip, Sidecar Layout & Preview Partial Robustness

    @MainActor func testAgentJSONRoundTripAndLayoutSidecarStaySeparate() throws {
        let root = try makeTempDir()
        let agentJSON = ##"""
        {
          "exr": ["height"],
          "height": 128,
          "nodes": {
            "bumps": {"kind": "fractal", "octaves": 4, "scale": [4, 8]},
            "tint": {"input": "bumps", "kind": "ramp", "stops": [[0, "#203040"], [1, [0.8, 0.7, 0.6]]]}
          },
          "normalStrength": 2.5,
          "outputs": {"color": "tint", "height": "bumps", "roughness": 0.75},
          "physicalMaterial": "stone",
          "seed": 42,
          "surface": "stone",
          "width": 128
        }
        """##
        let decoded = try JSONDecoder().decode(TextureGraph.self, from: Data(agentJSON.utf8))
        let state = TextureGraphEditorState(name: "AgentStone", graph: decoded)
        state.positions["bumps"] = CGPoint(x: 120, y: -40)
        state.setInput(.number(5), on: "bumps", port: "octaves")

        let url = try TextureGraphEditorState.save(graph: state.graph, positions: state.positions, named: "AgentStone", in: root)
        let savedText = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(savedText.contains("layout"), "material.json must stay free of UI layout coordinates")

        let reloaded = try TextureGraphEditorState.load(named: "AgentStone", in: root)
        XCTAssertEqual(reloaded.graph, state.graph)
        XCTAssertEqual(reloaded.graph.surface, .stone)
        XCTAssertEqual(reloaded.graph.physicalMaterial, "stone")
        XCTAssertEqual(reloaded.graph.normalStrength, 2.5)
        XCTAssertEqual(reloaded.graph.exr, ["height"])
        XCTAssertEqual(reloaded.positions?["bumps"], CGPoint(x: 120, y: -40))
    }

    func testPreviewRendersOutputsUnusedNodesAndValidSubgraphs() {
        var graph = TextureGraphPreset.stone.makeGraph()
        graph.nodes["spare"] = TextureNode("checker", ["count": 4])
        let preview = graph.renderPreview(size: 64, thumbnailSize: 64, threads: 1)
        XCTAssertNil(preview.validation.error)
        XCTAssertEqual(preview.validation.unused, ["spare"])
        XCTAssertEqual(Set(preview.outputs.keys), ["color", "normal", "height", "occlusion", "roughness"])
        XCTAssertNotNil(preview.thumbnails["spare"], "Unused nodes still receive live thumbnails")
        XCTAssertNotNil(preview.thumbnails["macro"])
        XCTAssertEqual(preview.outputs["color"]?.rgba.count, 64 * 64 * 4)

        // Break a connected node; unaffected nodes still produce thumbnails.
        graph.nodes["broken"] = TextureNode("checker", ["count": 3])
        graph.outputs["roughness"] = "broken"
        let partial = graph.renderPreview(size: 64, thumbnailSize: 64, threads: 1)
        XCTAssertNotNil(partial.validation.error)
        XCTAssertNotNil(partial.thumbnails["macro"])
        XCTAssertNil(partial.thumbnails["broken"])
    }

    // MARK: - 6. Bake Byte-for-Byte Parity with Agent `generateTexture`

    @MainActor func testBakeProducesExactSameBytesAsGenerateTextureCommand() throws {
        let workspace = try makeTempDir()
        let session = try AgentSession(workspace: workspace)
        let create = try session.execute(Data(#"{"op":"createProject","path":"Lab","remember":false}"#.utf8))
        XCTAssertTrue(create.ok)
        let project = workspace.appendingPathComponent("Lab", isDirectory: true)

        var graph = TextureGraph(
            nodes: [
                "edge": TextureNode("tiles", ["count": 4, "output": "bevel"]),
                "id": TextureNode("tiles", ["count": 4, "output": "id"]),
                "paint": TextureNode("variation", ["input": "#b04020", "id": "id"]),
                "grout": TextureNode("mix", ["a": "#808080", "b": "paint", "t": "edge"]),
            ],
            outputs: ["color": "grout", "height": "edge", "roughness": 0.6],
            width: 64, height: 64, seed: 7, exr: ["height"]
        )
        graph.surface = .stone

        let nodesJSON = String(decoding: try JSONEncoder().encode(graph.nodes), as: UTF8.self)
        let outputsJSON = String(decoding: try JSONEncoder().encode(graph.outputs), as: UTF8.self)
        let cmd = """
        {"op":"generateTexture","name":"AgentWall","size":64,"seed":7,"surface":"stone","exr":["height"],"nodes":\(nodesJSON),"outputs":\(outputsJSON)}
        """
        let response = try session.execute(Data(cmd.utf8))
        XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))

        let editor = try Editor(url: project, audioEnabled: false)
        XCTAssertEqual(TextureGraphEditorState.listGraphs(in: editor.root), ["AgentWall"])

        let baked = try TextureGraphEditorState.bake(graph: graph, named: "StudioWall", into: editor, createMaterial: true, threads: 1)
        XCTAssertEqual(baked.seams, [])
        XCTAssertEqual(Set(baked.assets.keys), ["StudioWall/color", "StudioWall/normal", "StudioWall/orm", "StudioWall/height"])
        XCTAssertNotNil(editor.game.meridianAssets["StudioWall/color"])
        XCTAssertEqual(editor.game.meridianAssets["StudioWall/height"]?.path.hasSuffix(".exr"), true)
        XCTAssertEqual(editor.game.visualMaterials["StudioWall"]?.texture, "StudioWall/color")
        XCTAssertEqual(editor.game.visualMaterials["StudioWall"]?.normalMap, "StudioWall/normal")
        XCTAssertEqual(editor.game.visualMaterials["StudioWall"]?.orm, "StudioWall/orm")

        let agentDir = project.appendingPathComponent("Textures/AgentWall")
        let studioDir = project.appendingPathComponent("Textures/StudioWall")
        for filename in ["material.json", "color.png", "normal.png", "orm.png", "height.png", "height.exr"] {
            let a = try Data(contentsOf: agentDir.appendingPathComponent(filename))
            let b = try Data(contentsOf: studioDir.appendingPathComponent(filename))
            XCTAssertEqual(a, b, "Byte mismatch for \(filename)")
        }

        // Studio bake registration is one undoable edit on Editor.
        editor.undo()
        XCTAssertNil(editor.game.visualMaterials["StudioWall"])
        XCTAssertNil(editor.game.meridianAssets["StudioWall/color"])

        XCTAssertEqual(TextureGraphEditorState.listGraphs(in: editor.root), ["AgentWall", "StudioWall"])
    }

    // MARK: - 7. Offscreen View Render & Visual Capture

    @MainActor func testPanelRendersDarkThemeScreenshots() async throws {
        let size = CGSize(width: 1280, height: 760)
        func capture(_ state: TextureGraphEditorState, named file: String) throws {
            let rootView = TextureGraphEditorPanel(state: state).frame(width: size.width, height: size.height)
            let hosting = NSHostingView(rootView: rootView)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = NSAppearance(named: .darkAqua)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            XCTAssertGreaterThan(bitmap.pixelsWide, 1000)
            if let folder = ProcessInfo.processInfo.environment["MERIDIAN_CAPTURE_DIR"], !folder.isEmpty {
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file), options: .atomic)
            }
        }

        // 1. 8-node Stone PBR graph with `albedo` ramp selected, live thumbnails & color preview.
        let stone = TextureGraphEditorState(preset: .stone)
        stone.selectOnly("albedo")
        stone.previewChannel = "color"
        stone.fitView(in: CGSize(width: size.width - 305, height: size.height - 45))
        await stone.refreshPreviewNow(previewSize: 256)
        XCTAssertEqual(stone.thumbnails.count, stone.graph.nodes.count)
        XCTAssertNotNil(stone.previewImages["color"])
        try capture(stone, named: "texture-graph-stone.png")

        // 2. 12-node Brick PBR graph with 2×2 tiled color preview & searchable + Add Node menu open.
        let brick = TextureGraphEditorState(preset: .brick)
        brick.selectOnly(nil)
        brick.previewChannel = "color"
        brick.tilePreview = true
        brick.openAddNodeMenu(at: nil)
        brick.fitView(in: CGSize(width: size.width - 305, height: size.height - 45))
        await brick.refreshPreviewNow(previewSize: 256)
        try capture(brick, named: "texture-graph-brick-tiled-add.png")

        // 3. Stone graph with 2×2 tiled normal preview & Graph Settings inspector (no node selected).
        stone.selectOnly(nil)
        stone.previewChannel = "normal"
        stone.tilePreview = true
        try capture(stone, named: "texture-graph-normal-tiled.png")
    }
}
#endif
