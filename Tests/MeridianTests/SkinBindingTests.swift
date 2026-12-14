import XCTest
@testable import Meridian

final class SkinBindingTests: XCTestCase {
    /// The same tube skinned by a glTF document written here, so the
    /// comparison does not lean on the engine's own writer.
    private func handBuilt(_ rest: Mesh) throws -> Model {
        typealias Object = [String: Any]
        var bytes = Data(), views: [Object] = [], accessors: [Object] = []
        func add<T>(_ values: [T], _ type: String, _ component: Int, count: Int) -> Int {
            while bytes.count % 4 != 0 { bytes.append(0) }
            let data = values.withUnsafeBytes { Data($0) }
            views.append(["buffer": 0, "byteOffset": bytes.count, "byteLength": data.count])
            bytes += data
            accessors.append(["bufferView": views.count - 1, "count": count, "type": type, "componentType": component])
            return accessors.count - 1
        }
        let n = rest.vertices.count
        let position = add(rest.vertices.flatMap { [$0.position.x, $0.position.y, $0.position.z] }, "VEC3", 5126, count: n)
        let normal = add(rest.vertices.flatMap { [$0.normal.x, $0.normal.y, $0.normal.z] }, "VEC3", 5126, count: n)
        let weights = add(rest.vertices.flatMap { v -> [Float] in
            let w = RigFixture.lowerWeight(v.position)
            return w >= 0.5 ? [w, 1 - w, 0, 0] : [1 - w, w, 0, 0]
        }, "VEC4", 5126, count: n)
        let joints = add(rest.vertices.flatMap { v -> [UInt8] in RigFixture.lowerWeight(v.position) >= 0.5 ? [1, 0, 0, 0] : [0, 1, 0, 0] },
                         "VEC4", 5121, count: n)
        let indices = add(rest.indices, "SCALAR", 5125, count: rest.indices.count)
        let bind = add([Float]([1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1,  1,0,0,0, 0,1,0,0, 0,0,1,0, 0,-1,0,1]), "MAT4", 5126, count: 2)
        let primitive: Object = ["attributes": ["POSITION": position, "NORMAL": normal, "WEIGHTS_0": weights, "JOINTS_0": joints],
                                 "indices": indices]
        let nodes: [Object] = [["mesh": 0, "skin": 0, "name": "skin"], ["name": "upper", "children": [2]],
                               ["name": "lower", "translation": [0, 1, 0]]]
        let uri = "data:application/octet-stream;base64," + bytes.base64EncodedString()
        let document: Object = ["asset": ["version": "2.0"], "scene": 0, "scenes": [["nodes": [0, 1]]], "nodes": nodes,
                                "skins": [["joints": [1, 2], "inverseBindMatrices": bind] as Object],
                                "meshes": [["primitives": [primitive]]], "accessors": accessors, "bufferViews": views,
                                "buffers": [["uri": uri, "byteLength": bytes.count] as Object]]
        return try Model(data: JSONSerialization.data(withJSONObject: document), baseURL: FileManager.default.temporaryDirectory)
    }

    func testBoundShapePosesLikeAnEquivalentSkinnedModel() throws {
        let game = try RigFixture.game()
        let rest = try XCTUnwrap(game.model("arm")).parts[0].mesh
        XCTAssertEqual(game.model("arm")?.scene?.rig?.links.map(\.name), ["upper", "lower"])
        game.register(model: try handBuilt(rest), as: "hand")
        try game.upsert(Entity(id: "twin", mesh: "hand", position: .zero))
        try game.setPoseClip(RigFixture.bend(), named: "Bend")
        try game.setPoseClip(RigFixture.bend("hand"), named: "HandBend")
        for (id, clip) in [("hero", "Bend"), ("twin", "HandBend")] {
            var entity = try XCTUnwrap(game.entities[id])
            entity.animation = clip
            try game.upsert(entity)
        }
        game.step(Input(), ticks: 45)
        let bound = try RigFixture.posed(game), twin = try RigFixture.posed(game, "twin")
        XCTAssertEqual(bound.count, twin.count)
        var moved: Float = 0
        for i in bound.indices {
            XCTAssertLessThan(length(bound[i].position - twin[i].position), 1e-5)
            XCTAssertLessThan(length(bound[i].normal - twin[i].normal), 1e-4)
            moved = max(moved, length(bound[i].position - rest.vertices[i].position))
        }
        // The far end swung through 0.9 rad about the elbow.
        XCTAssertEqual(moved, 2 * sin(0.45) * length(V3(0.2, 1, 0)), accuracy: 0.02)
    }

    func testRiggedScenesSaveLoadAndForkIdentically() throws {
        let game = try RigFixture.game(edits: [PolyEdit(kind: "subdivide", count: 1)])
        try game.setPoseClip(RigFixture.bend(), named: "Bend")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Bend"
        try game.upsert(hero)
        game.step(Input(), ticks: 20)
        let saved = try game.save()
        let copy = Game(terrain: false)
        try copy.load(saved, assetRoot: FileManager.default.temporaryDirectory)
        XCTAssertEqual(try copy.save(), saved)
        XCTAssertEqual(copy.skeletons, game.skeletons)
        XCTAssertEqual(copy.bindings, game.bindings)
        let fork = try game.fork()
        XCTAssertEqual(try fork.save(), saved)
        for other in [copy, fork] {
            other.step(Input(), ticks: 15)
        }
        game.step(Input(), ticks: 15)
        let expected = try RigFixture.posed(game).map(\.position)
        XCTAssertEqual(try RigFixture.posed(copy).map(\.position), expected)
        XCTAssertEqual(try RigFixture.posed(fork).map(\.position), expected)
        XCTAssertEqual(try copy.save(), try game.save())

        // Loading over a scene whose binding has the same name but other joints replaces it whole.
        let other = try RigFixture.game()
        try other.renameJoint("lower", to: "forearm", in: "rig")
        try other.setPoseClip(RigFixture.bend(joint: "forearm"), named: "Bend")
        let different = try other.save()
        try copy.load(different, assetRoot: FileManager.default.temporaryDirectory)
        XCTAssertEqual(try copy.save(), different)
        XCTAssertEqual(copy.model("arm")?.animations, ["Bend"])
        try copy.load(saved, assetRoot: FileManager.default.temporaryDirectory)
        XCTAssertEqual(try copy.save(), saved)

        // A scene that never used rigging keeps its exact saved form.
        let plain = Game(terrain: false)
        try plain.modelShape(RigFixture.tube(), as: "tube")
        let text = String(decoding: try plain.save(), as: UTF8.self)
        XCTAssertFalse(text.contains("skeletons") || text.contains("bindings"), text)
    }
    /// The cage a weight view draws on: rest positions at rest, the posed and
    /// keyed surface otherwise, and the smoothed vertices under subdivision.
    func testPresentedCageFollowsThePoseKeysAndSubdivision() throws {
        let game = try RigFixture.game()
        let cage = try game.bindingCage("arm")
        XCTAssertEqual(try XCTUnwrap(game.presentedCage(of: "hero")).positions, cage.positions)
        XCTAssertNil(game.presentedCage(of: "nobody"))
        try game.setShapeKey("lift", on: "arm", from: .offsets(vertices: [0], offsets: [V3(0, 0, 0.25)]))
        try game.setShapeKeyValue("lift", 0.5, on: "arm", entity: "hero")
        try game.setPoseClip(RigFixture.bend(pitch: .pi / 2), named: "Bend")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Bend"
        try game.upsert(hero)
        game.step(Input(), ticks: 30)
        let shown = try XCTUnwrap(game.presentedCage(of: "hero"))
        XCTAssertEqual(shown.faceStart, cage.faceStart)
        XCTAssertLessThan(length(shown.positions[0] - (cage.positions[0] + V3(0, 0, 0.125))), 1e-5)
        // A vertex that follows only the forearm turns a quarter of a full bend about the elbow.
        let tip = try XCTUnwrap(cage.positions.indices.first { cage.positions[$0].y > 1.9 })
        XCTAssertGreaterThan(length(shown.positions[tip] - cage.positions[tip]), 0.5)
        XCTAssertEqual(length(shown.positions[tip] - V3(0, 1, 0)), length(cage.positions[tip] - V3(0, 1, 0)), accuracy: 1e-4)

        let smooth = try RigFixture.game(edits: [PolyEdit(kind: "subdivide", count: 1)])
        let coarse = try smooth.bindingCage("arm"), limit = try XCTUnwrap(smooth.presentedCage(of: "hero"))
        XCTAssertEqual(limit.vertexCount, coarse.vertexCount)
        let surface = try coarse.applying([PolyEdit(kind: "subdivide", count: 1)])
        for v in 0..<coarse.vertexCount { XCTAssertLessThan(length(limit.positions[v] - surface.positions[v]), 1e-5) }
    }
}
