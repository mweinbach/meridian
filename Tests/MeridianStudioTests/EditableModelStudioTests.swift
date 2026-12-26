#if os(macOS)
import Foundation
import Meridian
import XCTest
@testable import MeridianStudio

final class EditableModelStudioTests: XCTestCase {
    /// Tiny, two-material, UV-less skin with an animated joint. Keep it on disk
    /// only for the lifetime of the document so history exercises asset reload.
    @MainActor private func actorEditor() throws -> Editor {
        let editor = try meshEditor()
        try FileManager.default.createDirectory(at: editor.root, withIntermediateDirectories: true)
        let geometry: [Float] = [0,0,0, 1,0,0, 0,1,0]
        let keys: [Float] = [0,1, 0,0,0, 0,2,0]
        var buffer = geometry.withUnsafeBytes { Data($0) }
        buffer.append(Data(repeating: 0, count: 12))
        buffer.append(Data([255,0,0,0, 255,0,0,0, 255,0,0,0]))
        buffer.append(keys.withUnsafeBytes { Data($0) })
        let encoded = buffer.base64EncodedString()
        let model = """
        {"asset":{"version":"2.0"},"buffers":[{"uri":"data:application/octet-stream;base64,\(encoded)","byteLength":92}],
         "bufferViews":[{"buffer":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":12},
                        {"buffer":0,"byteOffset":48,"byteLength":12},{"buffer":0,"byteOffset":60,"byteLength":8},
                        {"buffer":0,"byteOffset":68,"byteLength":24}],
         "accessors":[{"bufferView":0,"componentType":5126,"type":"VEC3","count":3},
                      {"bufferView":1,"componentType":5121,"type":"VEC4","count":3},
                      {"bufferView":2,"componentType":5121,"normalized":true,"type":"VEC4","count":3},
                      {"bufferView":3,"componentType":5126,"type":"SCALAR","count":2},
                      {"bufferView":4,"componentType":5126,"type":"VEC3","count":2}],
         "materials":[{"name":"Cape"},{"name":"Shoes"}],
         "meshes":[{"primitives":[{"attributes":{"POSITION":0,"JOINTS_0":1,"WEIGHTS_0":2},"material":0},
                                   {"attributes":{"POSITION":0,"JOINTS_0":1,"WEIGHTS_0":2},"material":1}]}],
         "nodes":[{"mesh":0,"skin":0,"name":"Actor"},{"name":"Chest"}],
         "skins":[{"joints":[1]}],"scenes":[{"nodes":[0,1]}],
         "animations":[{"name":"Lift","samplers":[{"input":3,"output":4}],
                        "channels":[{"sampler":0,"target":{"node":1,"path":"translation"}}]}]}
        """
        try Data(model.utf8).write(to: editor.root.appendingPathComponent("actor.gltf"))
        try editor.game.register(SceneAsset(kind: "model", path: "actor.gltf"), as: "Figure", assetRoot: editor.root)
        try editor.game.upsert(Entity(id: "actor", mesh: "Figure", position: D3(0,1,-5)))
        try editor.game.clone("actor", as: "other", offset: D3(2,0,0))
        editor.choose(.entity("actor"))
        return editor
    }

    @MainActor func testNativeImportedPartAndHistory() throws {
        let editor = try actorEditor()
        defer { try? FileManager.default.removeItem(at: editor.root.appendingPathComponent("actor.gltf")) }
        XCTAssertTrue(editor.canEnterMeshEdit)
        editor.enterMeshEdit(part: 1)
        let mode = try session(editor), key = mode.key
        XCTAssertEqual(mode.recipe.sourcePart, .index(1))
        XCTAssertEqual(editor.game.entities["other"]?.mesh, "Figure")
        editor.meshSelectAll()
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "transform", select: mode.selector, offset: V3(0,0,1))))
        let model = try XCTUnwrap(editor.game.model(key))
        XCTAssertEqual(model.parts.map(\.materialName), ["Cape", "Shoes"])
        XCTAssertEqual(model.parts[0].mesh.vertices[0].position, .zero)
        XCTAssertEqual(model.parts(animation: "Lift", time: 0.5)[1].mesh.vertices[0].position, V3(0,1,1))
        editor.undo()
        XCTAssertEqual(editor.game.model(key)?.parts[1].mesh.vertices[0].position, V3.zero)
        editor.redo()
        XCTAssertEqual(editor.game.model(key)?.parts[1].mesh.vertices[0].position.z, 1)
        editor.undo()
        editor.undo()
        XCTAssertEqual(editor.game.entities["actor"]?.mesh, "Figure")
        XCTAssertNil(editor.game.model(key))
    }

    @MainActor func testPaintAutoUnwrapKeepsTheMovingSkinAndSiblingMaterials() throws {
        let editor = try actorEditor()
        defer {
            editor.leavePaintMode()
            try? FileManager.default.removeItem(at: editor.root)
        }
        editor.enterPaintMode()
        editor.changePaint {
            $0.draft.name = "Coat"
            $0.draft.part = 0
            $0.draft.size = 512
        }
        XCTAssertTrue(editor.paintNeedsUnwrap)
        editor.createPaintDocument()
        XCTAssertNotNil(editor.openPaint, editor.message ?? "")
        let key = try XCTUnwrap(editor.game.entities["actor"]?.mesh)
        XCTAssertEqual(editor.game.entities["other"]?.mesh, "Figure")
        XCTAssertEqual(editor.game.shapes[key]?.unwrapParts, [0])
        let model = try XCTUnwrap(editor.game.model(key))
        XCTAssertEqual(model.skinnedPartIndices, [0, 1])
        XCTAssertEqual(model.animations, ["Lift"])
        XCTAssertTrue(model.parts[1].mesh.vertices.allSatisfy { $0.uv == .zero })
        XCTAssertTrue(model.parts[0].mesh.vertices.contains { $0.uv != .zero })
        let posed = model.parts(animation: "Lift", time: 0.5)
        for i in model.parts[0].mesh.vertices.indices {
            XCTAssertEqual(posed[0].mesh.vertices[i].uv, model.parts[0].mesh.vertices[i].uv)
            XCTAssertEqual(posed[0].mesh.vertices[i].position.y, model.parts[0].mesh.vertices[i].position.y + 1, accuracy: 1e-5)
        }
    }
}
#endif
