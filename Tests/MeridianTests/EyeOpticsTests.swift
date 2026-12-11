import XCTest
@_spi(MeridianShaders) @testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class EyeOpticsTests: XCTestCase {
    private let forward = V3(0, 0, 1)
    private let u = V3(1, 0, 0), v = V3(0, -1, 0)
    private let radius: Float = 0.205

    private func patch() -> Mesh {
        let uv = [V2(0, 1), V2(1, 1), V2(1, 0), V2(0, 0)]
        let vertices = uv.map { p in
            Vertex(position: V3((p - 0.5) * V2(0.03, -0.03), 0), normal: forward, uv: p)
        }
        return Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3])
    }

    func testOnlyExplicitTexturedEyesOptInAndSurviveExport() throws {
        let map = try Texture2D(width: 1, height: 1, pixels: [V4(repeating: 1)])
        XCTAssertEqual(Material(albedo: map, kind: .eye).corneaRadius, 0)
        XCTAssertEqual(Material(kind: .eye, irisRadius: radius).corneaRadius, 0)
        XCTAssertEqual(Material(albedo: map, irisRadius: radius).corneaRadius, 0)
        for invalid: Float in [-0.1, 0, 0.51, .nan] {
            XCTAssertEqual(Material(albedo: map, kind: .eye, irisRadius: invalid).corneaRadius, 0)
        }
        let game = Game(terrain: false)
        let cornea = Material(roughness: 0.14, albedo: map, kind: .eye, irisRadius: radius)
        let waterline = Material(roughness: 0.2, kind: .eye)
        game.register(model: Model(parts: [.init(mesh: patch(), material: cornea),
                                            .init(mesh: patch(), material: waterline)]), as: "eyes")
        try game.upsert(Entity(id: "actor", mesh: "eyes", position: .zero))
        let saved = try game.exportGLB(entity: "actor")
        let loaded = try Model(data: saved, baseURL: FileManager.default.temporaryDirectory)
        XCTAssertEqual(loaded.parts.map(\.material.kind), [.eye, .eye])
        XCTAssertEqual(loaded.parts.map(\.material.corneaRadius), [radius, 0])
    }

    func testSnellShiftFollowsTheLensOnMirroredAndRotatedCharts() throws {
        let center = V2(repeating: 0.5)
        func project(_ view: V3, _ tangent: V3) throws -> EyeOptics {
            try XCTUnwrap(EyeOptics(uv: center, radius: radius, normal: forward, view: view,
                                     tangent: tangent, bitangent: v, roughness: 0.14, footprint2: 0))
        }
        XCTAssertEqual(try project(forward, u).uv, center)
        let view = normalized(V3(0.5, 0, 1))
        let right = try project(view, u), mirrored = try project(view, -u)
        let sine = view.x / 1.336
        let offset = 0.36 * radius * sine / sqrtf(1 - sine * sine)
        XCTAssertEqual(right.uv.x, 0.5 - offset, accuracy: 0.00001)
        XCTAssertEqual(mirrored.uv.x, 0.5 + offset, accuracy: 0.00001)
        XCTAssertLessThan(length(right.profile - mirrored.profile), 0.00001)
        let frame = Basis(pitch: 0.18, yaw: 0.62, roll: -0.15)
        func rotate(_ d: V3) -> V3 { V3(frame.rotate(D3(d))) }
        let turned = try XCTUnwrap(EyeOptics(uv: center, radius: radius, normal: rotate(forward), view: rotate(view),
                                             tangent: rotate(u), bitangent: rotate(v), roughness: 0.14, footprint2: 0))
        XCTAssertEqual(turned.uv.x, right.uv.x, accuracy: 0.00001)
        XCTAssertEqual(turned.uv.y, right.uv.y, accuracy: 0.00001)
        XCTAssertLessThan(length(rotate(right.profile) - turned.profile), 0.00001)
        XCTAssertNil(EyeOptics(uv: center, radius: radius, normal: forward, view: view,
                                 tangent: .zero, bitangent: .zero, roughness: 0.14, footprint2: 0))
    }

    func testIrisReliefAndWetRimDoNotMoveTheSurfaceHighlight() throws {
        func optical(_ r: Float, area: Float = 0) throws -> EyeOptics {
            let x = 0.65 * min(1, r), z = sqrtf(1 - x * x)
            return try XCTUnwrap(EyeOptics(uv: V2(0.5 + r * radius, 0.5), radius: radius,
                                           normal: V3(x, 0, z), view: forward, tangent: V3(z, 0, -x),
                                           bitangent: v, roughness: 0.14, footprint2: area))
        }
        let iris = try optical(0.72), rim = try optical(0.98), white = try optical(1.4)
        XCTAssertLessThan(iris.profile.x, 0)
        XCTAssertEqual(white.uv.x, 0.5 + 1.4 * radius, accuracy: 0.00001)
        XCTAssertLessThan(rim.roughness, iris.roughness)
        XCTAssertLessThan(iris.roughness, white.roughness)
        XCTAssertGreaterThan(try optical(0.72, area: 0.001).roughness, iris.roughness)
        let lit = CharacterLighting(kind: .eye, mask: 1, profile: iris.profile)
        let flat = CharacterLighting(kind: .eye, mask: 1, profile: forward * 2)
        let left = normalized(V3(-0.45, 0, 1)), right = normalized(V3(0.45, 0, 1))
        func reflection(_ eye: CharacterLighting, _ light: V3) -> Float {
            eye.response(.zero, base: .zero, normal: forward, view: right, light: light, roughness: 0.14).x
        }
        XCTAssertGreaterThan(reflection(lit, left), 50 * reflection(lit, right))
        XCTAssertEqual(reflection(lit, left), reflection(flat, left), accuracy: 0.000001)
    }

    func testObliqueRefractionOnRasterAndRayBackends() throws {
        let map = try Texture2D(width: 2, height: 1, pixels: [V4(0, 0, 1, 1), V4(1, 0, 0, 1)])
        let black = EnvironmentProbe(panorama: try Texture2D(width: 1, height: 1, pixels: [.zero]))
        let settings = try RenderSettings(width: 33, height: 33)
        let mesh = patch()
        func scene(_ x: Double, radius: Float?, power: Float = 3) -> RenderScene {
            let camera = Camera(position: D3(x, 0, 0), yaw: Float(atan2(-x, 0.6)), fovY: 0.06, near: 0.01)
            let eye = Material(roughness: 0.14, albedo: map, kind: .eye, irisRadius: radius)
            let draw = Draw(mesh: mesh, material: eye, offset: V3(-Float(x), 0, -0.6))
            var scene = RenderScene(camera: camera, draws: [draw], sunDirection: normalized(V3(0, 0.5, 1)),
                                    sunColor: V3(repeating: power), fogDensity: 0)
            scene.imageLighting = ImageLighting(probe: black, sky: SkyLight(map: "black"))
            scene.effects = SceneEffects(sunAngle: 0, occlusion: 0, vignette: 0, bloom: false)
            return scene
        }
        func check(_ render: (RenderScene) throws -> HDRFrame) throws {
            let center = 16 * 33 + 16
            let original = try render(scene(0.3, radius: nil)).pixels[center]
            let right = try render(scene(0.3, radius: radius)).pixels[center]
            // Only the optical radius changed. Reusing the same ray world
            // must not retain the preceding draw's material parameters.
            let reverted = try render(scene(0.3, radius: nil)).pixels[center]
            let left = try render(scene(-0.3, radius: radius)).pixels[center]
            let dark = try render(scene(0.3, radius: radius, power: 0)).pixels[center]
            XCTAssertEqual(original.x, original.z, accuracy: 0.002)
            XCTAssertEqual(original, reverted)
            XCTAssertGreaterThan(right.z - right.x, 0.04)
            XCTAssertGreaterThan(left.x - left.z, 0.04)
            XCTAssertEqual(dark, .zero)
        }
        let cpu = SoftwareRenderer(), ray = RayRenderer()
        try check { cpu.render($0, settings: settings) }
        try check { try ray.render($0, settings: settings, samples: 1, bounces: 1) }
        #if canImport(MetalKit)
        if let device = MTLCreateSystemDefaultDevice() {
            let metal = try MetalRenderer()
            try check { try metal.render($0, settings: settings) }
            #if compiler(>=6.4) && canImport(MetalFX)
            if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
                let direct = try DirectMetalRenderer()
                try check { try direct.render($0, settings: settings) }
            }
            #endif
            #if os(macOS)
            if device.supportsRaytracing {
                let traced = try MetalRayRenderer()
                try check { try traced.render($0, settings: settings, samples: 1, bounces: 1) }
            }
            #endif
        }
        #endif
    }

    func testARealBroadSourceSpreadsTheGlintAcrossTheCornea() throws {
        let dark = try Texture2D(width: 1, height: 1, pixels: [V4(0, 0, 0, 1)])
        let mesh = patch()
        let material = Material(roughness: 0.14, albedo: dark, kind: .eye, irisRadius: radius)
        let draw = Draw(mesh: mesh, material: material, offset: V3(0, 0, -0.5))
        let settings = try RenderSettings(width: 33, height: 33)
        func check(_ render: (RenderScene) throws -> HDRFrame) throws {
            func highlight(angle: Float, light: V3) throws -> Float {
                var s = RenderScene(camera: Camera(fovY: 0.04), draws: [draw], sunDirection: normalized(light),
                                    sunColor: V3(repeating: 1), fogDensity: 0)
                s.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: dark), sky: SkyLight(map: "dark"))
                s.effects = SceneEffects(sunAngle: angle, occlusion: 0, vignette: 0, bloom: false)
                return try render(s).pixels[33 * 16 + 16].x
            }
            let offAxis = V3(0.17, 0, 1)
            XCTAssertGreaterThan(try highlight(angle: 0, light: forward), try highlight(angle: 0.18, light: forward))
            XCTAssertGreaterThan(try highlight(angle: 0.18, light: offAxis), try highlight(angle: 0, light: offAxis))
        }
        let raster = SoftwareRenderer()
        try check { raster.render($0, settings: settings) }
        #if canImport(MetalKit)
        if MTLCreateSystemDefaultDevice() != nil {
            let metal = try MetalRenderer()
            try check { try metal.render($0, settings: settings) }
        }
        #endif
    }
}
