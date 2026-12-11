import XCTest
@testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class OceanTransmissionTests: XCTestCase {
    private let white = V3(repeating: 1)
    private let tint = V3(0.025, 0.08, 0.09)

    private func sheet(y: Float, material: Material, halfWidth: Float = 8) -> Draw {
        let corners = [V2(-1, 1), V2(1, 1), V2(1, -1), V2(-1, -1)]
        let vertices = corners.map {
            Vertex(position: V3($0.x * halfWidth, y - 1, $0.y * 8), normal: V3(0, 1, 0), uv: .zero)
        }
        return Draw(mesh: Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3]), material: material, offset: .zero)
    }

    private func tank(depth: Float, fog: Float = 0, foreground: Bool = false,
                      water: Bool = true) throws -> RenderScene {
        let camera = Camera(position: D3(0, 1, 0), pitch: -1.37, fovY: 0.62)
        let ocean = Ocean(height: 0, foam: 0, direction: V2(1, 0), color: tint, reflections: false, windSpeed: 8)
        var draws = [Draw]()
        if water {
            let slopes = try Texture2D(width: 1, height: 1,
                                       pixels: [foreground ? V4(1, 0.5, 1, 0.5) : V4(repeating: 0.5)])
            draws.append(sheet(y: 0, material: Material(color: tint, normalMap: slopes, kind: .water)))
        }
        let bed = Material(color: .zero, metallic: 1, emission: foreground ? .zero : white)
        draws.append(sheet(y: -depth, material: bed))
        if foreground {
            draws.append(sheet(y: 0.08, material: Material(color: .zero, emission: V3(6, 0, 0)), halfWidth: 0.027))
        }
        var scene = RenderScene(camera: camera, draws: draws, sunColor: .zero, fogDensity: fog, waterLevel: 0)
        let black = try Texture2D(width: 2, height: 1, pixels: [.zero, .zero])
        scene.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: black), sky: SkyLight(map: "black"))
        scene.ocean = ocean
        return scene
    }

    private func verify(_ render: (RenderScene, RenderSettings) throws -> HDRFrame) throws {
        let settings = try RenderSettings(width: 49, height: 49)
        func center(_ depth: Float, fog: Float = 0) throws -> V3 {
            try render(tank(depth: depth, fog: fog), settings).pixels[49 * 24 + 24]
        }
        let near = try center(0.025), farther = try center(0.22)
        XCTAssertGreaterThan(near.min(), 0.8)
        XCTAssertLessThan(farther.max(), near.min() - 0.18)
        XCTAssertGreaterThan(farther.z, farther.x + 0.065)
        XCTAssertLessThan(try center(3).max(), 0.001)

        // In a black environment, atmospheric extinction is measurable
        // directly. Applying the foreground fog twice would yield ~0.45.
        let fogged = try center(0.025, fog: 0.4)
        XCTAssertEqual(fogged.y / near.y, expf(-0.4), accuracy: 0.025)

        // The tilted normal bends rays across the bright post's silhouette.
        // A foreground tap must never become submerged radiance.
        let dry = try render(tank(depth: 0.37, foreground: true, water: false), settings)
        let wet = try render(tank(depth: 0.37, foreground: true), settings)
        XCTAssertGreaterThan(dry.pixels[49 * 24 + 24].x, 5)
        let maximumError = zip(dry.pixels, wet.pixels).map { abs($0.x - $1.x) }.max() ?? 0
        XCTAssertLessThan(maximumError, 0.005)
    }

    func testSoftwareSeabedAndForeground() throws {
        let renderer = SoftwareRenderer()
        try verify { renderer.render($0, settings: $1) }
    }

    #if canImport(MetalKit)
    private func verifyFiniteSphere(_ render: (RenderScene, RenderSettings) throws -> HDRFrame) throws {
        // A flat surface separates the true refracted silhouette from the
        // straight camera projection. Neither footprint contains the other.
        let center = V3(0, -1.53, -3.25)
        let camera = Camera(position: D3(0, 1, 0), pitch: -0.39, fovY: 0.51)
        let normal = try Texture2D(width: 1, height: 1, pixels: [V4(repeating: 0.5)])
        let surface = sheet(y: 0, material: Material(color: tint, normalMap: normal, kind: .water))
        let sphere = Draw(mesh: .sphere(segments: 64), material: Material(color: .zero, emission: white),
                          offset: center, scale: V3(repeating: 0.215))
        var scene = RenderScene(camera: camera, draws: [surface, sphere], sunColor: .zero, fogDensity: 0, waterLevel: 0)
        let dark = try Texture2D(width: 2, height: 1, pixels: [.zero, .zero])
        scene.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: dark), sky: SkyLight(map: "black"))
        scene.ocean = Ocean(height: 0, foam: 0, color: tint, reflections: false, windSpeed: 8)
        let side = 161
        let frame = try render(scene, RenderSettings(width: side, height: side))

        // Use Snell's law and point-to-ray distance, independent of the
        // projected depth lookup. Exclude the thin grazing silhouette.
        var bent = 0, visible = 0, straight = 0, ghosts = 0
        for y in 0..<side {
            for x in 0..<side {
                let uv = (V2(Float(x), Float(y)) + 0.5) / Float(side)
                let incident = camera.ray(through: uv, aspect: 1)
                let t = incident * 0.7502
                let ray = V3(t.x, -sqrtf(1 - t.x*t.x - t.z*t.z), t.z)
                let entry = incident * (-1 / incident.y)
                let d = center - entry
                let refracted = length(d - ray * max(0, dot(d, ray)))
                let direct = length(center - incident * dot(center, incident))
                let lit = frame.pixels[y * side + x].z > 0.035
                if refracted < 0.15 && direct > 0.25 {
                    bent += 1
                    if lit { visible += 1 }
                } else if refracted > 0.28 && direct < 0.16 {
                    straight += 1
                    if lit { ghosts += 1 }
                }
            }
        }
        XCTAssertGreaterThan(bent, 100)
        XCTAssertGreaterThan(straight, 100)
        XCTAssertGreaterThan(visible * 10, bent * 9)
        XCTAssertEqual(ghosts, 0)
    }

    func testSubmergedSphereAppearsOnlyAlongTheBentRay() throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil)
        let renderer = try MetalRenderer()
        try verifyFiniteSphere { try renderer.render($0, settings: $1) }
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let direct = try DirectMetalRenderer()
            try verifyFiniteSphere { try direct.render($0, settings: $1) }
        }
        #endif
    }

    func testMetalOnlySchedulesVisibleWindWaterForTransmission() throws {
        func plan(_ scene: RenderScene) -> MetalFrame { MetalFrame(scene, width: 49, height: 49) }
        var scene = try tank(depth: 0.2)
        let wind = plan(scene)
        XCTAssertEqual(wind.oceans.count, 1)
        XCTAssertFalse(wind.draws.contains { $0.material.kind == .water })
        XCTAssertTrue(wind.hasTransmission)
        scene.ocean?.windSpeed = nil
        XCTAssertFalse(plan(scene).hasTransmission)
        XCTAssertTrue(plan(scene).draws.contains { $0.material.kind == .water })
        XCTAssertFalse(plan(try tank(depth: 0.2, water: false)).hasTransmission)
    }

    func testClassicMetalSeabedAndForeground() throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil)
        let renderer = try MetalRenderer()
        try verify { try renderer.render($0, settings: $1) }
    }

    #if compiler(>=6.4) && canImport(MetalFX)
    func testDirectMetalSeabedAndForeground() throws {
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let renderer = try DirectMetalRenderer()
            try verify { try renderer.render($0, settings: $1) }
        } else {
            throw XCTSkip("Direct Metal not available")
        }
    }
    #endif
    #endif
}
