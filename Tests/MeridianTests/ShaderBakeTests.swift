import Foundation
import XCTest
@testable import Meridian

final class ShaderBakeTests: XCTestCase {
    private func bind(_ nodes: [String: TextureNode], _ outputs: [String: String],
                      textures: [String: Texture2D] = [:]) throws -> ShaderProgram {
        var look = VisualMaterial()
        look.shaderGraph = try ShaderGraph(nodes: nodes, outputs: outputs, bakeSize: 64)
        return try XCTUnwrap(look.shader(textures: textures))
    }

    func testOldDocumentDefaultsAndTypedValidation() throws {
        let legacy = Data(#"{"nodes":{"v":{"kind":"scalar","value":0.2}},"outputs":{"roughness":"v"}}"#.utf8)
        let graph = try JSONDecoder().decode(ShaderGraph.self, from: legacy)
        XCTAssertEqual(graph.bakeSize, 256)
        let bytes = try JSONEncoder().encode(graph)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("bakeSize"))
        XCTAssertEqual(try JSONDecoder().decode(ShaderGraph.self, from: bytes), graph)
        XCTAssertThrowsError(try ShaderGraph(nodes: [:], outputs: [:], bakeSize: 8192))
        XCTAssertThrowsError(try ShaderGraph(nodes: ["c": TextureNode("color")], outputs: ["normal":"c"]))
        XCTAssertThrowsError(try ShaderGraph(nodes: ["i": TextureNode("normalImage", ["texture":"N"])],
                                            outputs: ["color":"i"]))
        XCTAssertThrowsError(try ShaderGraph(nodes: ["x": TextureNode("noise", ["frequency":-1])], outputs: [:]))
        XCTAssertThrowsError(try ShaderGraph(nodes: ["n": TextureNode("rotate", ["uv":"q"]),
            "q": TextureNode("mapping", ["uv":"n"])], outputs: [:]))
        XCTAssertThrowsError(try ShaderGraph(nodes: ["eye": TextureNode("facing"),
            "t": TextureNode("invert", ["x":"eye"])], outputs: ["opacity":"t"]))
        XCTAssertThrowsError(try ShaderGraph(nodes: ["x": TextureNode("scalar")], outputs: ["emission":"x"]))
    }

    func testBoundedMathRotationAndPeriodicNoise() throws {
        let shader = try bind([
            "zero": TextureNode("scalar", ["value":0]), "one": TextureNode("scalar", ["value":1]),
            "quarter": TextureNode("scalar", ["value":0.25]),
            "turn": TextureNode("rotate", ["turns":"quarter"]), "v": TextureNode("v", ["uv":"turn"]),
            "smooth": TextureNode("smoothstep", ["low":"zero", "high":"one", "x":"quarter"]),
            "div": TextureNode("divide", ["a":"one", "b":"zero"]),
            "noise": TextureNode("noise", ["frequency":1]),
            "analytic": TextureNode("rgb", ["r":"smooth", "g":"v", "b":"noise"])
        ], ["color":"analytic", "roughness":"div"])
        func at(_ uv: V2) -> ShaderProgram.Sample {
            shader.sample(uv: uv, facing: 1, roughness: 1, metallic: 0)
        }
        let sample = at(V2(0.75,0.5))
        XCTAssertEqual(sample.tint.x, 0.15625, accuracy: 0.000001)
        XCTAssertEqual(sample.tint.y, 0.75, accuracy: 0.000001)
        XCTAssertEqual(sample.roughness, 0)
        // At the origin the lattice hash is (31 * 157 mod 251) / 250.
        XCTAssertEqual(at(.zero).tint.z, 98.0 / 250.0, accuracy: 0.00001)
        for x in -16...16 {
            let uv = V2(Float(x) / 8, -0.375)
            let n = at(uv).tint.z
            XCTAssertTrue((0...1).contains(n))
            XCTAssertEqual(n, at(uv + V2(251,0)).tint.z, accuracy: 0.00001)
        }
    }

    func testUVLayersComposeWithStandardMapsLightsAndAlpha() throws {
        let shader = try bind([
            "unit": TextureNode("u"), "quarter": TextureNode("scalar", ["value":0.25]),
            "flat": TextureNode("color", ["value":.list([0.5,0.5,1])]),
            "normal": TextureNode("normalMap", ["color":"flat"]),
            "flame": TextureNode("color", ["value":.list([1,0.5,0.125])]),
            "four": TextureNode("scalar", ["value":4]),
            "radiance": TextureNode("scaleColor", ["color":"flame", "strength":"four"])
        ], ["emission":"radiance", "normal":"normal", "bump":"unit",
            "transmission":"quarter", "opacity":"unit", "displacement":"quarter"])
        let half = try Texture2D(width: 1, height: 1, pixels: [V4(repeating: 0.5)])
        var base = Material()
        base.opacity = 0.6
        base.transmission = 0.8
        base.opacityMap = half
        base.transmissionMap = half
        let resolved = try shader.bake(over: base, size: 16, emissionStrength: 2)
        XCTAssertNil(resolved.shader)
        XCTAssertEqual(resolved.emission, V3(repeating: 2))
        XCTAssertEqual(resolved.emitted(at: V2(0.5,0.5)), V3(8,4,1))
        XCTAssertEqual(resolved.opacity, 0.6)
        XCTAssertEqual(resolved.transmission, 0.8)
        XCTAssertEqual(try XCTUnwrap(resolved.opacityMap).sample(V2(0.5,0.5), lod: 0).x, 0.25, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(resolved.transmissionMap).sample(.zero, lod: 0).x, 0.125, accuracy: 0.00001)
        let pass = PrincipledMath.shadowPass(material: resolved, cosTheta: 1, scale: V3(repeating: 1), uv: V2(0.5,0.5))
        // 1 - 0.6 * 0.25 straight-through coverage plus dielectric transmission
        // through the covered portion. Untinted IOR 1.5 gives F0 = 0.04.
        let expected: Float = 0.85 + 0.15 * 0.8 * 0.125 * 0.96
        XCTAssertEqual(pass.x, expected, accuracy: 0.0001)
        XCTAssertEqual(pass.y, pass.x)
        let encoded = try XCTUnwrap(resolved.normalMap).sample(V2(0.5,0.5), lod: 0)
        let slope = 0.5 / sqrtf(2)
        XCTAssertEqual(encoded.x, 0.5 - slope, accuracy: 0.0001)
        XCTAssertEqual(encoded.y, 0.5, accuracy: 0.0001)
        XCTAssertEqual(encoded.z, 0.5 + slope, accuracy: 0.0001)
        let mesh = Mesh.sphere(segments: 12)
        let draw = Draw(mesh: mesh, material: resolved, offset: .zero)
        XCTAssertEqual(length(draw.mesh.vertices[0].position), 1.25, accuracy: 0.0001)
        XCTAssertEqual(length(mesh.vertices[0].position), 1, accuracy: 0.0001)
        XCTAssertTrue(draw.mesh === Draw(mesh: mesh, material: resolved, offset: .zero).mesh)
        XCTAssertEqual(draw.replacing(mesh: draw.mesh).mesh.vertices[0].position, draw.mesh.vertices[0].position)
        XCTAssertGreaterThan(RayEmitters([draw]).total, 0)
        base.alphaCutoff = 0.5
        base.albedo = half
        let cutout = try shader.bake(over: base, size: 16)
        XCTAssertTrue(cutout.opacityMap === half)
        let map = try XCTUnwrap(cutout.albedo)
        XCTAssertEqual(map.sample(V2(0.25,0.5), lod: 0).w, 0.125, accuracy: 0.0001)
        XCTAssertEqual(map.sample(V2(0.75,0.5), lod: 0).w, 0.375, accuracy: 0.0001)
    }

    func testLargeNetworkDoesNotReachTheDeviceAndHonorsPins() throws {
        var nodes = ["u": TextureNode("u")], id = "u"
        for i in 1...24 {
            let next = "flip\(i)"
            nodes[next] = TextureNode("invert", ["x": .text(id)])
            id = next
        }
        var look = VisualMaterial()
        let graph = try ShaderGraph(nodes: nodes, outputs: ["roughness":id, "metallic":id], bakeSize: 64)
        XCTAssertEqual(graph.liveCount, 0)
        XCTAssertTrue(graph.diagnostics().contains { $0.contains("Metal") })
        look.shaderGraph = graph
        var e = Entity(id: "pinned", position: .zero)
        e.materialOverrides = ["metallic"]
        let shader = try XCTUnwrap(look.shader(textures: [:], entity: e))
        var m = Material()
        shader.resolve(into: &m)
        XCTAssertNil(m.shader)
        XCTAssertEqual(m.metallic, 0)
        let packed = try XCTUnwrap(m.orm)
        let texel = packed.sample(V2(0.25,0.25), lod: 0)
        XCTAssertEqual(texel, V4(1,0.25,1,1))
        var again = Material()
        shader.resolve(into: &again)
        XCTAssertTrue(again.orm === packed)
        nodes["eye"] = TextureNode("facing")
        XCTAssertThrowsError(try ShaderGraph(nodes: nodes, outputs: ["metallic":id, "roughness":"eye"]))
    }

    func testSixImagesAndViewDependentHybridRetainLivePrefix() throws {
        var nodes = ["eye":TextureNode("facing")], images = [String: Texture2D]()
        var last = "i0"
        for i in 0..<6 {
            let key = "i\(i)"
            nodes[key] = TextureNode("image", ["texture":.text(key)])
            images[key] = try Texture2D(width: 1, height: 1, pixels: [V4(0.5,1,1,1)])
            if i > 0 {
                let id = "chain\(i)"
                nodes[id] = TextureNode("tint", ["a":.text(last), "b":.text(key)])
                last = id
            }
        }
        let shader = try bind(nodes, ["emission":last, "roughness":"eye"], textures: images)
        var m = Material()
        shader.resolve(into: &m)
        XCTAssertNotNil(m.shader)
        XCTAssertEqual(shader.graph.liveCount, 1)
        XCTAssertEqual(shader.graph.liveImages, 0)
        XCTAssertEqual(m.emitted(at: .zero).x, 1.0 / 64, accuracy: 0.00001)
        XCTAssertThrowsError(try shader.bake(over: Material()))
        let frozen = try shader.bake(over: Material(), size: 4, facing: 0.2)
        XCTAssertEqual(try XCTUnwrap(frozen.orm).sample(.zero, lod: 0).y, 0.2, accuracy: 0.00001)
        images["i0"] = try Texture2D(width: 1, height: 1, pixels: [V4(0,1,1,1)])
        var edited = Material()
        var refreshed = VisualMaterial()
        refreshed.shaderGraph = shader.graph
        let updated = try XCTUnwrap(refreshed.shader(textures: images))
        updated.resolve(into: &edited)
        XCTAssertEqual(edited.emitted(at: .zero).x, 0)
        let over = try bind(nodes, ["color":last], textures: images)
        XCTAssertFalse(over.hasLiveSurface)
        XCTAssertThrowsError(try over.bake(over: Material(), size: 2048))
        XCTAssertThrowsError(try over.bake(over: Material(), facing: .nan))
    }

    func testAnimatedCloseUpAtFixedTicksPreservesHybridAndLightStrength() throws {
        let raster = SoftwareRenderer(), mesh = Mesh.sphere(segments: 24)
        let settings = try RenderSettings(width: 24, height: 24)
        let shader = try bind([
            "v": TextureNode("facing"), "a": TextureNode("noise", ["frequency":3]),
            "rough": TextureNode("multiply", ["a":"a","b":"v"]),
            "lamp": TextureNode("color", ["value":.list([1,0.25,0.125])]),
            "film": TextureNode("scalar", ["value":0.001]),
            "rain": TextureNode("multiply", ["a":"a","b":"film"])
        ], ["roughness":"rough", "bump":"rain", "emission":"lamp"])
        var previous: Texture2D?
        var frames = [V3]()
        for tick in [0, 15, 30] {
            let time = Float(tick) / 60
            let eye = D3(0,0,2.4 - Double(time))
            let view = Camera(position: eye, yaw: 0, pitch: 0, fovY: 0.46, near: 0.05, far: 20)
            var m = Material(color: .zero)
            shader.resolve(into: &m, emissionStrength: 1 + 4 * time)
            if let previous { XCTAssertTrue(m.emissionMap === previous) }
            previous = m.emissionMap
            XCTAssertEqual(m.emitted(at: .zero).x, 1 + 4 * time)
            let live = try XCTUnwrap(m.shader)
            let grazing = live.liveSample(uv: .zero, facing: 0, roughness: 1, metallic: 0)
            XCTAssertEqual(grazing.roughness, 0)
            let item = Draw(mesh: mesh, material: m, offset: -V3(eye))
            let scene = RenderScene(camera: view, draws: [item], sunColor: .zero, fogDensity: 0)
            let frame = raster.render(scene, settings: settings)
            let center = frame.pixels[12 * 24 + 12]
            XCTAssertTrue(center.x.isFinite && center.y.isFinite && center.z.isFinite)
            XCTAssertGreaterThan(center.x, center.z)
            frames.append(center)
        }
        XCTAssertGreaterThan(frames[1].x, frames[0].x)
        XCTAssertGreaterThan(frames[2].x, frames[1].x)
    }

    func testUSDUsesUVChannelsWithoutMutatingTheScene() throws {
        let game = Game(terrain: false)
        var look = VisualMaterial()
        look.shaderGraph = try ShaderGraph(nodes: [
            "noise": TextureNode("noise"), "shade": TextureNode("scalar", ["value":0.4]),
            "rgb": TextureNode("color", ["value":.list([1,0.5,0.25])])
        ], outputs: ["color":"rgb", "emission":"rgb", "roughness":"shade", "bump":"noise",
                     "opacity":"shade", "transmission":"shade"], bakeSize: 64)
        try game.setVisualMaterial(look, named: "RainGlass")
        var prop = Entity(id: "Globe", position: .zero)
        prop.visualMaterial = "RainGlass"
        try game.upsert(prop)
        let snapshot = try game.save()
        let stage = try game.exportUSD()
        XCTAssertTrue(stage.layer.contains("inputs:normal.connect"))
        XCTAssertTrue(stage.layer.contains("inputs:roughness.connect"))
        XCTAssertTrue(stage.layer.contains("inputs:diffuseColor.connect"))
        XCTAssertTrue(stage.layer.contains("inputs:emissiveColor.connect"))
        XCTAssertTrue(stage.layer.contains("inputs:opacity.connect"))
        XCTAssertTrue(stage.layer.contains("meridian:transmissionMap"))
        XCTAssertGreaterThanOrEqual(stage.files.count, 6)
        XCTAssertEqual(try game.save(), snapshot)
    }

    func testUVProgramBindsColorsAndPackedFactorsOnPortableDraws() throws {
        let shader = try bind(["blue": TextureNode("color", ["value":"#0000ff"]),
            "q": TextureNode("scalar", ["value":0.25]), "one": TextureNode("scalar", ["value":1])],
            ["color":"blue", "roughness":"q", "metallic":"one", "opacity":"q"])
        let pixel = V4(0.4,0.6,0.8,0.2)
        let base = try Texture2D(width: 1, height: 1, pixels: [pixel])
        var m = Material()
        m.albedo = base
        m.orm = base
        shader.resolve(into: &m)
        let flattened = m.portableSurface
        XCTAssertNil(flattened.shader)
        XCTAssertTrue(flattened.opacityMap === m.opacityMap)
        XCTAssertEqual(try XCTUnwrap(flattened.albedo).sample(.zero, lod: 0), V4(0,0,0.8,0.2))
        XCTAssertEqual(try XCTUnwrap(flattened.orm).sample(.zero, lod: 0), V4(0.4,0.15,0.8,0.2))
        XCTAssertEqual(flattened.roughness, 1)
        XCTAssertEqual(flattened.metallic, 1)
        XCTAssertTrue(m.albedo === base)
        XCTAssertTrue(m.orm === base)
        XCTAssertNotNil(m.shader)
    }
}
