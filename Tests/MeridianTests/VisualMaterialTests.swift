import XCTest
@testable import Meridian

final class VisualMaterialTests: XCTestCase {
    private func game() throws -> Game {
        let g = Game(seed: 5, terrain: false)
        g.register(texture: try Texture2D(width: 2, height: 1, pixels: [V4(1, 0, 0, 1), V4(0, 0, 1, 1)]), as: "paint")
        g.register(texture: try Texture2D(width: 1, height: 1, pixels: [V4(1, 0.5, 0.25, 1)]), as: "grime")
        return g
    }

    private func material(_ g: Game, _ id: String) throws -> Material {
        let entity = try XCTUnwrap(g.entities[id])
        return try XCTUnwrap(g.draws(for: entity).first?.material)
    }

    func testLibraryEditUpdatesEveryUserAndInlineFieldsOverride() throws {
        let g = try game()
        try g.setVisualMaterial(VisualMaterial(color: V3(0.2, 0.4, 0.6), metallic: 1, roughness: 0.3, texture: "paint"), named: "Paint")
        for id in ["a", "b"] {
            var e = Entity(id: id, position: D3(Double(id == "a" ? 0 : 3), 0, 0))
            e.visualMaterial = "Paint"
            try g.upsert(e)
        }
        var tinted = try XCTUnwrap(g.entities["b"])
        tinted.color = V3(0.5, 1, 1)
        tinted.roughness = 0.9
        try g.upsert(tinted)
        let a = try material(g, "a"), b = try material(g, "b")
        XCTAssertEqual(a.color, V3(0.2, 0.4, 0.6))
        XCTAssertEqual(a.metallic, 1)
        XCTAssertEqual(a.roughness, 0.3)
        XCTAssertTrue(a.albedo === g.texture("paint"))
        XCTAssertEqual(b.color, V3(0.1, 0.4, 0.6))
        XCTAssertEqual(b.roughness, 0.9)
        try g.setVisualMaterial(VisualMaterial(color: V3(1, 1, 0), roughness: 0.5), named: "Paint")
        XCTAssertEqual(try material(g, "a").color, V3(1, 1, 0))
        XCTAssertNil(try material(g, "a").albedo)
        XCTAssertEqual(try material(g, "b").color, V3(0.5, 1, 0))
        let scene = g.scene(indirect: false)
        XCTAssertTrue(scene.draws.contains { $0.material.color == V3(1, 1, 0) && $0.material.roughness == 0.5 })
    }

    func testResolutionPrecedenceForEveryField() {
        let mapping = UVMapping(projection: .box, scale: V2(2, 2))
        let library = ["Base": VisualMaterial(color: V3(0.5, 0.5, 0.5), emission: V3(1, 0, 0), metallic: 0.8, roughness: 0.2,
                                              texture: "t", normalMap: "n", orm: "o", shading: .fabric, alphaCutoff: 0.3,
                                              uv: mapping, physicalMaterial: "wood")]
        var e = Entity(id: "e", position: .zero)
        e.visualMaterial = "Base"
        var r = VisualMaterial.resolve(e, library: library)
        XCTAssertEqual(r.color, V3(0.5, 0.5, 0.5))
        XCTAssertEqual(r.emission, V3(1, 0, 0))
        XCTAssertEqual([r.metallic, r.roughness, r.alphaCutoff], [0.8, 0.2, 0.3])
        XCTAssertEqual([r.texture, r.normalMap, r.orm, r.physicalMaterial], ["t", "n", "o", "wood"])
        XCTAssertEqual(r.shading, .fabric)
        XCTAssertEqual(r.uv, mapping)
        e.color = V3(2, 1, 0)
        e.emission = V3(0, 1, 0)
        e.metallic = 0.1
        e.roughness = 0.6
        e.texture = "own"
        e.shading = .glass
        e.alphaCutoff = 0
        e.uv = UVMapping()
        e.physicalMaterial = "metal"
        r = VisualMaterial.resolve(e, library: library)
        XCTAssertEqual(r.color, V3(1, 0.5, 0))
        XCTAssertEqual(r.emission, V3(1, 1, 0))
        XCTAssertEqual([r.metallic, r.roughness, r.alphaCutoff], [0.1, 0.6, 0])
        XCTAssertEqual([r.texture, r.normalMap, r.physicalMaterial], ["own", "n", "metal"])
        XCTAssertEqual(r.shading, .glass)
        XCTAssertEqual(r.uv, UVMapping())
        e.visualMaterial = "steel"
        XCTAssertEqual(VisualMaterial.resolve(e, library: [:]).physicalMaterial, "metal")
        e.visualMaterial = "unknown"
        XCTAssertEqual(VisualMaterial.resolve(e, library: library), e)
    }

    func testLibrarySavesLoadsAndLeavesOldScenesByteIdentical() throws {
        let g = try game()
        try g.upsert(Entity(id: "plain", position: .zero))
        let plain = String(decoding: try g.save(), as: UTF8.self)
        XCTAssertFalse(plain.contains("visualMaterial"))
        try g.setVisualMaterial(VisualMaterial(color: V3(0.3, 0.3, 0.3), texture: "paint", shading: .foliage, alphaCutoff: 0.5), named: "Leaf")
        var leaf = Entity(id: "leaf", position: D3(2, 0, 0))
        leaf.visualMaterial = "Leaf"
        try g.upsert(leaf)
        let data = try g.save()
        let copy = Game(seed: 5, terrain: false)
        copy.register(texture: try XCTUnwrap(g.texture("paint")), as: "paint")
        copy.register(texture: try XCTUnwrap(g.texture("grime")), as: "grime")
        try copy.load(data)
        XCTAssertEqual(copy.visualMaterials, g.visualMaterials)
        XCTAssertEqual(copy.entities["leaf"]?.visualMaterial, "Leaf")
        XCTAssertEqual(try material(copy, "leaf").kind, .foliage)
        XCTAssertEqual(try material(copy, "leaf").alphaCutoff, 0.5)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["visualMaterials"] = nil
        XCTAssertThrowsError(try Game(seed: 5, terrain: false).load(JSONSerialization.data(withJSONObject: json)))
    }

    func testDeleteRejectedWhileReferencedAndRenameRebindsUsers() throws {
        let g = try game()
        try g.setVisualMaterial(VisualMaterial(color: V3(0.1, 0.2, 0.3)), named: "Old")
        var e = Entity(id: "e", position: .zero)
        e.visualMaterial = "Old"
        try g.upsert(e)
        XCTAssertThrowsError(try g.setVisualMaterial(nil, named: "Old"))
        XCTAssertThrowsError(try g.setVisualMaterial(VisualMaterial(), named: "steel"), "Presets are reserved")
        XCTAssertThrowsError(try g.setVisualMaterial(VisualMaterial(texture: "missing"), named: "Bad"))
        XCTAssertThrowsError(try g.setVisualMaterial(VisualMaterial(metallic: 2), named: "Bad"))
        try g.renameVisualMaterial("Old", to: "New")
        XCTAssertEqual(g.entities["e"]?.visualMaterial, "New")
        XCTAssertEqual(g.visualMaterialUsers("New"), ["e"])
        XCTAssertNil(g.visualMaterials["Old"])
        e.visualMaterial = "Gone"
        XCTAssertThrowsError(try g.upsert(e))
        try g.assignVisualMaterial(nil, to: ["e"])
        try g.setVisualMaterial(nil, named: "New")
        XCTAssertTrue(g.visualMaterials.isEmpty)
    }

    func testPhysicalLinkDerivesMassAndFollowsLibraryEdits() throws {
        let g = try game()
        try g.setVisualMaterial(VisualMaterial(color: V3(0.5, 0.5, 0.5), physicalMaterial: "metal"), named: "Iron")
        var block = Entity(id: "block", position: D3(0, 1, 0), body: Body(solidFraction: 1))
        block.visualMaterial = "Iron"
        try g.upsert(block)
        XCTAssertEqual(g.physicalMaterialName(of: try XCTUnwrap(g.entities["block"])), "metal")
        XCTAssertEqual(try XCTUnwrap(g.entities["block"]?.body?.mass), 7850, accuracy: 0.01)
        try g.setVisualMaterial(VisualMaterial(color: V3(0.5, 0.5, 0.5), physicalMaterial: "wood"), named: "Iron")
        XCTAssertEqual(try XCTUnwrap(g.entities["block"]?.body?.mass), 680, accuracy: 0.01)
    }

    func testExtractKeepsTheRenderedLookAndNeutralizesTheEntity() throws {
        let g = try game()
        var e = Entity(id: "e", position: .zero, color: V3(0.3, 0.6, 0.9), emission: V3(0.5, 0, 0), metallic: 0.4,
                       roughness: 0.2, texture: "paint", orm: "grime", shading: .fabric, alphaCutoff: 0.25)
        e.uv = UVMapping(projection: .planar)
        try g.upsert(e)
        let before = try material(g, "e")
        let extracted = try g.extractVisualMaterial(from: "e", as: "Cloth")
        XCTAssertEqual(extracted.texture, "paint")
        XCTAssertEqual(extracted.orm, "grime")
        XCTAssertEqual(extracted.uv?.projection, .planar)
        let entity = try XCTUnwrap(g.entities["e"])
        XCTAssertEqual(entity.visualMaterial, "Cloth")
        XCTAssertNil(entity.texture)
        XCTAssertEqual(entity.color, V3(repeating: 1))
        let after = try material(g, "e")
        XCTAssertEqual(after.color, before.color)
        XCTAssertEqual(after.emission, before.emission)
        XCTAssertEqual([after.metallic, after.roughness, after.alphaCutoff], [before.metallic, before.roughness, before.alphaCutoff])
        XCTAssertEqual(after.kind, before.kind)
        XCTAssertEqual(g.draws(for: entity).first?.mesh.vertices.map(\.uv), g.draws(for: e).first?.mesh.vertices.map(\.uv))
    }

    func testGLBExportAndFootstepsUseTheResolvedLook() throws {
        let g = try game()
        var e = Entity(id: "e", position: .zero)
        e.visualMaterial = "gold"
        try g.upsert(e)
        let model = try Model(data: g.exportGLB(entity: "e"), baseURL: FileManager.default.temporaryDirectory)
        let part = try XCTUnwrap(model.parts.first?.material)
        XCTAssertEqual(part.metallic, 1)
        XCTAssertEqual(part.color.x, 1, accuracy: 1e-6)
        XCTAssertEqual(g.physicalMaterialName(of: e), "metal")
        XCTAssertEqual(g.surfaceMaterial(of: e, part: nil), .metal)
    }
}
