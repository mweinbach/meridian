import Foundation
@testable import Meridian
import XCTest

final class AssetLibraryTests: XCTestCase {
    private let files = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let source = "Props.scene.json"

    override func setUpWithError() throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try files.removeItem(at: root) }

    private func writeProp(radius: Float = 1, finish: Float = 0.4, path: String? = nil) throws {
        let library = Game(terrain: false)
        var shape = ShapeRecipe(kind: "cylinder")
        shape.radius = radius
        try library.modelShape(shape, as: "Post")
        var look = VisualMaterial()
        look.roughness = finish
        look.metallic = radius == 1 ? 0.1 : 0.8
        try library.setVisualMaterial(look, named: "Paint")
        var prop = Entity(id: "Bollard", mesh: "Post", position: D3(Double(radius), 0, 0))
        prop.visualMaterial = "Paint"
        prop.hidden = radius == 1 ? true : nil
        try library.upsert(prop)
        try library.upsert(Entity(id: "Other", position: .zero))
        try library.save().write(to: root.appendingPathComponent(path ?? source), options: .atomic)
    }

    func testTwoScenesRefreshExplicitlyAndMergeIndependentOverrides() throws {
        try writeProp()
        let a = Game(terrain: false), b = Game(terrain: false)
        let shared = try a.linkAsset(source: source, entity: "Bollard", as: "Port", assetRoot: root)
        let second = try b.linkAsset(source: source, entity: "Bollard", as: "Port", assetRoot: root)
        XCTAssertNotEqual(shared.id, second.id)
        XCTAssertEqual(shared.revision, second.revision)
        XCTAssertNil(a.entities["Other"])
        var local = try XCTUnwrap(a.entities["Port"])
        let mesh = local.mesh, material = try XCTUnwrap(local.visualMaterial)
        local.position = D3(12, 1, -4)
        local.yaw = 1.5
        local.hidden = false
        local.color = V3(0, 0, 1)
        try a.upsert(local)
        var paint = try XCTUnwrap(a.visualMaterials[material])
        paint.roughness = 0.25
        try a.setVisualMaterial(paint, named: material)
        let untouched = try b.save()
        let scene = root.appendingPathComponent("A.scene.json")
        try a.save().write(to: scene)
        let reopened = Game(terrain: false)
        try reopened.openScene(at: scene)

        try writeProp(radius: 2, finish: 0.9)
        let report = try reopened.assetLinkStatus("Port", assetRoot: root)
        XCTAssertEqual(report.state, .changed)
        XCTAssertTrue(report.overrides.contains("position"))
        XCTAssertTrue(report.overrides.contains("hidden"))
        let refreshed = try reopened.refreshAsset("Port", assetRoot: root)
        XCTAssertEqual(refreshed.id, shared.id)
        XCTAssertNotEqual(refreshed.revision, shared.revision)
        let result = try XCTUnwrap(reopened.entities["Port"])
        XCTAssertEqual(result.position, local.position)
        XCTAssertEqual(result.yaw, local.yaw)
        XCTAssertEqual(result.color, local.color)
        XCTAssertEqual(result.hidden, false)
        XCTAssertEqual(result.mesh, mesh)
        XCTAssertEqual(reopened.shapes[mesh]?.radius, 2)
        XCTAssertEqual(reopened.visualMaterials[material]?.roughness, 0.25)
        XCTAssertEqual(reopened.visualMaterials[material]?.metallic, 0.8)
        XCTAssertEqual(try reopened.assetLinkStatus("Port", assetRoot: root).state, .current)
        XCTAssertEqual(try b.save(), untouched)
        try b.refreshAsset("Port", assetRoot: root)
        XCTAssertEqual(b.entities["Port"]?.position, D3(2, 0, 0))
        XCTAssertNil(b.entities["Port"]?.hidden)
        XCTAssertEqual(b.visualMaterials.values.first?.roughness, 0.9)
        XCTAssertEqual(b.assetLinks["Port"]?.revision, refreshed.revision)
        let roundTrip = Game(terrain: false)
        try roundTrip.load(reopened.save(), assetRoot: root)
        XCTAssertEqual(roundTrip.assetLinks, reopened.assetLinks)
        XCTAssertEqual(roundTrip.entities["Port"], result)
    }

    func testDryRunConflictOfflineRelinkAndMakeUnique() throws {
        try writeProp()
        let game = Game(terrain: false)
        let link = try game.linkAsset(source: source, entity: "Bollard", as: "Left", assetRoot: root)
        try game.linkAsset(source: source, entity: "Bollard", as: "Right", assetRoot: root)
        let left = try XCTUnwrap(game.entities["Left"]?.mesh)
        let right = try XCTUnwrap(game.entities["Right"]?.mesh)
        XCTAssertNotEqual(left, right)
        try files.moveItem(at: root.appendingPathComponent(source), to: root.appendingPathComponent("Moved.scene.json"))
        let saved = try game.save()
        try game.load(saved, assetRoot: root)
        XCTAssertEqual(try game.assetLinkStatus("Left", assetRoot: root).state, .missing)
        XCTAssertThrowsError(try game.refreshAsset("Left", assetRoot: root))
        XCTAssertThrowsError(try game.relinkAsset("Left", source: "Moved.scene.json", entity: "Gone", assetRoot: root))
        XCTAssertEqual(try game.save(), saved)
        try game.makeAssetUnique("Right")
        XCTAssertNil(game.assetLinks["Right"])
        let replacement = try game.relinkAsset("Left", source: "Moved.scene.json", assetRoot: root)
        XCTAssertEqual(replacement.id, link.id)
        var recipe = try XCTUnwrap(game.shapes[left])
        recipe.radius = 0.75
        try game.modelShape(recipe, as: left)
        try writeProp(radius: 2, path: "Moved.scene.json")
        let dirty = try game.save()
        XCTAssertEqual(try game.assetLinkStatus("Left", assetRoot: root).state, .conflict)
        XCTAssertThrowsError(try game.refreshAsset("Left", assetRoot: root))
        XCTAssertEqual(try game.save(), dirty)
        try game.makeAssetUnique("Left")
        XCTAssertEqual(game.shapes[left]?.radius, 0.75)
        XCTAssertEqual(game.shapes[right]?.radius, 1)
        XCTAssertTrue(game.assetLinks.isEmpty)
        XCTAssertEqual(try Game.libraryEntities(source: "Moved.scene.json", assetRoot: root), ["Bollard", "Other"])
    }

    func testCycleAndInvalidPathCannotPublishPartialEdits() throws {
        try writeProp()
        let game = Game(terrain: false)
        let scene = root.appendingPathComponent(source)
        let before = try game.save()
        XCTAssertThrowsError(try game.linkAsset(source: source, entity: "Bollard", as: "Loop", assetRoot: root, scene: scene))
        XCTAssertThrowsError(try game.linkAsset(source: "../Props.scene.json", entity: "Bollard", as: "Escape", assetRoot: root))
        XCTAssertEqual(try game.save(), before)
        try game.linkAsset(source: source, entity: "Bollard", as: "Consumer", assetRoot: root)
        let child = root.appendingPathComponent("Child.scene.json")
        try game.save().write(to: child)
        let author = Game(terrain: false)
        try author.openScene(at: scene)
        XCTAssertThrowsError(try author.linkAsset(source: "Child.scene.json", entity: "Consumer", as: "Loop",
                                                  assetRoot: root, scene: scene)) {
            XCTAssertTrue(String(describing: $0).lowercased().contains("itself"))
        }
        XCTAssertNil(author.entities["Loop"])
        // Replacing the original on disk with a consumer forms a saved cycle.
        let cyclic = Game(terrain: false)
        try cyclic.linkAsset(source: source, entity: "Bollard", as: "Bollard", assetRoot: root)
        try cyclic.save().write(to: scene)
        let lastGood = try game.save()
        XCTAssertEqual(try game.assetLinkStatus("Consumer", assetRoot: root).state, .cycle)
        XCTAssertThrowsError(try game.refreshAsset("Consumer", assetRoot: root))
        XCTAssertEqual(try game.save(), lastGood)
    }

    func testLinkedShaderImagesArePrivateAndRefreshWithTheirSource() throws {
        let library = Game(terrain: false), game = Game(terrain: false)
        let tile = root.appendingPathComponent("tile.png")
        try HDRFrame.png(width: 1, height: 1, rgb: [255, 0, 0]).write(to: tile)
        try library.register(SceneAsset(kind: "texture", path: "tile.png"), as: "tile", assetRoot: root)
        try HDRFrame.png(width: 1, height: 1, rgb: [128, 128, 255]).write(to: root.appendingPathComponent("rain.png"))
        try library.register(SceneAsset(kind: "normal", path: "rain.png"), as: "rain", assetRoot: root)
        var look = VisualMaterial()
        look.shaderGraph = try ShaderGraph(nodes: [
            "coords": TextureNode("uv"),
            "paint": TextureNode("image", ["texture": "tile", "uv": "coords"]),
            "draft": TextureNode("image", ["texture": "tile"]),
            "wet": TextureNode("normalImage", ["texture": "rain", "uv": "coords"])
        ], outputs: ["color": "paint", "normal": "wet", "emission": "paint"], bakeSize: 64)
        try library.setVisualMaterial(look, named: "Paint")
        var prop = Entity(id: "Box", position: .zero)
        prop.visualMaterial = "Paint"
        try library.upsert(prop)
        try library.save().write(to: root.appendingPathComponent(source))

        try HDRFrame.png(width: 1, height: 1, rgb: [0, 0, 255]).write(to: root.appendingPathComponent("local.png"))
        try game.register(SceneAsset(kind: "texture", path: "local.png"), as: "tile", assetRoot: root)
        let link = try game.linkAsset(source: source, entity: "Box", as: "Copy", assetRoot: root)
        let key = link.id.uuidString + "/tile"
        XCTAssertEqual(Set(link.dependencies), ["tile.png", "rain.png"])
        let name = try XCTUnwrap(game.entities["Copy"]?.visualMaterial)
        let graph = try XCTUnwrap(game.visualMaterials[name]?.shaderGraph)
        let normalKey = link.id.uuidString + "/rain"
        XCTAssertEqual(graph.textureKeys, [key, normalKey])
        XCTAssertEqual(graph.normalKeys, [normalKey])
        XCTAssertEqual(graph.nodes["wet"]?.inputs["texture"], .text(normalKey))
        XCTAssertEqual(graph.bakeSize, 64)
        let before = try XCTUnwrap(game.draws(for: XCTUnwrap(game.entities["Copy"])).first)
        XCTAssertEqual(before.material.emitted(at: .zero), V3(1,0,0))
        XCTAssertNotNil(before.material.normalMap)
        XCTAssertEqual(graph.nodes["draft"]?.inputs["texture"], .text(key))
        XCTAssertEqual(graph.nodes["paint"]?.inputs["uv"], .text("coords"))
        XCTAssertEqual(game.texture(key)?.sample(.zero, lod: 0), V4(1, 0, 0, 1))
        try HDRFrame.png(width: 1, height: 1, rgb: [0, 255, 0]).write(to: tile)
        XCTAssertEqual(try game.assetLinkStatus("Copy", assetRoot: root).state, .changed)
        try game.refreshAsset("Copy", assetRoot: root)
        let after = try XCTUnwrap(game.draws(for: XCTUnwrap(game.entities["Copy"])).first)
        XCTAssertEqual(after.material.emitted(at: .zero), V3(0,1,0))
        let reopened = Game(terrain: false)
        try reopened.load(game.save(), assetRoot: root)
        XCTAssertEqual(reopened.texture(key)?.sample(.zero, lod: 0), V4(0, 1, 0, 1))
        XCTAssertEqual(reopened.texture("tile")?.sample(.zero, lod: 0), V4(0, 0, 1, 1))
    }

    func testProjectLibrarySidecarChangesAndOfflineBundle() throws {
        let art = root.appendingPathComponent("Art", isDirectory: true)
        let library = Game(terrain: false)
        let project = try GameProject.create(at: art, manifest: .init(name: "Art"), initial: library)
        let data = art.appendingPathComponent("positions.bin")
        func points(_ x: Float) throws {
            let vertices: [Float] = [0,0,0, x,0,0, 0,1,0]
            try vertices.withUnsafeBytes { try Data($0).write(to: data, options: .atomic) }
        }
        try points(1)
        let model = #"{"asset":{"version":"2.0"},"buffers":[{"uri":"positions.bin","byteLength":36}],"bufferViews":[{"buffer":0,"byteLength":36}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}],"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],"nodes":[{"mesh":0}],"scenes":[{"nodes":[0]}]}"#
        try Data(model.utf8).write(to: art.appendingPathComponent("Panel.gltf"))
        try library.register(SceneAsset(kind: "model", path: "Panel.gltf"), as: "Panel", assetRoot: art)
        try library.upsert(Entity(id: "Plate", mesh: "Panel", position: .zero))
        try library.save().write(to: project.sceneURL, options: .atomic)
        let game = Game(terrain: false)
        let first = try game.linkAsset(source: "Art", entity: "Plate", as: "Sign", assetRoot: root)
        let second = try game.linkAsset(source: "Art", entity: "Plate", as: "Spare", assetRoot: root)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.dependencies, ["Panel.gltf", "positions.bin"])
        let mesh = try XCTUnwrap(game.entities["Sign"]?.mesh)
        let other = try XCTUnwrap(game.entities["Spare"]?.mesh)
        let oldPath = try XCTUnwrap(game.meridianAssets[mesh]?.path)
        XCTAssertNotEqual(oldPath, game.meridianAssets[other]?.path)
        try game.makeAssetUnique("Spare")
        let checkpoint = try game.save()
        try points(2)
        XCTAssertEqual(try game.assetLinkStatus("Sign", assetRoot: root).state, .changed)
        try game.refreshAsset("Sign", assetRoot: root)
        XCTAssertNotEqual(game.meridianAssets[mesh]?.path, oldPath)
        XCTAssertNotEqual(game.assetLinks["Sign"]?.revision, first.revision)
        let updated = try game.save()
        try game.load(checkpoint, assetRoot: root)
        XCTAssertEqual(game.meridianAssets[mesh]?.path, oldPath)
        try game.load(updated, assetRoot: root)
        try files.removeItem(at: data)
        XCTAssertThrowsError(try game.refreshAsset("Sign", assetRoot: root))
        XCTAssertEqual(try game.save(), updated)
        try files.removeItem(at: art)
        let output = root.appendingPathComponent("Portable")
        try game.bundle(assetRoot: root, to: output)
        let bundled = Game()
        try bundled.openScene(at: output.appendingPathComponent("main.scene.json"))
        XCTAssertTrue(bundled.assetLinks.isEmpty)
        XCTAssertEqual(bundled.model(mesh)?.parts.first?.mesh.indices.count, 3)
        XCTAssertEqual(bundled.model(other)?.parts.first?.mesh.indices.count, 3)
        XCTAssertEqual(game.assetLinks["Sign"]?.id, first.id)
    }
}
