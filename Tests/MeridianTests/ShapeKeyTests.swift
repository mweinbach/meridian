import XCTest
@testable import Meridian

final class ShapeKeyTests: XCTestCase {
    /// Widens the tube above the elbow by a fifth.
    private let bulge = ShapeKeySource.edits([PolyEdit(kind: "transform", select: PolySelector(
        kind: "box", element: .vertex, low: V3(-1, 1.3, -1), high: V3(1, 3, 1)), scale: V3(1.2, 1, 1.2), pivot: .zero)])

    private func positions(_ game: Game, _ id: String = "hero") throws -> [V3] { try RigFixture.posed(game, id).map(\.position) }

    /// A key's normals are those of the displaced surface, so shading stays
    /// smooth across render vertices that a UV seam split.
    func testKeyNormalsMatchTheSameSurfaceModelledDirectly() throws {
        var swell = PolyEdit(kind: "transform", select: PolySelector(kind: "nearest", element: .vertex, point: V3(0, 0.5, 0.2)), offset: V3(0, 0, 0.08))
        swell.radius = 0.4
        let game = try RigFixture.game(edits: [PolyEdit(kind: "subdivide")])
        try game.setShapeKey("swell", on: "arm", from: .edits([swell]))
        try game.setShapeKeyValue("swell", 1, on: "arm", entity: "hero")
        let keyed = try RigFixture.posed(game)
        try game.modelShape(RigFixture.tube(edits: [swell, PolyEdit(kind: "subdivide")]), as: "direct")
        let direct = try XCTUnwrap(game.mesh("direct")).vertices
        XCTAssertEqual(keyed.count, direct.count)
        var worst: Float = 1, moved: Float = 0
        let rest = try XCTUnwrap(game.model("arm")).parts[0].mesh.vertices
        for i in keyed.indices {
            XCTAssertLessThan(length(keyed[i].position - direct[i].position), 1e-5)
            worst = min(worst, dot(normalized(keyed[i].normal), direct[i].normal))
            moved = max(moved, length(keyed[i].position - rest[i].position))
        }
        XCTAssertGreaterThan(moved, 0.05)
        XCTAssertGreaterThan(worst, cosf(2 * Float.pi / 180), "worst normal is \(acosf(min(worst, 1)) * 180 / .pi)° off")
    }

    func testKeysDisplaceTheCageBeforeSkinning() throws {
        let game = try RigFixture.game()
        let rest = try positions(game)
        try game.setShapeKey("bulge", on: "arm", from: bulge)
        XCTAssertEqual(game.model("arm")?.shapeKeyNames, ["bulge"])
        // At its resting value of zero nothing moves.
        XCTAssertEqual(try positions(game), rest)
        try game.setShapeKeyValue("bulge", 1, on: "arm", entity: "hero")
        let wide = try positions(game)
        for (a, b) in zip(rest, wide) {
            let expected = a.y >= 1.3 ? V3(a.x * 1.2, a.y, a.z * 1.2) : a
            XCTAssertLessThan(length(b - expected), 1e-5)
        }
        // Bent a quarter turn, the displacement turns with the forearm: it was applied first.
        try game.setPoseClip(PoseClip(model: "arm", duration: 1, joints: [JointCurves(joint: "lower", rotation: [0, Double.pi / 2, 0].map {
            Curve(keys: [CurveKey(tick: 0, value: $0, interpolation: .linear)])
        })]), named: "Quarter")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Quarter"
        try game.upsert(hero)
        let bentWide = try positions(game)
        hero.shapeKeys = nil
        try game.upsert(hero)
        let bent = try positions(game)
        var checked = 0
        for i in rest.indices where rest[i].y >= 1.3 {
            let offset = wide[i] - rest[i], turned = bentWide[i] - bent[i]
            XCTAssertEqual(length(turned), length(offset), accuracy: 1e-5)
            // A pitch of 90° about X carries Z onto Y or its opposite and leaves X alone.
            XCTAssertEqual(turned.x, offset.x, accuracy: 1e-5)
            XCTAssertEqual(abs(turned.y), abs(offset.z), accuracy: 1e-5)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 50)
    }

    func testKeysFromShapesRelativeKeysAndEditing() throws {
        let game = try RigFixture.game()
        try game.modelShape(RigFixture.tube(radius: 0.3), as: "fat")
        try game.setShapeKey("fat", on: "arm", from: .shape("fat"))
        try game.setShapeKey("bulge", on: "arm", from: bulge, relativeTo: .some("fat"))
        let binding = try XCTUnwrap(game.bindings["arm"])
        XCTAssertEqual(binding.keys?.map(\.name), ["fat", "bulge"])
        // The fat tube moves every ring vertex 0.1 m outward; the caps' centres stay.
        XCTAssertEqual(binding.keys?[0].offsets.map { length($0) }.max() ?? 0, 0.1, accuracy: 1e-5)
        let cage = try game.bindingCage("arm")
        let delta = binding.delta(of: binding.keys![1])
        for (v, p) in cage.positions.enumerated() where p.y < 1.3 && length(V3(p.x, 0, p.z)) > 0.1 {
            XCTAssertEqual(length(delta[v]), 0.1, accuracy: 1e-5)
        }

        try game.moveShapeKey("bulge", to: 0, on: "arm")
        XCTAssertEqual(game.model("arm")?.shapeKeyNames, ["bulge", "fat"])
        XCTAssertThrowsError(try game.moveShapeKey("bulge", to: 2, on: "arm"))
        // A key others are measured from cannot go, nor can keys be relative in chains.
        XCTAssertThrowsError(try game.removeShapeKey("fat", on: "arm"))
        XCTAssertThrowsError(try game.setShapeKey("fat", on: "arm", relativeTo: .some("bulge")))
        try game.setShapeKey("bulge", on: "arm", relativeTo: .some(nil))
        try game.removeShapeKey("fat", on: "arm")
        XCTAssertEqual(game.bindings["arm"]?.keys?.map(\.name), ["bulge"])

        // Values stay within the key's range, which may be widened to ±10.
        XCTAssertThrowsError(try game.setShapeKeyValue("bulge", 1.5, on: "arm"))
        XCTAssertThrowsError(try game.setShapeKeyValue("bulge", 1.5, on: "arm", entity: "hero"))
        try game.setShapeKey("bulge", on: "arm", range: -1...2)
        try game.setShapeKeyValue("bulge", 1.5, on: "arm", entity: "hero")
        XCTAssertThrowsError(try game.setShapeKey("bulge", on: "arm", range: 0...11))
        XCTAssertThrowsError(try game.setShapeKeyValue("nope", 1, on: "arm", entity: "hero"))
        XCTAssertThrowsError(try game.setShapeKey("new", on: "arm"))
        XCTAssertThrowsError(try game.setShapeKey("cut", on: "arm", from: .edits([PolyEdit(kind: "subdivide")])))
        XCTAssertThrowsError(try game.setShapeKey("thin", on: "arm", from: .shape("nope")))
        // A key an entity sets cannot be removed from under it.
        XCTAssertThrowsError(try game.removeShapeKey("bulge", on: "arm"))

        // Mirroring a one-sided key gives the other side.
        let side = ShapeKeySource.edits([PolyEdit(kind: "transform", select: PolySelector(
            kind: "box", element: .vertex, low: V3(0.05, 0.9, -1), high: V3(1, 1.1, 1)), offset: V3(0.1, 0, 0))])
        try game.setShapeKey("knob.L", on: "arm", from: side)
        XCTAssertEqual(try game.mirrorShapeKey("knob.L", on: "arm", as: "knob.R"), 0)
        let keys = try XCTUnwrap(game.bindings["arm"]?.keys)
        let left = try XCTUnwrap(keys.first { $0.name == "knob.L" }), right = try XCTUnwrap(keys.first { $0.name == "knob.R" })
        XCTAssertEqual(left.vertices.count, right.vertices.count)
        XCTAssertTrue(right.vertices.allSatisfy { cage.positions[$0].x < -0.05 })
        XCTAssertTrue(right.offsets.allSatisfy { length($0 - V3(-0.1, 0, 0)) < 1e-6 })
    }

    func testTracksAndClipsAnimateKeysAndRenameFollows() throws {
        let game = try RigFixture.game()
        try game.setShapeKey("bulge", on: "arm", from: bulge)
        let rest = try positions(game)
        let track = PropertyTrack(target: .entity("hero"), path: "shapeKey.bulge", keys: [(0, [0]), (60, [1])])
        let shot = Cutscene(duration: 61, cameras: [CameraKey(tick: 0, position: D3(0, 1, 6))], tracks: [track])
        // A track needs the entity to carry the key.
        XCTAssertThrowsError(try game.setCutscene(shot, named: "grow")) { XCTAssertTrue("\($0)".contains("shape key 'bulge'"), "\($0)") }
        try game.setShapeKeyValue("bulge", 0, on: "arm", entity: "hero")
        XCTAssertEqual(game.animatableValues(of: .entity("hero"))?.last?.property.path, "shapeKey.bulge")
        try game.setCutscene(shot, named: "grow")
        try game.playCutscene("grow")
        try game.seekCutscene(to: 30)
        let half = try positions(game)
        let top = try XCTUnwrap(rest.indices.first { rest[$0].y > 1.9 && abs(rest[$0].x - 0.2) < 1e-4 })
        XCTAssertEqual(half[top].x, 0.22, accuracy: 1e-5)
        try game.seekCutscene(to: 60)
        XCTAssertEqual(try positions(game)[top].x, 0.24, accuracy: 1e-5)

        try game.renameShapeKey("bulge", to: "swell", on: "arm")
        XCTAssertEqual(game.cutscenes["grow"]?.tracks?[0].path, "shapeKey.swell")
        XCTAssertEqual(game.entities["hero"]?.shapeKeys, ["swell": 0])
        XCTAssertEqual(game.model("arm")?.shapeKeyNames, ["swell"])
        XCTAssertEqual(try positions(game)[top].x, 0.24, accuracy: 1e-5)
        game.stopCutscene()
        try game.setCutscene(nil, named: "grow")

        // A pose clip's morph curve drives the same target by index.
        try game.setShapeKeyValue("swell", nil, on: "arm", entity: "hero")
        let curve = Curve(keys: [CurveKey(tick: 0, value: 0, interpolation: .linear), CurveKey(tick: 60, value: 1, interpolation: .linear)])
        try game.setPoseClip(PoseClip(model: "arm", duration: 60, morphs: [MorphCurve(node: "arm", target: 0, curve: curve)]), named: "Swell")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Swell"
        try game.upsert(hero)
        game.step(Input(), ticks: 30)
        XCTAssertEqual(try positions(game)[top].x, 0.22, accuracy: 1e-4)

        // Saved, loaded and forked scenes agree, and unused scenes do not mention keys.
        try game.setShapeKeyValue("swell", 0.25, on: "arm", entity: "hero")
        let saved = try game.save()
        let copy = Game(terrain: false)
        try copy.load(saved, assetRoot: FileManager.default.temporaryDirectory)
        XCTAssertEqual(try copy.save(), saved)
        XCTAssertEqual(try positions(copy), try positions(game))
        XCTAssertEqual(try positions(try game.fork()), try positions(game))
        XCTAssertFalse(String(decoding: try RigFixture.game().save(), as: UTF8.self).contains("shapeKeys"))
    }

    func testBoundShapesExportToGLBAndUSD() throws {
        let game = try RigFixture.game()
        try game.setShapeKey("bulge", on: "arm", from: bulge)
        try game.setPoseClip(RigFixture.bend(), named: "Bend")
        let glb = try game.exportAnimatedModel("arm", assetRoot: FileManager.default.temporaryDirectory)
        let imported = try Model(data: glb, baseURL: FileManager.default.temporaryDirectory)
        XCTAssertEqual(imported.animations, ["Bend"])
        XCTAssertEqual(imported.shapeKeyNames, ["bulge"])
        XCTAssertEqual(imported.scene?.rig?.links.map(\.name), ["upper", "lower"])
        // The round-tripped model poses and morphs like the bound one.
        game.register(model: imported, as: "copy")
        try game.upsert(Entity(id: "twin", mesh: "copy", position: .zero, animation: "Bend"))
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Bend"
        try game.upsert(hero)
        for id in ["hero", "twin"] {
            var entity = try XCTUnwrap(game.entities[id])
            entity.shapeKeys = ["bulge": 0.75]
            try game.upsert(entity)
        }
        game.step(Input(), ticks: 40)
        let bound = try positions(game), twin = try positions(game, "twin")
        XCTAssertEqual(bound.count, twin.count)
        for (a, b) in zip(bound, twin) { XCTAssertLessThan(length(a - b), 1e-5) }

        var options = USDExportOptions()
        options.start = 0; options.end = 60; options.frameRate = 30; options.skeletons = true
        let text = try game.exportUSD(options).layer
        let stage = try USDParser.parse(Data(text.utf8))
        let root = try XCTUnwrap(stage.index["/World/hero"])
        XCTAssertEqual(root.type, "SkelRoot")
        let skeleton = try XCTUnwrap(root.children.first { $0.type == "Skeleton" })
        XCTAssertEqual(skeleton.attributes["joints"]?.value?.items.count, 2)
        XCTAssertTrue(text.contains("primvars:skel:jointIndices") && text.contains("BlendShape"))
        XCTAssertNotNil(skeleton.children.first { $0.type == "SkelAnimation" })
    }
}
