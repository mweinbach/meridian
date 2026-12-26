import Foundation
import XCTest
@testable import Meridian

final class GLTFTests: XCTestCase {
    private typealias Object = [String: Any]
    private let root = FileManager.default.temporaryDirectory

    private struct Fixture {
        var bytes = Data()
        var views: [Object] = []
        var accessors: [Object] = []
        var document: Object = ["asset": ["version": "2.0"], "nodes": [["mesh": 0]],
                                "scenes": [["nodes": [0]]], "scene": 0]

        mutating func view(_ data: Data, stride: Int? = nil) -> Int {
            while !bytes.count.isMultiple(of: 4) { bytes.append(0) }
            var description: Object = ["buffer": 0, "byteOffset": bytes.count, "byteLength": data.count]
            if let stride { description["byteStride"] = stride }
            views.append(description)
            bytes += data
            return views.count - 1
        }

        mutating func floats(_ values: [Float], _ type: String, _ count: Int) -> Int {
            let data = values.withUnsafeBytes { Data($0) }
            let id = view(data)
            accessors.append(["type": type, "count": count, "componentType": 5126, "bufferView": id])
            return accessors.count - 1
        }

        mutating func triangle() {
            let position = floats([0,0,0, 1,0,0, 0,1,0], "VEC3", 3)
            document["meshes"] = [["primitives": [["attributes": ["POSITION": position]]]]]
        }

        func encode(glb: Bool = false, uri: String? = nil) throws -> Data {
            var json = document
            var buffer: Object = ["byteLength": bytes.count]
            if !glb { buffer["uri"] = uri ?? "data:application/octet-stream;base64," + bytes.base64EncodedString() }
            json["buffers"] = [buffer]
            json["bufferViews"] = views
            json["accessors"] = accessors
            var text = try JSONSerialization.data(withJSONObject: json)
            if !glb { return text }
            var bin = bytes
            while !text.count.isMultiple(of: 4) { text.append(32) }
            while !bin.count.isMultiple(of: 4) { bin.append(0) }
            var result = Data("glTF".utf8)
            func word(_ value: Int) {
                withUnsafeBytes(of: UInt32(value).littleEndian) { result.append(contentsOf: $0) }
            }
            word(2)
            word(28 + text.count + bin.count)
            word(text.count)
            result += Data("JSON".utf8)
            result += text
            word(bin.count)
            result += Data([66, 73, 78, 0])
            result += bin
            return result
        }
    }

    func testRefiningARigKeepsSharedEdgesSkinMorphsAndCoarsePose() throws {
        var f = Fixture()
        let position = f.floats([0,0,0, 1,0,0, 1,1,0, 0,1,0], "VEC3", 4)
        let normal = f.floats([-0.28,0,0.96, 0,0,1, 0.28,0,0.96, 0,0,1], "VEC3", 4)
        let uv = f.floats([0,0, 1,0, 1,1, 0,1], "VEC2", 4)
        let weights = f.floats(Array(repeating: [1,0,0,0] as [Float], count: 4).flatMap { $0 }, "VEC4", 4)
        let delta = f.floats([0,0,0, 0,0,0, 0,0,0.2, 0,0,0.2], "VEC3", 4)
        let bones = f.view(Data([0,0,0,0, 0,0,0,0, 1,0,0,0, 1,0,0,0]))
        let joints = f.accessors.count
        f.accessors.append(["type":"VEC4","count":4,"componentType":5121,"bufferView":bones])
        let faces = f.view(Data([0,1,2, 0,2,3]))
        let indices = f.accessors.count
        f.accessors.append(["type":"SCALAR","count":6,"componentType":5121,"bufferView":faces])
        let attrs = ["POSITION":position,"NORMAL":normal,"TEXCOORD_0":uv,"JOINTS_0":joints,"WEIGHTS_0":weights]
        let part: Object = ["attributes":attrs,"indices":indices,"targets":[["POSITION":delta]]]
        f.document["meshes"] = [["primitives":[part],"weights":[0]] as Object]
        f.document["skins"] = [["joints":[1,2]]]
        f.document["nodes"] = [["mesh":0,"skin":0],[:],[:]]
        f.document["scenes"] = [["nodes":[0,1,2]]]
        let data = try f.encode(glb:true)
        let edit = try GLBRefinement(data:data)
        XCTAssertThrowsError(try edit.generate(parts:[0], triangleBudget:7))
        XCTAssertThrowsError(try edit.estimate(parts:[1]))
        let output = try edit.generate(parts:[0], triangleBudget:8)
        XCTAssertEqual(output, try edit.generate(parts:[0]))
        let model = try Model(data:output, baseURL:root)
        let first = model.parts[0].mesh
        XCTAssertEqual(first.vertices.count, 9)
        XCTAssertEqual(first.indices.count, 24)
        XCTAssertEqual(first.vertices[4].position, V3(0.5,0,0))
        let mid = Int(first.indices[2])
        XCTAssertEqual(first.indices[13], UInt32(mid))
        XCTAssertEqual(first.vertices[mid].uv, V2(repeating:0.5))
        XCTAssertGreaterThan(first.vertices[mid].position.z, 0)
        let controls = try XCTUnwrap(model.control)
        XCTAssertEqual(controls.parts[0].mesh.indices,[0,1,2,0,2,3])
        let entity = Entity(id:"rig",position:.zero)
        XCTAssertFalse(controls.fits(entity,eye:D3(0,0,1),fovY:1,tolerance:1))
        XCTAssertTrue(controls.fits(entity,eye:D3(0,0,1000),fovY:1,tolerance:1))
        XCTAssertFalse(controls.fits(entity,eye:D3(0,0,1000),fovY:1,tolerance:0))
        let scene = try XCTUnwrap(model.scene)
        var local = scene.poses
        local[0].weights[0] = 1
        local[2].translation.y = 0.4
        let posed = try scene.bake(local:local,rest:model.parts)[0].mesh
        let reduced = try scene.bake(local:local,rest:controls.parts)[0].mesh
        XCTAssertTrue(reduced.topology === controls.parts[0].mesh.topology)
        XCTAssertEqual(reduced.vertices.map(\.position), posed.vertices.prefix(4).map(\.position))
        XCTAssertEqual(posed.vertices[mid].position.y,0.7,accuracy:1e-5)
        XCTAssertEqual(posed.vertices[mid].position.z,first.vertices[mid].position.z + 0.1,accuracy:1e-5)

        // Flatten the joint almost onto its neighbor. Blending the midpoint's
        // own weights alone leaves the entire upper row of children inverted.
        local[0].weights[0] = 0
        local[2].translation = .zero
        local[2].scale.y = 0.01
        let fold = try scene.bake(local:local,rest:model.parts)[0].mesh
        let samples = try scene.samplePositions(part:0, indices:Array(fold.vertices.indices), local:local)
        XCTAssertEqual(samples, fold.vertices.map(\.position))
        let side = Int(fold.indices[5])
        XCTAssertEqual(samples[side], (samples[1] + samples[2]) * 0.5)
        XCTAssertLessThanOrEqual(length(samples[mid] - (samples[0] + samples[2]) * 0.5), 0.01 / 8)
        for k in stride(from:0, to:fold.indices.count, by:3) {
            let a = samples[Int(fold.indices[k])], b = samples[Int(fold.indices[k+1])]
            let c = samples[Int(fold.indices[k+2])]
            XCTAssertGreaterThan(cross(b-a, c-a).z, 0)
        }
    }

    func testRefinedEdgeRespectsBothIncidentAltitudesAndRejectsBrokenStencils() throws {
        let split = try RigRefinement([0,1,2, 1,0,3], vertices:4)
        let p = [V3(0,0,0),V3(1,0,0),V3(0,1,0),V3(0,-0.001,0)]
        let n = [V3(0,1,0),V3(-0.6,0.8,0),V3(0,1,0),V3(0,1,0)]
        let extra = split.midpoints(p,n)
        let curve = extra[0] - (p[0] + p[1]) * 0.5
        XCTAssertLessThan(curve.y, 0)
        XCTAssertEqual(length(curve),0.001 / 8,accuracy:1e-7)
        let recovered = try RigRefinement(recovering:split.triangles,controls:4,vertices:split.count)
        XCTAssertEqual(extra, recovered.midpoints(p,n))
        var invalid = split.triangles
        invalid[12] = 2
        XCTAssertThrowsError(try RigRefinement(recovering:invalid,controls:4,vertices:split.count))
        XCTAssertThrowsError(try RigRefinement(recovering:split.triangles,controls:4,vertices:split.count + 1))
    }

    func testGLBInterleavedMaterialMapsAndMirroredHierarchy() throws {
        var f = Fixture()
        let vertices: [Float] = [0,0,0, 1,1,0, 0,0, 1,0,0, 1,1,0, 1,0, 0,1,0, 1,1,0, 0,1]
        let packed = f.view(vertices.withUnsafeBytes { Data($0) }, stride: 32)
        for (offset, type) in [(0, "VEC3"), (12, "VEC3"), (24, "VEC2")] {
            f.accessors.append(["bufferView": packed, "componentType": 5126, "count": 3,
                                "type": type, "byteOffset": offset])
        }
        let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNocPh/AgAFiwKIQP06EwAAAABJRU5ErkJggg=="))
        let imageView = f.view(image)
        f.document["images"] = [["bufferView": imageView, "mimeType": "image/png"] as Object]
        f.document["textures"] = [["source": 0]]
        let pbr: Object = ["metallicFactor": 0.6, "roughnessFactor": 0.7, "baseColorFactor": [1,0.5,0.4,0.8],
                           "baseColorTexture": ["index": 0], "metallicRoughnessTexture": ["index": 0]]
        let material: Object = ["pbrMetallicRoughness": pbr, "normalTexture": ["index": 0],
                                "occlusionTexture": ["index": 0, "strength": 0.5], "emissiveFactor": [0.1,0.2,0.3],
                                "alphaMode": "MASK", "alphaCutoff": 0.4]
        f.document["materials"] = [material]
        let attributes = ["POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2]
        let primitives: [Object] = [["attributes": attributes, "material": 0], ["attributes": attributes]]
        f.document["meshes"] = [["primitives": primitives]]
        let nodes: [Object] = [["mesh": 0], ["children": [2], "translation": [5,0,0], "scale": [-2,1,1]],
                               ["mesh": 0, "matrix": [1,0,0,0, 0,1,0,0, 0,0,1,0, 1,3,0,1]]]
        f.document["nodes"] = nodes
        f.document["scenes"] = [["nodes": [0]], ["nodes": [1]]]
        f.document["scene"] = 1
        let data = try f.encode(glb: true)
        let model = try Model(data: data, baseURL: root)
        XCTAssertEqual(model.parts.count, 2)
        let part = try XCTUnwrap(model.parts.first)
        XCTAssertEqual(part.mesh.indices, [0,2,1])
        XCTAssertEqual(part.mesh.vertices[1].position, V3(1,3,0))
        XCTAssertEqual(part.mesh.vertices[2].uv, V2(0,1))
        XCTAssertLessThan(length(part.mesh.vertices[0].normal - normalized(V3(-0.5,1,0))), 1e-5)
        let m = part.material
        XCTAssertEqual(m.color, V3(1,0.5,0.4))
        XCTAssertEqual(m.metallic, 0.6)
        XCTAssertEqual(m.roughness, 0.7)
        XCTAssertEqual(m.emission, V3(0.1,0.2,0.3))
        XCTAssertEqual(m.alphaCutoff, 0.5, accuracy: 1e-6)
        let base = try XCTUnwrap(m.albedo?.levels.first?.pixels.first)
        XCTAssertEqual(base.x, 0.21586, accuracy: 0.00001)
        XCTAssertEqual(base.w, 200 / 255, accuracy: 1e-6)
        let normal = try XCTUnwrap(m.normalMap?.levels.first?.pixels.first)
        XCTAssertEqual(normal.x, 128 / 255, accuracy: 1e-6)
        let orm = try XCTUnwrap(m.orm?.levels.first?.pixels.first)
        XCTAssertEqual(orm.x, 0.5 + 64 / 255, accuracy: 1e-6)
        XCTAssertEqual(orm.y, 64 / 255, accuracy: 1e-6)
        XCTAssertEqual(orm.z, 1)
        XCTAssertThrowsError(try Model(data: data.dropLast(), baseURL: root))
    }

    func testGLBIndependentUVSetsAndTransformsKeepSpatialEmissionAndORM() throws {
        var f = Fixture()
        let p = f.floats([0,0,0, 1,0,0, 0,1,0], "VEC3", 3)
        let primary = f.floats([0,0, 1,0, 0,1], "VEC2", 3)
        let mirror = f.floats([1,0, 0,0, 1,1], "VEC2", 3)
        let image = try Texture2D(width: 2, height: 1, pixels: [V4(1,0,0,1), V4(0,1,1,1)]).png()
        let view = f.view(image)
        f.document["images"] = [["bufferView": view, "mimeType": "image/png"] as Object]
        f.document["textures"] = [["source": 0]]
        let moved: Object = ["index": 0, "extensions": ["KHR_texture_transform": ["offset": [0.5, 0]]]]
        let second: Object = ["index": 0, "texCoord": 1]
        let pbr: Object = ["baseColorTexture": ["index": 0], "metallicRoughnessTexture": moved]
        let material: Object = ["pbrMetallicRoughness": pbr, "occlusionTexture": ["index": 0],
                                "emissiveTexture": second, "emissiveFactor": [1, 0.5, 1],
                                "extensions": ["KHR_materials_clearcoat": ["clearcoatFactor": 1, "clearcoatTexture": second] as Object]]
        f.document["materials"] = [material]
        f.document["extensionsUsed"] = ["KHR_texture_transform", "KHR_materials_clearcoat"]
        var attributes = ["POSITION": p, "TEXCOORD_0": primary, "TEXCOORD_1": mirror]
        f.document["meshes"] = [["primitives": [["attributes": attributes, "material": 0] as Object]]]
        let model = try Model(data: f.encode(glb: true), baseURL: root)
        let part = try XCTUnwrap(model.parts.first)
        let m = part.material
        XCTAssertEqual(m.emission, V3(1, 0.5, 1))
        let albedo = try XCTUnwrap(m.albedo)
        let emission = try XCTUnwrap(m.emissionMap)
        let orm = try XCTUnwrap(m.orm)
        let coat = try XCTUnwrap(m.clearcoatMap)
        let corners = part.mesh.indices.map { part.mesh.vertices[Int($0)].uv }
        func sample(_ u: Float) -> V2 {
            corners[0] * (0.875 - u) + corners[1] * u + corners[2] * 0.125
        }
        for u: Float in [0.25, 0.75] {
            let uv = sample(u)
            let red: Float = u < 0.5 ? 1 : 0
            XCTAssertEqual(albedo.sample(uv, lod: 0).x, red, accuracy: 0.04)
            XCTAssertEqual(emission.sample(uv, lod: 0).x, 1 - red, accuracy: 0.04)
            XCTAssertEqual(orm.sample(uv, lod: 0).x, red, accuracy: 0.04)
            XCTAssertEqual(orm.sample(uv, lod: 0).y, red, accuracy: 0.04)
            XCTAssertEqual(orm.sample(uv, lod: 0).z, red, accuracy: 0.04)
            XCTAssertEqual(coat.sample(uv, lod: 0).x, 1 - red, accuracy: 0.04)
        }
        attributes["TEXCOORD_1"] = nil
        f.document["meshes"] = [["primitives": [["attributes": attributes, "material": 0] as Object]]]
        XCTAssertThrowsError(try Model(data: f.encode(glb: true), baseURL: root)) {
            XCTAssertTrue("\($0)".contains("TEXCOORD_1"), "\($0)")
        }

        // The transform's texCoord overrides the TextureInfo, including
        // when the untransformed accessor is absent. Emission is the only
        // input with a distinct transform here.
        let shifted: Object = ["index": 0, "texCoord": 7,
                               "extensions": ["KHR_texture_transform": ["offset": [0.5, 0], "texCoord": 0] as Object]]
        let lit: Object = ["pbrMetallicRoughness": ["baseColorTexture": ["index": 0]],
                           "emissiveTexture": shifted, "emissiveFactor": [1, 1, 1]]
        f.document["materials"] = [lit]
        let transformed = try Model(data: f.encode(glb: true), baseURL: root)
        let g = try XCTUnwrap(transformed.parts.first)
        let map = try XCTUnwrap(g.material.emissionMap)
        let uv = g.mesh.indices.map { g.mesh.vertices[Int($0)].uv }
        let a = uv[0] * 0.625 + uv[1] * 0.25 + uv[2] * 0.125
        let b = uv[0] * 0.125 + uv[1] * 0.75 + uv[2] * 0.125
        XCTAssertEqual(map.sample(a, lod: 0).x, 0, accuracy: 0.04)
        XCTAssertEqual(map.sample(b, lod: 0).x, 1, accuracy: 0.04)
    }

    func testSparseMorphAndExternalResourceBoundary() throws {
        let dir = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        var f = Fixture()
        f.triangle()
        let affected = f.view(Data([1]))
        let delta: [Float] = [0,0,4]
        let displacement = f.view(delta.withUnsafeBytes { Data($0) })
        let sparse: Object = ["count": 1, "indices": ["bufferView": affected, "componentType": 5121],
                              "values": ["bufferView": displacement]]
        f.accessors.append(["count": 3, "type": "VEC3", "componentType": 5126, "sparse": sparse])
        let primitive: Object = ["attributes": ["POSITION": 0], "targets": [["POSITION": 1]]]
        f.document["meshes"] = [["primitives": [primitive], "weights": [0.25]] as Object]
        let input = f.floats([0,1], "SCALAR", 2)
        let output = f.floats([0,1], "SCALAR", 2)
        let animation: Object = ["name": "Flex", "samplers": [["input": input, "output": output]],
                                 "channels": [["sampler": 0, "target": ["node": 0, "path": "weights"] as Object] as Object]]
        f.document["animations"] = [animation]
        try f.bytes.write(to: dir.appendingPathComponent("mesh data.bin"))
        let encoded = try f.encode(uri: "mesh%20data.bin")
        let model = try Model(data: encoded, baseURL: dir)
        XCTAssertEqual(model.parts[0].mesh.vertices[1].position, V3(1,0,1))
        let parts = model.parts(animation: "Flex", time: 1.5)
        XCTAssertEqual(parts[0].mesh.vertices[1].position, V3(1,0,2))
        XCTAssertLessThan(length(parts[0].mesh.vertices[0].normal - normalized(V3(-2,0,1))), 1e-5)
        let escaped = try f.encode(uri: "%2e%2e/mesh%20data.bin")
        XCTAssertThrowsError(try Model(data: escaped, baseURL: dir)) { XCTAssertTrue($0 is SceneError) }
    }

    func testSkinnedRotationRespectsInverseBindAndIgnoresMeshNodeTranslation() throws {
        var f = Fixture()
        f.triangle()
        let joints = f.view(Data(repeating: 0, count: 12))
        f.accessors.append(["bufferView": joints, "componentType": 5121, "type": "VEC4", "count": 3])
        let weights = f.view(Data([255,0,0,0, 255,0,0,0, 255,0,0,0]))
        f.accessors.append(["bufferView": weights, "componentType": 5121, "normalized": true, "type": "VEC4", "count": 3])
        let bind = f.floats([1,0,0,0, 0,1,0,0, 0,0,1,0, -1,0,0,1], "MAT4", 1)
        let input = f.floats([0,1], "SCALAR", 2)
        let output = f.floats([0,0,0,1, 0,0,1,0], "VEC4", 2)
        let nodes: [Object] = [["mesh": 0, "skin": 0, "translation": [100,0,0]], ["translation": [1,0,0]]]
        f.document["nodes"] = nodes
        f.document["scenes"] = [["nodes": [0,1]]]
        f.document["skins"] = [["joints": [1], "inverseBindMatrices": bind] as Object]
        f.document["meshes"] = [["primitives": [["attributes": ["POSITION": 0, "JOINTS_0": 1, "WEIGHTS_0": 2]]]]]
        let animation: Object = ["name": "Turn", "samplers": [["input": input, "output": output]],
                                 "channels": [["sampler": 0, "target": ["node": 1, "path": "rotation"] as Object] as Object]]
        f.document["animations"] = [animation]
        let model = try Model(data: f.encode(glb: true), baseURL: root)
        XCTAssertEqual(model.animations, ["Turn"])
        XCTAssertEqual(model.parts[0].mesh.vertices[0].position, .zero)
        let mesh = model.parts(animation: "Turn", time: -0.5)[0].mesh
        XCTAssertLessThan(length(mesh.vertices[0].position - V3(1,-1,0)), 1e-5)
        XCTAssertLessThan(length(mesh.vertices[1].position - V3(1,0,0)), 1e-5)
        XCTAssertLessThan(length(mesh.vertices[2].position - V3(0,-1,0)), 1e-5)
    }

    func testSurfaceCookPreservesRigAndMotionAcrossEmbeddedAndExternalMaps() throws {
        let dir = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = HDRFrame.png(width: 4, height: 1, rgb: [0,0,0, 255,255,255, 0,0,0, 255,255,255])
        try png.write(to: dir.appendingPathComponent("metal rough.png"))
        var f = Fixture()
        // Put the embedded image first so every subsequent accessor must move.
        let color = f.view(png)
        f.triangle()
        let uv = f.floats([0,0, 1,0, 0,1], "VEC2", 3)
        let joints = f.view(Data(repeating: 0, count: 12))
        f.accessors.append(["bufferView": joints, "componentType": 5121, "type": "VEC4", "count": 3])
        let weights = f.floats([1,0,0,0, 1,0,0,0, 1,0,0,0], "VEC4", 3)
        let input = f.floats([0,1], "SCALAR", 2)
        let output = f.floats([0,0,0, 0,4,0], "VEC3", 2)
        f.document["images"] = [["bufferView": color, "mimeType": "image/png"] as Object,
                                ["uri": "data:image/png;base64," + png.base64EncodedString()],
                                ["uri": "metal%20rough.png"]]
        f.document["textures"] = [["source": 0], ["source": 1], ["source": 2]]
        let pbr: Object = ["baseColorTexture": ["index": 0], "metallicRoughnessTexture": ["index": 2]]
        f.document["materials"] = [["name": "coat", "pbrMetallicRoughness": pbr, "normalTexture": ["index": 1],
                                    "occlusionTexture": ["index": 2], "alphaMode": "MASK", "alphaCutoff": 0.6] as Object]
        let attrs = ["POSITION": 0, "TEXCOORD_0": uv, "JOINTS_0": 2, "WEIGHTS_0": weights]
        f.document["meshes"] = [["primitives": [["attributes": attrs, "material": 0] as Object]]]
        f.document["nodes"] = [["mesh": 0, "skin": 0], [:]]
        f.document["scenes"] = [["nodes": [0, 1]]]
        f.document["skins"] = [["joints": [1]]]
        let channel: Object = ["sampler": 0, "target": ["node": 1, "path": "translation"] as Object]
        f.document["animations"] = [["name": "Lift", "samplers": [["input": input, "output": output]],
                                     "channels": [channel]] as Object]
        let game = Game(terrain: false)
        let files = ["actor.glb", "actor.gltf"]
        for name in files {
            try f.encode(glb: name.hasSuffix(".glb")).write(to: dir.appendingPathComponent(name))
            try game.register(SceneAsset(kind: "model", path: name), as: name, assetRoot: dir)
        }
        let mask = try Texture2D(width: 4, height: 1, pixels: [V4(repeating: 1), .zero, .zero, .zero])
        try mask.png().write(to: dir.appendingPathComponent("override.png"))
        try game.register(SceneAsset(kind: "texture", path: "override.png"), as: "override", assetRoot: dir)
        try game.upsert(Entity(id: "actor", mesh: files[0], position: .zero, texture: "override"))
        let bundle = dir.appendingPathComponent("cooked")
        try game.bundle(assetRoot: dir, to: bundle, maxTexture: 2)
        let cooked = Game(terrain: false)
        try cooked.openScene(at: bundle.appendingPathComponent("main.scene.json"))
        let alpha = try XCTUnwrap(cooked.texture("override")?.levels.first?.pixels.first?.w)
        XCTAssertGreaterThanOrEqual(alpha, 0.6)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("metal rough.png")), png)
        for name in files {
            let model = try XCTUnwrap(cooked.model(name))
            XCTAssertEqual(model.animations, ["Lift"])
            XCTAssertEqual(model.skinnedPartIndices, [0])
            let part = try XCTUnwrap(model.parts(animation: "Lift", time: 0.5).first)
            XCTAssertEqual(part.mesh.vertices[0].position, V3(0, 2, 0))
            XCTAssertEqual(part.materialName, "coat")
            for texture in [part.material.albedo, part.material.normalMap, part.material.orm] {
                let mip = try XCTUnwrap(texture?.levels.first)
                XCTAssertEqual(mip.width, 2)
                XCTAssertEqual(mip.pixels[0].x, 0.5, accuracy: 0.004)
            }
            let original = try GLTFSource(Data(contentsOf: dir.appendingPathComponent(name)), root: dir)
            let result = try GLTFSource(Data(contentsOf: bundle.appendingPathComponent(name)), root: bundle)
            XCTAssertLessThan(try result.view(color).count, png.count)
            for index in f.views.indices where index != color {
                XCTAssertEqual(try result.view(index), try original.view(index))
            }
        }
    }

    func testSurfaceCookLeavesUnknownContainerAndSharedImageIntact() throws {
        let dir = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        var f = Fixture()
        f.triangle()
        let png = HDRFrame.png(width: 2, height: 1, rgb: [20, 30, 40, 50, 60, 70])
        let image = f.view(png)
        f.document["extensionsUsed"] = ["VENDOR_custom_layout"]
        f.document["images"] = [["bufferView": image, "mimeType": "image/png"] as Object, ["uri": "shared.png"]]
        f.document["textures"] = [["source": 0], ["source": 1]]
        f.document["materials"] = [["pbrMetallicRoughness": ["baseColorTexture": ["index": 0]],
                                    "normalTexture": ["index": 1]] as Object]
        let model = try f.encode(glb: true)
        let game = Game(terrain: false)
        for (path, kind, bytes) in [("shared.png", "normal", png), ("custom.glb", "model", model)] {
            try bytes.write(to: dir.appendingPathComponent(path))
            try game.register(SceneAsset(kind: kind, path: path), as: path, assetRoot: dir)
        }
        let bundle = dir.appendingPathComponent("cooked")
        try game.bundle(assetRoot: dir, to: bundle, maxTexture: 1)
        XCTAssertEqual(try Data(contentsOf: bundle.appendingPathComponent("custom.glb")), model)
        XCTAssertEqual(try Data(contentsOf: bundle.appendingPathComponent("shared.png")), png)
    }

    /// Two primitives under one mesh node, a UV-less quad and distinct
    /// joint weights on opposite sides. The clip moves a joint and a morph.
    func testEditableModelSkinMorphSeamsTopologyAndReload() throws {
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var f = Fixture()
        let positions = f.floats([0,0,0, 1,0,0, 0,1,0, 1,1,0], "VEC3", 4)
        let normals = f.floats([0,0,1, 0,0,1, 0,0,1, 0,0,1], "VEC3", 4)
        let joints = f.view(Data([0,0,0,0, 1,0,0,0, 0,0,0,0, 1,0,0,0]))
        f.accessors.append(["bufferView": joints, "componentType": 5121, "type": "VEC4", "count": 4])
        let weights = f.floats([1,0,0,0, 1,0,0,0, 1,0,0,0, 1,0,0,0], "VEC4", 4)
        let faces = f.view(Data([0,1,2, 2,1,3]))
        f.accessors.append(["bufferView": faces, "componentType": 5121, "type": "SCALAR", "count": 6])
        let delta = f.floats([0,0,0, 0,0,1, 0,0,0, 0,0,1], "VEC3", 4)
        let time = f.floats([0,1], "SCALAR", 2)
        let move = f.floats([0,0,0, 0,2,0], "VEC3", 2)
        let morph = f.floats([0,1], "SCALAR", 2)
        let attributes = ["POSITION": positions, "NORMAL": normals, "JOINTS_0": 2, "WEIGHTS_0": weights]
        let primitives: [Object] = [0, 1].map { material in
            ["attributes": attributes, "indices": 4, "material": material, "targets": [["POSITION": delta]]]
        }
        f.document["meshes"] = [["primitives": primitives, "weights": [0], "extras": ["targetNames": ["Smile"]]] as Object]
        f.document["materials"] = [["name": "Coat"], ["name": "Trim"]]
        f.document["nodes"] = [["name": "Torso", "mesh": 0, "skin": 0] as Object, ["name": "Base"], ["name": "Lift"]]
        f.document["scenes"] = [["nodes": [0,1,2]]]
        f.document["skins"] = [["joints": [1,2]]]
        let channels: [Object] = [["sampler": 0, "target": ["node": 2, "path": "translation"] as Object],
                                  ["sampler": 1, "target": ["node": 0, "path": "weights"] as Object]]
        f.document["animations"] = [["name": "Swing", "samplers": [["input": time, "output": move], ["input": time, "output": morph]],
                                     "channels": channels] as Object]
        let bytes = try f.encode(glb: true)
        let file = folder.appendingPathComponent("Rig.glb")
        try bytes.write(to: file)
        let game = Game(terrain: false)
        try game.register(SceneAsset(kind: "model", path: "Rig.glb"), as: "Rig", assetRoot: folder)
        try game.upsert(Entity(id: "Lead", mesh: "Rig", position: .zero))
        try game.clone("Lead", as: "Twin", offset: D3(3,0,0))
        let source = try XCTUnwrap(game.model("Rig"))
        let charts = MeshUnwrapOptions(method: .seams, seams: [SIMD2<UInt32>(1, 2)])
        try game.modelShape(.unwrappedModel("Rig", parts: [0], options: charts), as: "Laid")
        let laid = try XCTUnwrap(game.model("Laid"))
        XCTAssertGreaterThan(laid.parts[0].mesh.vertices.count, 4)
        XCTAssertTrue(laid.parts[1].mesh === source.parts[1].mesh)
        XCTAssertTrue(laid.parts[0].mesh.vertices.contains { $0.uv != .zero })
        func checkPose(_ model: Model) throws {
            XCTAssertEqual(model.skinnedPartIndices, [0, 1])
            XCTAssertEqual(model.animations, ["Swing"])
            XCTAssertEqual(model.parts.map(\.nodeName), ["Torso", "Torso"])
            XCTAssertEqual(model.parts.map(\.materialName), ["Coat", "Trim"])
            let posed = model.parts(animation: "Swing", time: 0.5)
            for (i, rest) in model.parts[0].mesh.vertices.enumerated() {
                let moving = posed[0].mesh.vertices[i]
                XCTAssertEqual(moving.uv, rest.uv)
                XCTAssertEqual(moving.position.y - rest.position.y, rest.position.x, accuracy: 0.0001)
                XCTAssertEqual(moving.position.z - rest.position.z, rest.position.x * 0.5, accuracy: 0.0001)
            }
        }
        try checkPose(laid)
        let assignment = try game.editMeshes(["Lead"], edits: [PolyEdit(kind: "transform", offset: V3(0, 0, 1))])
        let key = try XCTUnwrap(assignment["Lead"])
        XCTAssertEqual(game.entities["Twin"]?.mesh, "Rig")
        let moved = try XCTUnwrap(game.model(key))
        XCTAssertTrue(moved.parts[1].mesh === source.parts[1].mesh)
        try checkPose(moved)
        var stack = try XCTUnwrap(game.shapes[key])
        stack.edits = [PolyEdit(kind: "subdivide", count: 1)]
        try game.modelShape(stack, as: key)
        let split = try XCTUnwrap(game.model(key))
        XCTAssertGreaterThan(split.parts[0].mesh.vertices.count, 4)
        try checkPose(split)
        try game.clone("Lead", as: "Linked")
        let before = try game.save()
        XCTAssertThrowsError(try game.applyShapeEdits(key))
        XCTAssertEqual(game.shapes[key], stack)
        let loaded = Game(terrain: false)
        try loaded.load(before, assetRoot: folder)
        XCTAssertEqual(loaded.entities["Linked"]?.mesh, key)
        XCTAssertEqual(loaded.shapes[key], stack)
        try checkPose(try XCTUnwrap(loaded.model(key)))
        try checkPose(try XCTUnwrap(loaded.model("Laid")))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testCubicTimeScalingAndExactStepBoundary() throws {
        var f = Fixture()
        f.triangle()
        let times = f.floats([0,2], "SCALAR", 2)
        let translations = f.floats([0,0,0, 0,0,0, 4,0,0, 0,0,0, 0,0,0, 0,0,0], "VEC3", 6)
        let steps = f.floats([0,1,2], "SCALAR", 3)
        let scales = f.floats([1,1,1, 3,3,3, 1,1,1], "VEC3", 3)
        let samplers: [Object] = [["input": times, "output": translations, "interpolation": "CUBICSPLINE"],
                                  ["input": steps, "output": scales, "interpolation": "STEP"]]
        let channels: [Object] = [["sampler": 0, "target": ["node": 0, "path": "translation"] as Object],
                                  ["sampler": 1, "target": ["node": 0, "path": "scale"] as Object]]
        f.document["animations"] = [["name": "Pulse", "samplers": samplers, "channels": channels] as Object]
        let model = try Model(data: f.encode(), baseURL: root)
        let mesh = model.parts(animation: "Pulse", time: 1)[0].mesh
        XCTAssertEqual(mesh.vertices[0].position, V3(1,0,0))
        XCTAssertEqual(mesh.vertices[1].position, V3(4,0,0))
        XCTAssertEqual(model.parts(animation: "Pulse", time: 2)[0].mesh.vertices[1].position, V3(1,0,0))
    }

    func testMalformedGraphIndicesAndAccessorBoundsThrow() throws {
        var f = Fixture()
        f.triangle()
        var cycle = f
        cycle.document["nodes"] = [["children": [1]], ["children": [0]]]
        XCTAssertThrowsError(try Model(data: cycle.encode(), baseURL: root))
        var overflow = f
        overflow.accessors[0]["byteOffset"] = Int.max
        XCTAssertThrowsError(try Model(data: overflow.encode(), baseURL: root))
        let indices = f.view(Data([0,1,3]))
        f.accessors.append(["bufferView": indices, "count": 3, "type": "SCALAR", "componentType": 5121])
        let primitive: Object = ["attributes": ["POSITION": 0], "indices": 1]
        f.document["meshes"] = [["primitives": [primitive]]]
        XCTAssertThrowsError(try Model(data: f.encode(glb: true), baseURL: root))
    }
}
