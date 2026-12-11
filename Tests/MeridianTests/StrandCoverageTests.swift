import Foundation
import XCTest
@_spi(MeridianShaders) @testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class StrandCoverageTests: XCTestCase {
    private func ribbon(_ width: Float = 0.0002) -> Mesh {
        var vertices: [Vertex] = []
        for y: Float in [0.04, 0, -0.04] {
            for x: Float in [-0.5, 0.5] {
                vertices.append(Vertex(position: V3(x * width, y, 0), normal: V3(0, 0, -1),
                                       uv: V2(x + 0.5, y / 0.08 + 0.5)))
            }
        }
        return Mesh(vertices: vertices, indices: [0, 1, 2, 1, 3, 2, 2, 3, 4, 3, 5, 4], strandColumns: 2)
    }

    private func groom(_ width: Float) throws -> Mesh {
        try HairGroom(origin: V3(0, 0, -0.03),
                      guides: [.init(points: [V3(0, 0.04, 0), V3(0, -0.04, 0)], width: width,
                                     response: 0, taper: 0)]).build()
    }

    func testTaggedGLBStripsRetainRowLayoutAcrossDeformation() throws {
        let mesh = ribbon()
        XCTAssertTrue(Mesh.isStrandStrip(mesh.vertices, mesh.indices))
        XCTAssertFalse(Mesh.isStrandStrip(mesh.vertices, [0, 2, 1, 1, 2, 3]))
        XCTAssertFalse(Mesh.isStrandStrip(ribbon(0.005).vertices, mesh.indices))
        let game = Game(terrain: false)
        game.register(mesh: mesh, as: "lashes")
        try game.upsert(Entity(id: "eye", mesh: "lashes", position: .zero, shading: .hair))
        let data = try game.exportGLB(entity: "eye")
        let model = try Model(data: data, baseURL: FileManager.default.temporaryDirectory)
        let imported = try XCTUnwrap(model.parts.first?.mesh)
        XCTAssertEqual(imported.topology.strandColumns, 2)
        XCTAssertEqual(imported.applyingTransform(scale: V3(repeating: 1), pitch: 0.14, roll: -0.2).topology.strandColumns, 2)
        XCTAssertEqual(try groom(0.0002).topology.strandColumns, 3)
        XCTAssertEqual(try groom(0.007).topology.strandColumns, 0)
    }

    func testFineGroomTracksPhysicalUVRepeatAcrossScaleAndRemapping() throws {
        let strand = try groom(0.0002)
        let units = Vertex.encodedRepeat(0.08 / 0.992)
        XCTAssertGreaterThan(units, 0)
        XCTAssertTrue(strand.vertices.allSatisfy { $0.strandRepeat == units })
        let tilted = strand.applyingTransform(scale: V3(1,2,1), pitch: 0.2, roll: 0.4)
        XCTAssertTrue(tilted.vertices.allSatisfy { $0.strandRepeat == 2 * units })
        let tiled = tilted.mapped(UVMapping(scale: V2(1,-2)), scale: V3(repeating: 1))
        XCTAssertTrue(tiled.vertices.allSatisfy { $0.strandRepeat == units })
        let rotated = strand.mapped(UVMapping(rotation: 0.25), scale: V3(repeating: 1))
        XCTAssertTrue(rotated.vertices.allSatisfy { $0.strandRepeat == 0 })
        XCTAssertTrue(try groom(0.007).vertices.allSatisfy { $0.strandRepeat == 0 })
        XCTAssertEqual(Vertex.encodedRepeat(5), 0)
    }

    #if canImport(MetalKit)
    @MainActor func testTexturedUnderlayerMatchesFromFirstFrame() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_VERIFY_MARA"] == "1",
                          "Set MERIDIAN_VERIFY_MARA=1 to check the production groom")
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let art = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Breakwater/Art")
        let guide = try Data(contentsOf: art.appendingPathComponent("Models/Mara/Silk.groom.json"))
        let mesh = try JSONDecoder().decode(HairGroom.self, from: guide).build()
        let map = try Texture2D(data: Data(contentsOf: art.appendingPathComponent("Surfaces/Mara/CopperFibers.png")))
        let camera = Camera(fovY: 0.39, near: 0.02)
        let fibers = Draw(mesh: mesh, material: Material(roughness: 0.53, albedo: map, kind: .hair),
                          offset: V3(0,-0.03,-0.74), yaw: 0.35)
        let scene = RenderScene(camera: camera, draws: [fibers], fogDensity: 0)
        let settings = try RenderSettings(width: 1024, height: 768)
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            let first = try renderer.render(scene, settings: settings)
            let repeated = try renderer.render(scene, settings: settings)
            XCTAssertTrue(first.pixels == repeated.pixels, renderer.name)
            XCTAssertTrue(first.pixels.contains { $0.x > 0 && $0.x > $0.z })
        }
    }

    func testOpaqueCardsKeepDepthAndShadowsWhileStrandsPrecedeRain() throws {
        let mesh = try groom(0.0002)
        let strand = Draw(mesh: mesh, material: Material(kind: .hair), offset: V3(0, 0, -1))
        let card = Draw(mesh: mesh, material: Material(kind: .hair, alphaCutoff: 0.34), offset: V3(0, 0, -1))
        let rain = Draw(mesh: mesh, material: Material(kind: .rain), offset: V3(0, 0, -1))
        let scene = RenderScene(camera: Camera(), draws: [rain, strand, card])
        let frame = MetalFrame(scene, width: 96, height: 64)
        XCTAssertEqual(frame.draws.map(\.material.alphaCutoff), [0.34])
        XCTAssertEqual(frame.casters.map(\.material.alphaCutoff), [0.34])
        XCTAssertEqual(frame.overlays.map(\.material.kind), [.hair, .rain])
        XCTAssertEqual(MemoryLayout<Vertex>.stride, 48)
    }

    func testFractionalWidthMotionLayeringDepthAndFocus() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let settings = try RenderSettings(width: 81, height: 81)
        let fiber = ribbon()
        let guide = try groom(0.0002)
        let black = EnvironmentProbe(panorama: try Texture2D(width: 1, height: 1, pixels: [.zero]))
        func draw(_ mesh: Mesh, x: Float = 0, z: Float = 1, color: V3 = V3(1, 0, 0)) -> Draw {
            Draw(mesh: mesh, material: Material(color: .zero, emission: color, kind: .hair),
                 offset: V3(x * 0.001, 0, -z))
        }
        func check(_ render: (RenderScene) throws -> HDRFrame) throws {
            func row(_ draws: [Draw], focus: Float? = nil) throws -> [V3] {
                var camera = Camera(fovY: 2 * atanf(0.0405))
                camera.lens = focus.map { CameraLens(fStop: 10, focusDistance: $0) }
                var scene = RenderScene(camera: camera, draws: draws, sunColor: .zero, fogDensity: 0)
                scene.imageLighting = ImageLighting(probe: black, sky: SkyLight(map: "black"))
                let image = try render(scene)
                return Array(image.pixels[(40 * 81)..<(41 * 81)])
            }
            // A 0.2 mm strand at one metre projects to 0.2 pixels. Its
            // integrated coverage must not blink as its center crosses a pixel.
            for mesh in [fiber, guide] {
                for shift: Float in [0, 0.25, 0.5, 0.75, 1] {
                    let pixels = try row([draw(mesh, x: shift)])
                    XCTAssertEqual(pixels.reduce(0) { $0 + $1.x }, 0.2, accuracy: 0.002)
                    XCTAssertLessThan(pixels.map(\.x).max()!, 0.201)
                }
            }
            let red = draw(fiber)
            let green = draw(fiber, z: 0.8, color: V3(0, 1, 0))
            let a = try row([red, green]), b = try row([green, red])
            XCTAssertEqual(a, b)
            XCTAssertGreaterThan(a[40].y, a[40].x)
            XCTAssertGreaterThan(a[40].x, 0.12)
            let wall = Draw(mesh: .cube(), material: Material(color: .zero, emission: V3(0, 0, 1)),
                            offset: V3(0, 0, -0.5), scale: V3(1, 1, 0.1))
            XCTAssertEqual(try row([red, wall])[40], V3(0, 0, 1))
            let sharp = try row([red], focus: 1), soft = try row([red], focus: 1.5)
            XCTAssertGreaterThan(sharp[40].x, 0.18)
            XCTAssertLessThan(soft[40].x, sharp[40].x * 0.4)
            XCTAssertGreaterThan(soft[43].x, 0.005)
            XCTAssertEqual(soft.reduce(0) { $0 + $1.x }, 0.2, accuracy: 0.003)
        }
        let raster = try MetalRenderer()
        try check { try raster.render($0, settings: settings) }
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let direct = try DirectMetalRenderer()
            try check { try direct.render($0, settings: settings) }
        }
        #endif
    }
    #endif
}
