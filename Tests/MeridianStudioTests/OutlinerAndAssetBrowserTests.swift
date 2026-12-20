#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

final class OutlinerAndAssetBrowserTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDownWithError() throws {
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        tempDirs.removeAll()
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    @MainActor
    private func makeEditor() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        let root = try makeTempDir()
        let game = Game(seed: 1, terrain: false)
        game.camera = Camera(position: D3(0, 1.5, 6), yaw: 0, pitch: -0.1)
        try game.upsert(Entity(id: "Hero", mesh: "cube", position: D3(0, 0, 1)))
        try game.upsert(Entity(id: "Sword", mesh: "cube", position: D3(0.5, 0.2, 1), parent: "Hero"))
        try game.upsert(Entity(id: "Crate", mesh: "cube", position: D3(0, 0, -2)))
        try game.upsert(Entity(id: "Lamp", mesh: "sphere", position: D3(2, 1, 0)))
        editor.install(game, url: nil, root: root, name: "TestScene", selection: .world)
        return editor
    }

    @MainActor
    func testOutlineTreeCollectionsSoloHideLockAndUndoRedo() throws {
        let editor = try makeEditor()
        XCTAssertTrue(OutlineTree.collectionGroups(in: editor.game, collapsedCollections: [], collapsedEntities: []).isEmpty)

        editor.createCollection(named: "Cast", entities: ["Hero", "Sword"], color: .blue)
        editor.createCollection(named: "Props", entities: ["Crate"], color: .orange)
        XCTAssertEqual(editor.sortedCollections.map(\.name), ["Cast", "Props"])

        // Expanded group nests Sword under Hero.
        let groups = OutlineTree.collectionGroups(in: editor.game, collapsedCollections: ["Props"], collapsedEntities: [])
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].rows.map(\.id), ["Hero", "Sword"])
        XCTAssertEqual(groups[0].rows[1].depth, 1)
        XCTAssertTrue(groups[1].rows.isEmpty, "Collapsed collection hides member rows")

        // Search filters across collection names and entity IDs.
        let searched = OutlineTree.collectionGroups(in: editor.game, collapsedCollections: [], collapsedEntities: [], query: "sword")
        XCTAssertEqual(searched.map(\.collection.name), ["Cast"])
        XCTAssertEqual(searched[0].rows.map(\.id), ["Sword"])

        // Lock excludes from pickable and beginTransform (with subtle notice).
        editor.setCollectionLocked("Cast", true)
        XCTAssertTrue(editor.isLocked("Hero"))
        XCTAssertTrue(editor.isLocked("Sword"))
        XCTAssertFalse(editor.pickable("Hero"))
        editor.choose(.entity("Hero"))
        XCTAssertFalse(editor.beginTransform(.move))
        XCTAssertNotNil(editor.statusNotice)

        // Picking with editor.pickable passes through locked Hero to Crate behind it.
        let picked = editor.game.pick(uv: V2(0.5, 0.55), aspect: 1.5, where: editor.pickable)
        XCTAssertNotEqual(picked, "Hero")

        // Mixed selection transforms only unlocked Crate.
        editor.setSelection([.entity("Hero"), .entity("Crate")], active: .entity("Crate"))
        XCTAssertEqual(editor.movableIDs, ["Crate"])
        XCTAssertTrue(editor.beginTransform(.move))
        editor.cancelTransform()

        // Unlock restores picking & transform.
        editor.setCollectionLocked("Cast", false)
        XCTAssertTrue(editor.pickable("Hero"))
        editor.choose(.entity("Hero"))
        XCTAssertTrue(editor.beginTransform(.move))
        editor.cancelTransform()

        // Hide and Solo affect presentedScene.
        editor.setCollectionHidden("Props", true)
        XCTAssertEqual(editor.presentedScene(aspect: 1.5).draws.count, 3) // Hero, Sword, Lamp
        editor.toggleSoloCollection("Props")
        XCTAssertEqual(editor.soloCollection, "Props")
        XCTAssertEqual(editor.presentedScene(aspect: 1.5).draws.count, 1) // Crate only
        editor.toggleSoloCollection("Props")
        XCTAssertNil(editor.soloCollection)

        // Undo/redo restores collection state cleanly.
        editor.undo() // undo hide Props
        XCTAssertEqual(editor.game.collections?.first(where: { $0.name == "Props" })?.isHidden, false)
        editor.redo()
        XCTAssertEqual(editor.game.collections?.first(where: { $0.name == "Props" })?.isHidden, true)

        // Entity rename preserves collection membership.
        editor.rename("Crate", to: "Barrel")
        XCTAssertEqual(editor.game.collections?.first(where: { $0.name == "Props" })?.entities, ["Barrel"])

        // Nested collections: hierarchy depth, collapse, reparent + undo/redo, solo subtree.
        editor.createCollection(named: "Weapons", entities: ["Sword"], parent: "Cast")
        editor.createCollection(named: "Blades", entities: [], parent: "Weapons")
        let tree = OutlineTree.collectionGroups(in: editor.game, collapsedCollections: [], collapsedEntities: [])
        XCTAssertEqual(tree.map { "\($0.collection.name):\($0.depth)" }, ["Cast:0", "Weapons:1", "Blades:2", "Props:0"])

        let collapsedTree = OutlineTree.collectionGroups(in: editor.game, collapsedCollections: ["Cast"], collapsedEntities: [])
        XCTAssertEqual(collapsedTree.map(\.collection.name), ["Cast", "Props"])
        XCTAssertTrue(collapsedTree[0].hasChildren)

        XCTAssertTrue(editor.reparentCollection("Weapons", to: nil))
        XCTAssertNil(editor.game.collections?.first(where: { $0.name == "Weapons" })?.parent)
        editor.undo()
        XCTAssertEqual(editor.game.collections?.first(where: { $0.name == "Weapons" })?.parent, "Cast")

        editor.setCollectionHidden("Cast", true)
        editor.toggleSoloCollection("Cast")
        XCTAssertFalse(editor.isHiddenBySolo("Sword"))
        XCTAssertFalse(editor.isHiddenBySolo("Hero"))
        XCTAssertTrue(editor.isHiddenBySolo("Lamp"))
        editor.toggleSoloCollection("Weapons")
        XCTAssertFalse(editor.isHiddenBySolo("Sword"))
        XCTAssertTrue(editor.isHiddenBySolo("Hero"))
        editor.toggleSoloCollection("Weapons")
    }

    @MainActor
    func testAssetBrowserIndexFilterSortAndActions() throws {
        let editor = try makeEditor()
        try populateRichAssets(in: editor)

        let all = AssetBrowserIndex.items(in: editor.game, root: editor.root)
        let counts = AssetBrowserIndex.counts(for: all)
        XCTAssertGreaterThanOrEqual(counts[.models] ?? 0, 2)
        XCTAssertEqual(counts[.shapes], 2)
        XCTAssertEqual(counts[.materials], 2)
        XCTAssertEqual(counts[.textures], 2)
        XCTAssertEqual(counts[.textureGraphs], 1)
        XCTAssertEqual(counts[.audio], 1)
        XCTAssertGreaterThanOrEqual(counts[.environments] ?? 0, 1)
        XCTAssertEqual(counts[.all], all.count)

        let matItem = try XCTUnwrap(all.first { $0.category == .materials && $0.name == "BrushedBrass" })
        XCTAssertEqual(matItem.usageCount, 1)
        let unusedMat = try XCTUnwrap(all.first { $0.category == .materials && $0.name == "CeramicGlaze" })
        XCTAssertEqual(unusedMat.usageCount, 0)

        // Filter and sort.
        let filtered = AssetBrowserIndex.filter(all, category: .materials, query: "brass", sort: .name)
        XCTAssertEqual(filtered.map(\.name), ["BrushedBrass"])

        let byUsage = AssetBrowserIndex.filter(all, category: .materials, query: "", sort: .usage)
        XCTAssertEqual(byUsage.map(\.name), ["BrushedBrass", "CeramicGlaze"])

        // Place in Scene at cursor3D + undo.
        editor.cursor3D = D3(4, 1, -2)
        let countBefore = editor.game.entities.count
        editor.placeAssetInScene("ArchColumn")
        XCTAssertEqual(editor.game.entities.count, countBefore + 1)
        XCTAssertEqual(editor.entity?.mesh, "ArchColumn")
        XCTAssertEqual(editor.entity?.position, D3(4, 1, -2))
        editor.undo()
        XCTAssertEqual(editor.game.entities.count, countBefore)

        // Assign material to selection + undo.
        editor.choose(.entity("Crate"))
        let ceramic = try XCTUnwrap(all.first { $0.name == "CeramicGlaze" })
        editor.performPrimaryAssetAction(ceramic)
        XCTAssertEqual(editor.game.entities["Crate"]?.visualMaterial, "CeramicGlaze")
        editor.undo()
        XCTAssertNil(editor.game.entities["Crate"]?.visualMaterial)
    }

    @MainActor
    func testOffscreenDarkThemeCaptures() async throws {
        let editor = try makeEditor()
        try populateRichAssets(in: editor)

        // Populate 3 color-tagged collections: one hidden, one locked, one soloed, one expanded.
        editor.createCollection(named: "Architecture", entities: ["Crate"], color: .orange)
        editor.createCollection(named: "Hero Cast", entities: ["Hero", "Sword"], color: .blue)
        editor.createCollection(named: "Lighting", entities: ["Lamp"], color: .purple)
        editor.setCollectionHidden("Architecture", true)
        editor.setCollectionLocked("Lighting", true)
        editor.setCollectionRenderHidden("Lighting", true)
        editor.toggleSoloCollection("Hero Cast")
        editor.collapsedCollections = ["Architecture"]
        editor.collapsed.remove("Hero")
        editor.choose(.entity("Hero"))

        // Pre-warm all Asset Browser thumbnails and material swatches before capture.
        let items = AssetBrowserIndex.items(in: editor.game, root: editor.root)
        for item in items {
            await editor.assetBrowserThumbnails.prepare(item: item, game: editor.game)
            if case .material = item.detail, let look = editor.game.visualMaterial(named: item.name) {
                let albedo = look.texture.flatMap(editor.game.texture)
                let key = MaterialStudio.key(look, albedo: albedo)
                await editor.materialStudio.prepare(key, name: item.name, look: look, albedo: albedo)
            }
        }

        let captureDir = ProcessInfo.processInfo.environment["MERIDIAN_CAPTURE_DIR"]
        func capture<V: View>(_ view: V, size: CGSize, file: String) throws {
            let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height).preferredColorScheme(.dark))
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = NSAppearance(named: .darkAqua)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            XCTAssertGreaterThanOrEqual(bitmap.pixelsWide, Int(size.width))
            XCTAssertGreaterThanOrEqual(bitmap.pixelsHigh, Int(size.height))
            if let captureDir, !captureDir.isEmpty {
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: captureDir).appendingPathComponent(file), options: .atomic)
            }
        }

        let browser = AssetBrowserPanel(editor: editor, fixedHeight: 420)
            .background(Ink.raised).foregroundStyle(Ink.text).tint(Ink.mint)
        try capture(browser, size: CGSize(width: 1280, height: 420), file: "asset-browser.png")

        let outliner = VStack(spacing: 0) {
            CollectionOutliner(editor: editor)
                .padding(.horizontal, 8).padding(.top, 8)
            Spacer()
        }.background(Ink.surface).foregroundStyle(Ink.text).tint(Ink.mint).font(.system(size: 12))
        try capture(outliner, size: CGSize(width: 320, height: 520), file: "collection-outliner.png")
    }

    @MainActor
    private func populateRichAssets(in editor: Editor) throws {
        // Shapes
        var column = ShapeRecipe(kind: "cylinder")
        column.radius = 0.35
        column.height = 2.4
        column.segments = 24
        try editor.game.modelShape(column, as: "ArchColumn")

        var torus = ShapeRecipe(kind: "torus")
        torus.radius = 0.65
        torus.thickness = 0.18
        torus.segments = 28
        try editor.game.modelShape(torus, as: "BrassRing")

        // Procedural textures
        var checker = [V4]()
        checker.reserveCapacity(64 * 64)
        for y in 0..<64 {
            for x in 0..<64 {
                let even = ((x / 8) + (y / 8)) % 2 == 0
                checker.append(even ? V4(0.18, 0.56, 0.52, 1) : V4(0.08, 0.18, 0.22, 1))
            }
        }
        editor.game.register(texture: try Texture2D(width: 64, height: 64, pixels: checker), as: "TealTile")

        var wood = [V4]()
        wood.reserveCapacity(64 * 64)
        for y in 0..<64 {
            for x in 0..<64 {
                let grain = 0.5 + 0.5 * sinf(Float(x) * 0.45 + sinf(Float(y) * 0.2) * 1.4)
                wood.append(V4(0.28 + 0.22 * grain, 0.16 + 0.12 * grain, 0.08 + 0.05 * grain, 1))
            }
        }
        editor.game.register(texture: try Texture2D(width: 64, height: 64, pixels: wood), as: "WarmOak")

        // Visual materials
        var brass = VisualMaterial()
        brass.color = V3(0.88, 0.68, 0.28)
        brass.metallic = 0.92
        brass.roughness = 0.24
        try editor.game.setVisualMaterial(brass, named: "BrushedBrass")

        var ceramic = VisualMaterial()
        ceramic.color = V3(0.26, 0.54, 0.72)
        ceramic.metallic = 0.0
        ceramic.roughness = 0.18
        ceramic.clearcoat = 0.85
        try editor.game.setVisualMaterial(ceramic, named: "CeramicGlaze")

        try editor.game.assignVisualMaterial("BrushedBrass", to: ["Hero"])

        // Texture graph on disk
        let stone = TextureGraphPreset.stone.makeGraph()
        _ = try TextureGraphEditorState.save(graph: stone, positions: nil, named: "CobbleStone", in: editor.root)

        // Optional rigged model + pose clip (uses bundled Courier.gltf).
        let courier = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/Models/Courier.gltf")
        if FileManager.default.fileExists(atPath: courier.path) {
            let model = try Model(data: Data(contentsOf: courier), baseURL: courier.deletingLastPathComponent())
            _ = editor.game.register(model: model, as: "Courier")
            try editor.game.setPoseClip(PoseClip(model: "Courier", duration: 60), named: "IdleBreath")
        }

        // Environment preset + audio clip
        try editor.game.storeEnvironment(as: "HarborDusk")
        let frames = (0..<4800).map { i -> V2 in
            let s = sinf(Float(i) * 0.08) * 0.4
            return V2(s, s)
        }
        editor.game.register(sound: try AudioClip(sampleRate: 48000, frames: frames), as: "Foghorn")
    }
}
#endif
