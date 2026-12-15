import Foundation
import XCTest
@testable import Meridian

final class GlassTests: XCTestCase {
    private let white = V3(repeating: 1)
    // Air to n=1.52, with the infinite series of internal reflections.
    private let reflectance: Float = 0.08168197

    private func pane(_ depth: Float, _ material: Material, x: Float = 0,
                      halfWidth: Float = 8, yaw: Float = 0, reversed: Bool = false) -> Draw {
        let points = [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)]
        let vertices = points.map { p in
            Vertex(position: V3(p.x, p.y, 0), normal: V3(0, 0, reversed ? -1 : 1),
                   uv: material.kind == .liquid ? .zero : p * 0.5 + 0.5)
        }
        let mesh = Mesh(vertices: vertices, indices: reversed ? [0, 2, 1, 0, 3, 2] : [0, 1, 2, 0, 2, 3])
        return Draw(mesh: mesh, material: material, offset: V3(x, 0, -depth),
                    scale: V3(halfWidth, 8, 1), yaw: yaw)
    }

    private func scene(_ draws: [Draw], sky: V3 = .zero, background: Float = 1,
                       fov: Float = 0.8, far: Float = 100, fog: Float = 0, pitch: Float = 0) throws -> RenderScene {
        var scene = RenderScene(camera: Camera(pitch: pitch, fovY: fov, far: far), draws: draws,
                                sunColor: .zero, fogDensity: fog)
        let map = try Texture2D(width: 2, height: 1, pixels: [V4(sky, 1), V4(sky, 1)])
        scene.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: map),
                                            sky: SkyLight(map: "uniform", background: background))
        return scene
    }

    /// A flat colour to look at through the glass. It lights nothing, so a
    /// pixel is exactly what lies behind it.
    private func glow(_ color: V3) -> Material {
        var material = Material(color: .zero, metallic: 1, emission: color)
        material.emissionLight = false
        return material
    }

    private func raster(_ scene: RenderScene, size: Int = 1) throws -> [V3] {
        SoftwareRenderer().render(scene, settings: try RenderSettings(width: size, height: size)).pixels
    }

    private func trace(_ scene: RenderScene, samples: Int = 1, bounces: Int = 1, size: Int = 1) throws -> [V3] {
        try RayRenderer().render(scene, settings: RenderSettings(width: size, height: size),
                                 samples: samples, bounces: bounces).pixels
    }

    func testTwoInterfacesReflectAtNormalIncidenceAndBothSidesMatch() throws {
        let glass = Material(roughness: 0.14, kind: .glass)
        XCTAssertEqual(ThinGlass.reflectance(1), reflectance, accuracy: 1e-6)
        XCTAssertEqual(ThinGlass.reflectance(0), 1)
        for reversed in [false, true] {
            let normal = try scene([pane(2, glass, reversed: reversed)], sky: white, background: 0, fov: 0.02)
            let grazing = try scene([pane(2, glass, yaw: acosf(0.2), reversed: reversed)],
                                    sky: white, background: 0, fov: 0.02)
            XCTAssertEqual(try raster(normal)[0].x, reflectance, accuracy: 1e-5)
            XCTAssertEqual(try trace(normal, samples: 96)[0].x, reflectance, accuracy: 0.003)
            XCTAssertGreaterThan(try raster(grazing)[0].x, 0.45)
            XCTAssertGreaterThan(try trace(grazing, samples: 128)[0].x, 0.42)
        }
    }

    func testLinearTransmissionIgnoresMetalTracksFogOnceAndRespectsCameraFar() throws {
        let tint = V3(0.95, 0.9, 0.85), paint = V3(0.75, 0.5, 1), light = V3(4, 1, 2)
        let map = try Texture2D(width: 1, height: 1, pixels: [V4(paint, 1)])
        let orm = try Texture2D(width: 1, height: 1, pixels: [V4(0, 0.5, 1, 1)])
        let rear = pane(4, glow(light))
        for metal: Float in [0, 1] {
            let glass = Material(color: tint, metallic: metal, roughness: 0.28, albedo: map, kind: .glass, orm: orm)
            let draws = [pane(1, glass), rear]
            let expected = light * tint * paint * ((1 - reflectance) * expf(-0.8))
            let view = try scene(draws, fog: 0.2)
            XCTAssertLessThan(length(try raster(view)[0] - expected), 0.0001)
            XCTAssertLessThan(length(try trace(view)[0] - expected), 0.0001)
            XCTAssertEqual(try trace(scene(draws, far: 3))[0], .zero)
        }
    }

    func testSixMillimeterPlateDisplacesButDoesNotBendTheExitingRay() throws {
        let angle: Float = 0.7, c = cosf(angle), s = sinf(angle)
        let internalCosine = sqrtf(1 - (s / 1.52) * (s / 1.52))
        let shift = 0.006 * s * (1 - c / (1.52 * internalCosine))
        let expected = powf(0.6, 1 / internalCosine) * (1 - ThinGlass.reflectance(c))
        let glass = pane(0.15, Material(color: white * 0.6, roughness: 0.05, kind: .glass), yaw: angle)
        for depth: Float in [0.2, 0.4] {
            // A half-millimeter target at the same lateral offset at two
            // depths rejects a straight, undisplaced ray and a bent one.
            let stripe = pane(depth, glow(white), x: shift, halfWidth: 0.0005)
            let view = try scene([glass, stripe], fov: 0.125)
            XCTAssertEqual(try raster(view, size: 65)[32 * 65 + 32].x, expected, accuracy: 0.005)
            XCTAssertEqual(try trace(view)[0].x, expected, accuracy: 0.0001)
        }
    }

    func testTintOnlyAppliesToTheHazeBehindThePane() throws {
        let air = V3(0.4, 0.7, 0.2), tint = V3(0.2, 0.7, 0.8), target = V3(2, 0, 0)
        let plate = pane(1, Material(color: tint, roughness: 0.05, kind: .glass))
        let view = try scene([plate, pane(4, glow(target))], sky: air, fov: 0.02, fog: 0.2)
        let incoming = mix(air, target, expf(-0.6))
        let atPane = mix(incoming * tint, air, reflectance)
        let expected = mix(air, atPane, expf(-0.2))
        XCTAssertLessThan(length(try raster(view)[0] - expected), 1e-4)
        XCTAssertLessThan(length(try trace(view)[0] - expected), 0.002)
    }

    func testOpaqueFrameWinsCoplanarAndWithinPlateIntersections() throws {
        let glass = pane(1, Material(roughness: 0.14, kind: .glass))
        let wall = pane(3, glow(V3(3, 0, 0)))
        for depth: Float in [1, 1.002] {
            let post = pane(depth, glow(.zero), halfWidth: 0.02)
            for draws in [[glass, post, wall], [post, wall, glass]] {
                let view = try scene(draws)
                XCTAssertEqual(try raster(view)[0], .zero)
                XCTAssertEqual(try trace(view)[0], .zero)
            }
        }
    }

    func testDirectGlossComesFromTheFrontInterfaceOnly() throws {
        let roughness: Float = 0.38
        var view = try scene([pane(1, Material(roughness: roughness, kind: .glass))])
        view.sunDirection = V3(0, 0, 1)
        view.sunColor = white
        let expected = 0.04258 / (4 * Float.pi * powf(roughness, 4))
        XCTAssertEqual(try raster(view)[0].x, expected, accuracy: 0.002)
        XCTAssertEqual(try trace(view)[0].x, expected, accuracy: 0.002)
    }

    func testAWindowPassesDirectSunWhileItsFrameShadowsTheReceiver() throws {
        let receiver = pane(4, Material())
        func lit(_ blocker: Material?) throws -> V2 {
            let objects = blocker.map { [pane(2, $0, x: 2, halfWidth: 0.8)] } ?? []
            var view = try scene([receiver] + objects)
            view.sunDirection = normalized(V3(1, 0, 1))
            view.sunColor = white * 4
            view.shadowRadius = 8
            return try V2(raster(view)[0].x, trace(view)[0].x)
        }
        let open = try lit(nil)
        let glazed = try lit(Material(roughness: 0.14, kind: .glass))
        let framed = try lit(glow(.zero))
        for i in 0...1 {
            XCTAssertGreaterThan(open[i], 0.5)
            XCTAssertEqual(glazed[i], open[i], accuracy: 0.001)
            XCTAssertLessThan(framed[i], open[i] * 0.01)
        }
    }

    func testNormalMapEmissionAndCutoutApplyBeforeTransmission() throws {
        var glass = Material(color: .zero, roughness: 0.05, emission: V3(0, 0.5, 0), kind: .glass)
        // A 36.87-degree tilt keeps the reflected ray on the camera side.
        let tilted = V4(0.8, 0.5, 0.9, 1)
        glass.normalMap = try Texture2D(width: 1, height: 1, pixels: [tilted])
        let view = try scene([pane(1, glass)], sky: V3(1, 0, 0), background: 0, fov: 0.02)
        for pixel in [try raster(view)[0], try trace(view, samples: 128)[0]] {
            XCTAssertEqual(pixel.x, 0.088999, accuracy: 0.002)
            XCTAssertEqual(pixel.y, 0.5, accuracy: 1e-5)
        }
        glass.normalMap = try Texture2D(width: 1, height: 1, pixels: [V4(0.5, 0.5, 0, 1)])
        let inverted = try scene([pane(1, glass)], sky: V3(1, 0, 0), background: 0, fov: 0.02)
        XCTAssertEqual(try raster(inverted)[0].x, reflectance, accuracy: 1e-5)
        XCTAssertEqual(try trace(inverted)[0].x, reflectance, accuracy: 0.001)
        glass.albedo = try Texture2D(width: 1, height: 1, pixels: [.zero])
        glass.alphaCutoff = 0.3
        let hole = try scene([pane(1, glass), pane(3, glow(V3(0, 0, 3)))])
        XCTAssertEqual(try raster(hole)[0], V3(0, 0, 3))
        XCTAssertEqual(try trace(hole)[0], V3(0, 0, 3))
    }

    func testFrostCrossesTilesButStopsAtOpaqueMullions() throws {
        let light = pane(4, glow(V3(3, 0, 0)), x: -2.01, halfWidth: 2)
        let dark = pane(4.1, glow(.zero))
        let post = pane(0.5, glow(.zero), halfWidth: 0.002)
        var glass = Material(roughness: 0.38, kind: .glass)
        let frosted = pane(1, glass)
        let frame = try raster(scene([light, dark, frosted]), size: 65)
        let center = 32 * 65 + 32 // The light ends between columns 31 and 32.
        XCTAssertGreaterThan(frame[center].x, 0.15)
        XCTAssertLessThan(frame[center - 1].x, 2.6)
        let blocked = try raster(scene([post, frosted, dark, light]), size: 65)
        XCTAssertEqual(blocked[center], .zero)
        XCTAssertEqual(blocked[center + 1], .zero)
        XCTAssertEqual(blocked, try raster(scene([light, dark, frosted, post]), size: 65))
        glass.orm = try Texture2D(width: 1, height: 1, pixels: [V4(1, 0.25, 0, 1)])
        let clear = try raster(scene([light, dark, pane(1, glass)]), size: 65)
        XCTAssertEqual(clear[center], .zero)
        XCTAssertGreaterThan(clear[center - 1].x, 2.7)
        let traced = try trace(scene([light, dark, frosted]), size: 65)
        XCTAssertGreaterThan(traced[center].x, 0.15)
        let framed = try trace(scene([post, frosted, light]), size: 65)
        XCTAssertEqual(framed[center], .zero)
        XCTAssertEqual(framed[center + 1], .zero)
        let cache = RayCache()
        let ray = V3(0, 0, -1)
        let window = cache.world([frosted])
        XCTAssertNotNil(window.hit(origin: .zero, direction: ray, minimum: 0, maximum: 2))
        XCTAssertFalse(window.occluded(origin: .zero, direction: ray, minimum: 0, maximum: 2))
        XCTAssertTrue(cache.world([post, frosted]).occluded(origin: .zero, direction: ray,
                                                            minimum: 0, maximum: 2, skipWater: true))
        XCTAssertEqual(try trace(scene([post, frosted, light]))[0], .zero)
    }

    func testRayFrostBroadensTheFootprintBehindTheSheet() throws {
        let pixels = (0..<128).map { i in (63...64).contains(i) ? V4(1, 0, 0, 1) : V4(0, 0, 1, 1) }
        let striped = try Texture2D(width: 128, height: 1, pixels: pixels)
        let wall = pane(4, Material(albedo: striped), halfWidth: 2)
        func contrast(_ roughness: Float) throws -> Float {
            var view = try scene([pane(1, Material(roughness: roughness, kind: .glass)), wall], fov: 0.2)
            view.sunDirection = V3(0.6, 0, 0.8)
            view.sunColor = white * 4
            let pixel = try trace(view, size: 33)[16 * 33 + 16]
            return pixel.x - pixel.z
        }
        let clear = try contrast(0.14), frosted = try contrast(0.38)
        XCTAssertGreaterThan(clear, 0.5)
        XCTAssertLessThan(abs(frosted), clear * 0.2)
    }

    func testFrostSoftensTheBackgroundButNotThePaintOnThePane() throws {
        var pigment = Array(repeating: V4(repeating: 1), count: 65)
        pigment[32].x = 0
        let map = try Texture2D(width: 65, height: 1, pixels: pigment)
        let glass = Material(roughness: 0.38, albedo: map, kind: .glass)
        let view = try scene([pane(1, glass, halfWidth: tanf(0.4)), pane(4, glow(white * 3))])
        for pixels in [try raster(view, size: 65), try trace(view, size: 65)] {
            let center = pixels[32 * 65 + 32]
            XCTAssertLessThan(center.x, 0.001)
            XCTAssertGreaterThan(center.y, 2.7)
        }
    }

    func testGlassAndLiquidKeepDepthOrderAndUnderwaterOpticalDistance() throws {
        let liquid = Material(color: .zero, roughness: 0.1, kind: .liquid)
        let tint = V3(0.45, 0.9, 0.8)
        let glass = Material(color: tint, roughness: 0.14, kind: .glass)
        let entrance = pane(1, liquid), exit = pane(3, liquid, reversed: true), wall = pane(4, glow(white * 4))
        let base = try raster(scene([entrance, wall]))[0]
        let through = try raster(scene([entrance, pane(0.5, glass), wall]))[0]
        XCTAssertGreaterThan(base.z, 0)
        XCTAssertLessThan(length(through - base * tint * (1 - reflectance)), 1e-4)
        let submerged = try raster(scene([entrance, pane(2, glass), wall]))[0]
        XCTAssertLessThan(length(submerged - through), 1e-4)
        func underwater(_ depth: Float) throws -> V3 {
            let view = try scene([entrance, pane(depth, glass), exit, wall], fov: 0.02)
            return try trace(view, samples: 384, bounces: 2)[0]
        }
        let near = try underwater(1.25), far = try underwater(2.75)
        XCTAssertGreaterThan(near.z, 0.5)
        XCTAssertGreaterThan(near.z, 4 * near.x)
        XCTAssertLessThan(length(near - far), 0.001)
    }

    func testSubmergedPaneEmissionTravelsOnlyTheWaterInFrontOfIt() throws {
        let luminous = Material(color: .zero, roughness: 0.14, emission: V3(2, 0, 0), kind: .glass)
        let window = pane(1.25, luminous), darkBed = pane(5, glow(.zero))
        let liquid = pane(1, Material(color: .zero, kind: .liquid))
        let sigma = 0.12 - 0.47 * logf(0.007)
        let expected = 2 * (1 - 0.0204) * expf(-sigma * 0.25)
        let plane = try ShapeRecipe(kind: "plane", radius: 8, height: 16, segments: 4).build()
        let water = Draw(mesh: plane, material: Material(color: .zero, kind: .water), offset: V3(0, -1, 0))
        for bed in [[], [darkBed]] {
            let basin = try raster(scene([liquid, window] + bed))[0]
            XCTAssertEqual(basin.x, expected, accuracy: 0.0001)
            let lake = try raster(scene([water, window] + bed, pitch: -.pi / 4))[0]
            XCTAssertGreaterThan(lake.x, 1.2)
            XCTAssertLessThan(lake.x, 1.5)
        }
    }
}

#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice

extension GlassTests {
    private func verifyMetalPane(_ render: (RenderScene, RenderSettings) throws -> HDRFrame) throws {
        let settings = try RenderSettings(width: 17, height: 17)
        let tint = V3(0.94, 0.78, 0.51), light = V3(2, 0.75, 1.25)
        let plate = Material(color: tint, roughness: 0.14, kind: .glass)
        let back = pane(4, glow(light))
        for reverse in [true, false] {
            let window = pane(1, plate, reversed: reverse)
            let t = try render(scene([window, back], fog: 0.2), settings).pixels[144]
            let expected = light * tint * ((1 - reflectance) * expf(-0.8))
            XCTAssertLessThan(length(t - expected), 0.005)
            // A colored, self-lit frame on the window plane must win the
            // depth tie. Black would mask a second layer of transmission.
            let post = pane(1, glow(V3(0, 1, 0)), halfWidth: 0.04)
            for draws in [[window, post, back], [back, post, window]] {
                let pixel = try render(scene(draws), settings).pixels[144]
                XCTAssertLessThan(length(pixel - V3(0, 1, 0)), 0.002)
            }
        }
    }

    func testClassicMetalWindowTransmissionAndDepth() throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil)
        let renderer = try MetalRenderer()
        try verifyMetalPane { try renderer.render($0, settings: $1) }
    }

    #if compiler(>=6.4) && canImport(MetalFX)
    func testDirectMetalWindowTransmissionAndDepth() throws {
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let renderer = try DirectMetalRenderer()
            try verifyMetalPane { try renderer.render($0, settings: $1) }
        } else {
            throw XCTSkip("Direct Metal not available")
        }
    }
    #endif

    #if os(macOS)
    func testHardwareRaysPreserveClipAndDoNotSkipTheFrameInsideAPane() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        try XCTSkipUnless(device.supportsRaytracing && device.argumentBuffersSupport == .tier2
                          && device.readWriteTextureSupport == .tier2)
        let renderer = try MetalRayRenderer()
        let settings = try RenderSettings(width: 1, height: 1)
        let sheet = Material(roughness: 0.08, kind: .glass)
        let a = pane(1, sheet), b = pane(1.6, sheet), wall = pane(4, glow(white))
        func read(_ draws: [Draw], far: Float = 100) throws -> Float {
            let view = try scene(draws, fov: 0.02, far: far)
            return try renderer.render(view, settings: settings, samples: 512, bounces: 1).pixels[0].x
        }
        XCTAssertLessThan(try read([a, wall], far: 3.5), 0.001)
        XCTAssertLessThan(try read([a, pane(1.002, glow(.zero)), wall]), 0.001)
        XCTAssertEqual(try read([a, b, wall]), (1 - reflectance) * (1 - reflectance), accuracy: 0.06)
    }
    #endif
}
#endif
