import XCTest
@testable import Meridian

final class MaterialOverrideTests: XCTestCase {
    /// The resolution rule before `materialOverrides` existed.
    private func legacy(_ entity: Entity, _ library: [String: VisualMaterial]) -> Entity {
        guard let key = entity.visualMaterial, let m = VisualMaterial.named(key, library: library) else { return entity }
        var e = entity
        e.color = m.color * entity.color
        e.emission = m.emission + entity.emission
        if entity.metallic == 0 { e.metallic = m.metallic }
        if entity.roughness == 0.7 { e.roughness = m.roughness }
        e.texture = entity.texture ?? m.texture
        e.normalMap = entity.normalMap ?? m.normalMap
        e.orm = entity.orm ?? m.orm
        e.shading = entity.shading ?? m.shading
        e.alphaCutoff = entity.alphaCutoff ?? m.alphaCutoff
        e.uv = entity.uv ?? m.uv
        e.physicalMaterial = entity.physicalMaterial ?? m.physicalMaterial
        return e
    }

    func testPinnedFieldsOverrideAtTheirNeutralValues() throws {
        let g = Game(terrain: false)
        var bolt = Entity(id: "Bolt", position: .zero)
        bolt.visualMaterial = "steel"
        try g.upsert(bolt)
        XCTAssertEqual(g.appearance(of: g.entities["Bolt"]!).metallic, 1)
        bolt.pin("metallic", true)
        bolt.pin("roughness", true)
        try g.upsert(bolt)
        let look = g.appearance(of: g.entities["Bolt"]!)
        XCTAssertEqual(look.metallic, 0)
        XCTAssertEqual(look.roughness, 0.7)
        XCTAssertEqual(g.draws(for: g.entities["Bolt"]!).first?.material.metallic, 0)
        XCTAssertEqual(bolt.materialOverrides, ["metallic", "roughness"])

        let saved = try g.save()
        XCTAssertTrue(String(decoding: saved, as: UTF8.self).contains(#""materialOverrides":["metallic","roughness"]"#))
        let reloaded = Game(terrain: false)
        try reloaded.load(saved)
        XCTAssertEqual(reloaded.appearance(of: reloaded.entities["Bolt"]!).metallic, 0)
        XCTAssertEqual(try reloaded.save(), saved)

        bolt.pin("metallic", false)
        bolt.pin("roughness", false)
        XCTAssertNil(bolt.materialOverrides)
        bolt.pin("color", true)
        XCTAssertNil(bolt.materialOverrides, "Only fields with an inherit sentinel can be pinned")
    }

    func testInvalidPinsAreRejectedAndCaptureClearsThem() throws {
        let g = Game(terrain: false)
        for fields in [["color"], ["roughness", "metallic"], ["metallic", "metallic"], []] {
            var e = Entity(id: "Odd", position: .zero)
            e.materialOverrides = fields
            XCTAssertThrowsError(try g.upsert(e), "\(fields)")
        }
        var lamp = Entity(id: "Lamp", position: .zero, metallic: 0, roughness: 0.7)
        lamp.visualMaterial = "gold"
        lamp.pin("metallic", true)
        try g.upsert(lamp)
        try g.assignVisualMaterial("gold", to: ["Lamp"], keepOverrides: false)
        XCTAssertNil(g.entities["Lamp"]?.materialOverrides)
        XCTAssertEqual(g.appearance(of: g.entities["Lamp"]!).metallic, 1)
        lamp = g.entities["Lamp"]!
        lamp.pin("metallic", true)
        try g.upsert(lamp)
        try g.extractVisualMaterial(from: "Lamp", as: "Matte gold")
        XCTAssertNil(g.entities["Lamp"]?.materialOverrides)
        XCTAssertEqual(g.visualMaterials["Matte gold"]?.metallic, 0)
        XCTAssertEqual(g.appearance(of: g.entities["Lamp"]!).metallic, 0)
    }

    /// Every example scene keeps its look under the new rule: the top-level
    /// examples load and save without the new key, and
    /// every object in every example, bound to a material, resolves exactly
    /// as the old rule did. Level files are decoded rather than opened, since
    /// opening them solves vibration modes, which is slow in debug builds.
    func testExampleScenesResolveAsBefore() throws {
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples")
        let fm = FileManager.default
        let top = try fm.contentsOfDirectory(at: examples, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(".scene.json") }
        var scenes = top
        for project in ["Breakwater", "Sluice"] {
            let levels = examples.appendingPathComponent(project).appendingPathComponent("Levels")
            scenes += try fm.contentsOfDirectory(at: levels, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        }
        XCTAssertGreaterThanOrEqual(scenes.count, 12)
        for url in top.sorted(by: { $0.path < $1.path }) {
            let g = Game(terrain: false)
            try g.openScene(at: url)
            let first = try g.save()
            XCTAssertFalse(String(decoding: first, as: UTF8.self).contains("materialOverrides"), url.lastPathComponent)
            XCTAssertEqual(g.presentedVisualMaterials, g.visualMaterials)
            XCTAssertEqual(try g.save(), first, url.lastPathComponent)
            for entity in g.entities.values {
                XCTAssertEqual(g.appearance(of: entity), legacy(entity, g.visualMaterials), "\(url.lastPathComponent) \(entity.id)")
            }
        }
        struct Entities: Decodable { let entities: [Entity] }
        let library = ["Shared": VisualMaterial(color: V3(0.4, 0.5, 0.6), emission: V3(0.1, 0, 0), metallic: 0.8, roughness: 0.25)]
        var checked = 0
        for url in scenes.sorted(by: { $0.path < $1.path }) {
            let data = try Data(contentsOf: url)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("materialOverrides"), url.lastPathComponent)
            for entity in try JSONDecoder().decode(Entities.self, from: data).entities {
                var bound = entity
                bound.visualMaterial = "Shared"
                XCTAssertEqual(VisualMaterial.resolve(bound, library: library), legacy(bound, library),
                               "\(url.lastPathComponent) \(entity.id)")
                bound.visualMaterial = "steel"
                XCTAssertEqual(VisualMaterial.resolve(bound, library: [:]), legacy(bound, [:]))
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 100)
    }
}
