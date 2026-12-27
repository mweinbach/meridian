import Foundation
import XCTest
@testable import Meridian
#if os(macOS)
import Metal
#endif

final class ShaderGraphTests: XCTestCase {
    private func tiles(_ frequency: TextureValue) throws -> VisualMaterial {
        var m = VisualMaterial()
        m.shaderGraph = try ShaderGraph(nodes: [
            "move": TextureNode("mapping", ["scale": .list([2, 1]), "offset": .list([-0.5, 0])]),
            "pattern": TextureNode("checker", ["uv": "move", "frequency": frequency]),
            "red": TextureNode("color", ["value": .list([1, 0, 0])]),
            "blue": TextureNode("color", ["value": "#0000ff"]),
            "mix": TextureNode("mix", ["a": "red", "b": "blue", "factor": "pattern"]),
            "angle": TextureNode("facing"), "rim": TextureNode("invert", ["x": "angle"]),
            "metal": TextureNode("multiply", ["a": "rim", "b": "pattern"])
        ], outputs: ["color": "mix", "roughness": "angle", "metallic": "metal"])
        return m
    }

    func testCoordinateColorAndViewDependentSurface() throws {
        let shader = try XCTUnwrap(tiles(2).shader(textures: [:]))
        let front = shader.sample(uv: V2(0.30, 0.1), facing: 1, roughness: 0.5, metallic: 0)
        let edge = shader.sample(uv: V2(0.60, 0.1), facing: -0.25, roughness: 0.5, metallic: 0)
        XCTAssertEqual(front.tint, V3(1,0,0))
        XCTAssertEqual(front.roughness, 1)
        XCTAssertEqual(edge.tint, V3(0,0,1))
        XCTAssertEqual(edge.roughness, 0.25)
        XCTAssertEqual(edge.metallic, 0.75)
        let flipped = try XCTUnwrap(tiles(4).shader(textures: [:]))
        XCTAssertEqual(flipped.sample(uv: V2(0.60, 0.1), facing: 1, roughness: 0, metallic: 0).tint, V3(1,0,0))
        XCTAssertEqual(shader.sample(uv: V2(0, 0), facing: 1, roughness: 0, metallic: 0).tint, V3(0,0,1))
    }

    func testInvalidProgramsAreRejectedIncludingDisconnectedCycles() throws {
        func reject(_ nodes: [String: TextureNode], _ outputs: [String: String] = [:]) {
            XCTAssertThrowsError(try ShaderGraph(nodes: nodes, outputs: outputs))
        }
        reject(["a": TextureNode("invert", ["x":"b"]), "b": TextureNode("invert", ["x":"a"])])
        reject(["a": TextureNode("uv")], ["roughness":"a"])
        reject(["a": TextureNode("scalar"), "b": TextureNode("wave", ["uv":"a"])])
        reject(["p": TextureNode("image", ["texture": ""])])
        reject(["p": TextureNode("scalar", ["value": .number(.infinity)])])
        reject(["p": TextureNode("wave", ["frequncy": 4])])
        reject(["p": TextureNode("color", ["value": .list([1, 2, 3])])])
        reject(["p": TextureNode("mapping", ["offset": .list([0])])])
        reject(["p": TextureNode("unknown")])
        reject(["p": TextureNode("add", ["a":"gone"])])
        reject([:], ["base":"a"])
        reject(Dictionary(uniqueKeysWithValues: (0...ShaderGraph.maxNodes).map { ("v\($0)", TextureNode("scalar")) }))
        reject(Dictionary(uniqueKeysWithValues: (0...ShaderGraph.maxImages).map {
            ("map\($0)", TextureNode("image", ["texture": .text("image\($0)")]))
        }))
        let damaged = Data(#"{"shaderGraph":{"nodes":{"x":{"kind":"invert","x":"x"}},"outputs":{}}}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(VisualMaterial.self, from: damaged))
        let old = try JSONDecoder().decode(VisualMaterial.self, from: Data("{}".utf8))
        XCTAssertNil(old.shaderGraph)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("shaderGraph"))
    }

    func testImageLookupLibraryReloadInlinePinsAndLiveDraws() throws {
        let game = Game(seed: 5, terrain: false)
        var look = VisualMaterial()
        look.shaderGraph = try ShaderGraph(nodes: [
            "map": TextureNode("image", ["texture":"stripes"]),
            "half": TextureNode("scalar", ["value":0.5])
        ], outputs: ["color":"map", "metallic":"half", "roughness":"half"])
        XCTAssertThrowsError(try game.setVisualMaterial(look, named: "Stripes"))
        XCTAssertNil(game.visualMaterials["Stripes"])
        let image = try Texture2D(width: 2, height: 1, pixels: [V4(1,0,0,1), V4(0,1,0,1)])
        game.register(texture: image, as: "stripes")
        try game.setVisualMaterial(look, named: "Stripes")
        var object = Entity(id: "cube", position: .zero)
        object.visualMaterial = "Stripes"
        object.materialOverrides = ["metallic"]
        object.roughness = 0.25
        try game.upsert(object)
        func draw(_ g: Game) throws -> ShaderProgram {
            let e = try XCTUnwrap(g.entities["cube"])
            return try XCTUnwrap(g.draws(for: e).first?.material.shader)
        }
        let initial = try draw(game)
        let left = initial.sample(uv: V2(0.25,0.5), facing: 1, roughness: 0.25, metallic: 0)
        XCTAssertEqual(left.tint, V3(1,0,0))
        XCTAssertEqual(left.roughness, 0.25)
        XCTAssertEqual(left.metallic, 0)
        let extracted = try game.extractVisualMaterial(from: "cube", as: "Copy")
        XCTAssertEqual(extracted.shaderGraph?.outputs, ["color": "map"])
        XCTAssertEqual(extracted.roughness, 0.25)
        let captured = try draw(game).sample(uv: V2(0.25,0.5), facing: 1, roughness: extracted.roughness, metallic: extracted.metallic)
        XCTAssertEqual(captured.tint, left.tint)
        XCTAssertEqual(captured.roughness, left.roughness)
        XCTAssertEqual(captured.metallic, left.metallic)
        try game.upsert(object)
        let data = try game.save()
        let copy = Game(seed: 5, terrain: false)
        copy.register(texture: image, as: "stripes")
        try copy.load(data)
        XCTAssertEqual(copy.visualMaterials, game.visualMaterials)
        XCTAssertEqual(try draw(copy), initial)
        XCTAssertEqual(try draw(copy).sample(uv: V2(-0.25,0.5), facing: 1, roughness: 0.25, metallic: 0).tint, V3(0,1,0))
        try copy.setVisualMaterial(tiles(3), named: "Stripes")
        XCTAssertNotEqual(try draw(copy), initial)
        try copy.setVisualMaterial(VisualMaterial(), named: "Stripes")
        XCTAssertNil(copy.draws(for: object).first?.material.shader)
    }

    /// The same renderer, mesh and instance survive a material edit. A uniform
    /// white sky makes a red/blue channel swap independent of the sun angle.
    private func checkFrames(_ draw: (RenderScene, RenderSettings) throws -> HDRFrame) throws {
        let settings = try RenderSettings(width: 16, height: 16)
        let mesh = Mesh.sphere(segments: 12), eye = D3(0,0,3)
        let camera = Camera(position: eye, yaw: 0, pitch: 0, fovY: 0.5, near: 0.05, far: 100)
        let white = try Texture2D(width: 2, height: 1, pixels: [V4](repeating: V4(repeating: 1), count: 2))
        let lighting = ImageLighting(probe: EnvironmentProbe(panorama: white), sky: SkyLight(map: "white"))
        func pixel(_ color: TextureValue) throws -> V3 {
            var look = VisualMaterial()
            look.shaderGraph = try ShaderGraph(nodes: [
                "paint": TextureNode("color", ["value": color]),
                "image": TextureNode("image", ["texture": "white"]),
                "finish": TextureNode("tint", ["a":"paint", "b":"image"]),
                "facing": TextureNode("facing"), "pattern": TextureNode("checker", ["frequency":4]),
                "grain": TextureNode("multiply", ["a":"facing", "b":"pattern"]),
                "wet": TextureNode("noise", ["frequency": 3]),
                "coat": TextureNode("maximum", ["a":"grain", "b":"wet"]),
                "scale": TextureNode("scalar", ["value":0.002]),
                "rain": TextureNode("multiply", ["a":"wet", "b":"scale"])
            ], outputs: ["color":"finish", "roughness":"coat", "bump":"rain", "emission":"finish"], bakeSize: 64)
            var m = Material()
            let program = try XCTUnwrap(look.shader(textures: ["white":white]))
            program.resolve(into: &m, emissionStrength: 0.2)
            XCTAssertNotNil(m.shader)
            XCTAssertNotNil(m.normalMap)
            XCTAssertNotNil(m.emissionMap)
            let item = Draw(mesh: mesh, material: m, offset: -V3(eye))
            var scene = RenderScene(camera: camera, draws: [item], sunColor: .zero, fogDensity: 0)
            scene.imageLighting = lighting
            return try draw(scene, settings).pixels[8 * 16 + 8]
        }
        let red = try pixel("#ff0000"), blue = try pixel("#0000ff")
        XCTAssertGreaterThan(red.x, red.z)
        XCTAssertGreaterThan(blue.z, blue.x)
    }

    func testSoftwareAndCPUPathTraceLiveChange() throws {
        let raster = SoftwareRenderer(), path = RayRenderer()
        try checkFrames { raster.render($0, settings: $1) }
        try checkFrames { try path.render($0, settings: $1, samples: 4, bounces: 2) }
    }

    #if os(macOS)
    func testMetalRasterLiveChange() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let raster = try MetalRenderer()
        try checkFrames { try raster.render($0, settings: $1) }
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, *), DirectMetalRenderer.isSupported {
            let direct = try DirectMetalRenderer()
            try checkFrames { try direct.render($0, settings: $1) }
        }
        #endif
    }

    func testMetalRayLiveChange() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
              device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2 else {
            throw XCTSkip("No Metal ray tracing")
        }
        let path = try MetalRayRenderer()
        try checkFrames { try path.render($0, settings: $1, samples: 4, bounces: 2) }
    }
    #endif
}
