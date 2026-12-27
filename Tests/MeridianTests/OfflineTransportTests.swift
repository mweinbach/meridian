import Foundation
import XCTest
@testable import Meridian

final class OfflineTransportTests: XCTestCase {
    private let white = V3(repeating: 1)
    private let n = V3(0, 0, 1)

    private func scene(_ draws: [Draw], sky: V3 = .zero) throws -> RenderScene {
        var scene = RenderScene(camera: Camera(fovY: 0.2), draws: draws, sunColor: .zero, fogDensity: 0)
        let map = try Texture2D(width: 2, height: 1, pixels: [V4(sky, 1), V4(sky, 1)])
        scene.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: map), sky: SkyLight(map: "uniform"))
        return scene
    }

    private func pass(_ scene: RenderScene, bounces: Int = 10, transport: RayTransport = .offline) -> RayPass {
        RayPass(scene, world: RayCache().world(scene.allDraws), width: 1, height: 1, samples: 1, bounces: bounces,
                seed: 17, samplesLights: false, transport: transport)
    }

    private func mean(_ pass: RayPass, samples: Int = 1024) -> V3 {
        var sum = V3.zero
        for sample in 0..<samples {
            var rng = RaySampler(pixel: 0, sample: sample, seed: 712)
            var pane = RayPass.PrimaryPane()
            sum += pass.path(-n, aperture: .zero, minimum: 0, maximum: 100, cone: 0, rng: &rng, pane: &pane)
        }
        return sum / Float(samples)
    }

    func testCapabilityAndOldJobs() throws {
        XCTAssertEqual(RayRenderer().transport, .standard)
        var item = RenderJobItem(output: "frames/shot.####.exr")
        item.renderer = .cpuPath
        item.ticks = 1
        let old = try JSONEncoder().encode(RenderJob(items: [item]))
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("transport"))
        XCTAssertNil(try RenderJob.decode(old).items[0].transport)
        item.transport = .offline
        let restored = try RenderJob.decode(JSONEncoder().encode(RenderJob(items: [item])))
        let plan = try XCTUnwrap(restored.plans().first)
        XCTAssertEqual(plan.item.transport, .offline)
        XCTAssertTrue(try FrameRenderer.portable(plan).name.contains("offline"))
        for backend in RenderJobRenderer.allCases {
            XCTAssertTrue(backend.supports(.standard))
            XCTAssertEqual(backend.supports(.offline), backend == .cpuPath)
            if backend == .cpuPath { continue }
            item.renderer = backend
            XCTAssertThrowsError(try item.plan()) { error in
                XCTAssertTrue(error.localizedDescription.contains("cpuPath"))
            }
        }
    }

    func testNestedShellIORAndRestoredAbsorption() {
        var media = RayMedia()
        let glass = RayMedium(draw: 0, ior: 1.52, extinction: V3(0.4, 0.2, 0))
        let liquid = RayMedium(draw: 1, ior: 1.333, extinction: V3(0.01, 0.03, 0.08))
        var etaProduct: Float = 1
        for (medium, entering, expected) in [
            (glass, true, 1 / glass.ior), (liquid, true, glass.ior / liquid.ior),
            (liquid, false, liquid.ior / glass.ior), (glass, false, glass.ior)
        ] {
            let ratio = media.ratio(draw: medium.draw, entering: entering, ior: medium.ior)
            XCTAssertEqual(ratio, expected, accuracy: 1e-6)
            etaProduct *= ratio * ratio
            media.cross(medium, entering: entering)
            if medium.draw == 1 && !entering { XCTAssertEqual(media.current?.extinction, glass.extinction) }
        }
        XCTAssertNil(media.current)
        XCTAssertEqual(etaProduct, 1, accuracy: 1e-6)
        media.cross(glass, entering: true)
        media.cross(liquid, entering: true)
        XCTAssertEqual(media.ratio(draw: 0, entering: false, ior: glass.ior), 1)
        media.cross(glass, entering: false)
        XCTAssertEqual(media.current?.draw, 1)
        XCTAssertEqual(media.ratio(draw: 1, entering: false, ior: liquid.ior), liquid.ior)
        for _ in 0..<40 { media.cross(glass, entering: true) }
        XCTAssertEqual(media.layers.count, RayRenderer.bounceRange.upperBound)
    }

    func testIndexMatchedSlabAndInnerShellMeasureOnlyTheirOwnChords() throws {
        // Eliminate Fresnel and masking. The single normally incident path
        // crosses two metres of the outer material and one metre of the core.
        let a = V3(0.45, 0.72, 0.93), b = V3(0.84, 0.67, 0.51)
        func slab(_ d: Float, _ tint: V3) -> Draw {
            let m = Material(color: white, roughness: 0.35, ior: 1, transmission: 1,
                             attenuationColor: tint, attenuationDistance: 1)
            return Draw(mesh: .cube(), material: m, offset: V3(0, 0, -3), scale: V3(6, 6, d))
        }
        let emitter = Draw(mesh: .cube(), material: Material(color: .zero, emission: white),
                           offset: V3(0, 0, -6), scale: V3(6, 6, 0.1))
        let slabOnly = mean(pass(try scene([slab(3, a), emitter])), samples: 128)
        let nested = mean(pass(try scene([slab(3, a), slab(1, b), emitter])), samples: 2048)
        for i in 0..<3 {
            XCTAssertEqual(slabOnly[i], a[i] * a[i] * a[i], accuracy: 0.002)
            // Russian roulette after the third crossing is unbiased.
            XCTAssertEqual(nested[i], a[i] * a[i] * b[i], accuracy: 0.035)
        }
    }

    func testObliqueSlabRestoresAngleAcrossNestedInterfaces() throws {
        let glass = Material(color: white, roughness: 0.01, ior: 1.5, transmission: 1)
        let surface = SoftwareSurface(glass, n, SoftwareUV(uv: .zero, dx: .zero, dy: .zero))
        let params = try XCTUnwrap(surface.principled)
        var rng = RaySampler(pixel: 3, sample: 0, seed: 917)
        func transmitted(_ view: V3, entering: Bool, ratio: Float) throws -> V3 {
            let bsdf = PrincipledBSDF(surface, params: params, view: view, face: n,
                                      frontFace: entering, relativeIOR: ratio)
            var sum = V3.zero
            var count = 0
            for _ in 0..<512 {
                let event = bsdf.sample(&rng)
                if event.kind == .transmit {
                    count += 1
                    sum += event.direction
                }
            }
            XCTAssertGreaterThan(count, 400)
            return normalized(sum)
        }
        let incident = V3(0.6, 0, 0.8)
        let inGlass = try transmitted(incident, entering: true, ratio: 1 / 1.5)
        XCTAssertEqual(inGlass.x, -0.6 / 1.5, accuracy: 0.002)
        let inWater = try transmitted(-inGlass, entering: true, ratio: 1.5 / 1.333)
        XCTAssertEqual(inWater.x, -0.6 / 1.333, accuracy: 0.002)
        let restored = try transmitted(-inWater, entering: false, ratio: 1.333 / 1.5)
        let outside = try transmitted(-restored, entering: false, ratio: 1.5)
        XCTAssertLessThan(length(outside + incident), 0.004)
    }

    func testRoughDielectricFresnelTIRAndSeededEnergy() throws {
        let normalF = PrincipledMath.fresnelDielectric(1, eta: 1 / 1.5)
        XCTAssertEqual(normalF, 0.04, accuracy: 1e-6)
        XCTAssertEqual(PrincipledMath.fresnelDielectric(0.5, eta: 1.5), 1)
        XCTAssertLessThan(PrincipledMath.fresnelDielectric(0.85, eta: 1.5 / 1.333), 0.03)
        let uv = SoftwareUV(uv: .zero, dx: .zero, dy: .zero)
        for roughness: Float in [0.02, 0.36, 0.75] {
            let m = Material(color: white, roughness: roughness, ior: 1.5, transmission: 1, anisotropy: 0.6)
            let surface = SoftwareSurface(m, n, uv)
            let params = try XCTUnwrap(surface.principled)
            let bsdf = PrincipledBSDF(surface, params: params, view: n, face: n, frontFace: true, relativeIOR: 1 / 1.5)
            var rng = RaySampler(pixel: 3, sample: 4, seed: 112)
            var power: Float = 0
            var reflected = 0
            for _ in 0..<8192 {
                let event = bsdf.sample(&rng)
                XCTAssertTrue(event.weight.x.isFinite)
                switch event.kind {
                case .reflect:
                    reflected += 1
                    XCTAssertGreaterThan(event.direction.z, 0)
                    let eval = bsdf.evaluate(event.direction)
                    XCTAssertEqual(eval.pdf, event.pdf, accuracy: max(1e-5, eval.pdf * 1e-4))
                case .transmit:
                    XCTAssertLessThan(event.direction.z, 0)
                    XCTAssertTrue(event.entersMedium)
                default: break
                }
                power += event.weight.x
            }
            XCTAssertLessThanOrEqual(power / 8192, 1.001)
            XCTAssertGreaterThan(power / 8192, 0.55)
            if roughness < 0.05 {
                XCTAssertEqual(Float(reflected) / 8192, normalF, accuracy: 0.012)
                XCTAssertEqual(power / 8192, 1, accuracy: 0.005)
                let grazing = V3(sqrtf(0.75), 0, 0.5)
                let inside = PrincipledBSDF(surface, params: params, view: grazing, face: n,
                                            frontFace: false, relativeIOR: 1.5)
                var reflectedInside = 0
                for _ in 0..<256 {
                    let event = inside.sample(&rng)
                    if event.kind == .reflect { reflectedInside += 1 }
                    XCTAssertFalse(event.exitsMedium)
                }
                XCTAssertGreaterThan(reflectedInside, 250)
            }
        }
    }

    func testSeededNestedWhiteFurnaceAndStandardDefault() throws {
        let outer = Material(color: white, roughness: 0.025, ior: 1.5, transmission: 1)
        let inner = Material(color: white, roughness: 0.025, ior: 1.333, transmission: 1)
        let scene = try scene([
            Draw(mesh: .cube(), material: outer, offset: V3(0, 0, -3), scale: V3(8, 8, 2)),
            Draw(mesh: .cube(), material: inner, offset: V3(0, 0, -3), scale: V3(6, 6, 1))
        ], sky: white)
        let renderer = RayRenderer()
        let settings = try RenderSettings(width: 4, height: 4)
        func draw() throws -> [V3] {
            try renderer.render(scene, settings: settings, samples: 64, bounces: 12, seed: 7).pixels
        }
        let existing = try draw()
        renderer.transport = .standard
        XCTAssertEqual(existing, try draw())
        renderer.transport = .offline
        let pixels = try draw()
        XCTAssertEqual(pixels, try draw())
        let average = pixels.reduce(V3.zero, +) / Float(pixels.count)
        XCTAssertGreaterThan(average.min(), 0.93)
        XCTAssertLessThan(average.max(), 1.07)
    }

    func testWaxFreeFlightFollowsThicknessPastEmbeddedDraw() throws {
        // Zero single-scatter albedo isolates the ballistic term. The fraction
        // reaching the back wall is exp(-thickness / meanFreePath).
        let wax = Material(color: .zero, ior: 1, subsurface: 1, subsurfaceRadius: white, subsurfaceScale: 0.02)
        let params = try XCTUnwrap(SoftwareSurface(wax, n, SoftwareUV(uv: .zero, dx: .zero, dy: .zero)).principled)
        for thickness: Float in [0.004, 0.04] {
            let skin = Draw(mesh: .cube(), material: wax, offset: V3(0, 0, -thickness / 2), scale: V3(1, 1, thickness))
            let insert = Draw(mesh: .cube(), material: Material(), offset: skin.offset, scale: skin.scale * 0.2)
            let walk = pass(try scene([skin, insert]))
            var energy: Float = 0
            for s in 0..<2048 {
                var rng = RaySampler(pixel: 4, sample: s, seed: 53)
                if let exit = walk.randomWalk(draw: 0, start: -n * 1e-5, direction: -n, base: .zero, params: params, &rng) {
                    XCTAssertEqual(exit.position.z, -thickness, accuracy: 1e-5)
                    XCTAssertLessThan(exit.normal.z, -0.99)
                    energy += exit.weight.x
                }
            }
            XCTAssertEqual(energy / 2048, expf(-thickness / 0.02), accuracy: 0.035)
        }
    }

    func testCausticProposalNormalizesAndCarriesWindowLight() throws {
        let axis = V3(0, 0, 1)
        let guide = CausticGuide(axis: axis, spread: 0.02)
        var rng = RaySampler(pixel: 3, sample: 2, seed: 14)
        var integral: Float = 0
        for _ in 0..<8192 {
            let l = guide.sample(RayFrame(axis), u: rng.next(), angle: 2 * .pi * rng.next())
            let cosine = l.z / Float.pi
            integral += cosine / guide.density(l, cosinePDF: cosine)
        }
        XCTAssertEqual(integral / 8192, 1, accuracy: 0.04)

        // The camera sees the white receiver down -Z. A ball sits exactly
        // between it and a small off-axis window. The straight connection is
        // blocked, so only a path through both interfaces can see the emitter.
        let whiteWall = Draw(mesh: .cube(), material: Material(color: white, roughness: 1, specular: 0),
                             offset: V3(0, 0, -3.05), scale: V3(6, 6, 0.1))
        let focus = V3(0.48, 0, -1.8)
        let lens = Draw(mesh: .sphere(segments: 40),
                        material: Material(color: white, roughness: 0.025, ior: 1.5, transmission: 1),
                        offset: focus, scale: V3(repeating: 0.39))
        let window = Draw(mesh: .cube(), material: Material(color: .zero, emission: white * 8),
                          offset: V3(0.96, 0, -0.6), scale: V3(0.36, 0.36, 0.01))
        let scene = try scene([whiteWall, lens, window])
        let trace = pass(scene, bounces: 3)
        let receiver = V3(0, 0, -2.999)
        let axisToWindow = normalized(window.offset - receiver)
        let straight = trace.world.shadowTransmittance(origin: receiver, direction: axisToWindow, minimum: 0,
                                                        maximum: 2, skipWater: true, transport: .offline)
        XCTAssertEqual(straight, .zero)
        let focused = mean(trace, samples: 2048)
        XCTAssertGreaterThan(focused.x, 0.01)
        XCTAssertTrue(focused.x.isFinite)
        let blocked = mean(pass(scene, bounces: 1), samples: 64)
        XCTAssertLessThan(blocked.max(), 1e-5)
    }

    /// A closed tumbler encloses the liquid. The air pocket displaces the
    /// upper part of the liquid. Two cheeks with different thicknesses use
    /// the same wax. A single finite window lights the scene.
    private func windowStudy() throws -> RenderScene {
        let glass = Material(color: white, roughness: 0.045, ior: 1.52, transmission: 1,
                             attenuationColor: V3(0.7, 0.94, 0.97), attenuationDistance: 0.35)
        let water = Material(color: white, roughness: 0.035, ior: 1.333, transmission: 1,
                             attenuationColor: V3(0.37, 0.85, 0.97), attenuationDistance: 0.8)
        let air = Material(color: white, roughness: 0.04, ior: 1, transmission: 1)
        let wax = Material(color: V3(0.82, 0.38, 0.19), roughness: 0.47, ior: 1.4, subsurface: 0.93,
                           subsurfaceRadius: V3(1, 0.48, 0.22), subsurfaceScale: 0.075)
        let clay = Material(color: V3(0.7, 0.69, 0.66), roughness: 0.82)
        let cylinder = try ShapeRecipe(kind: "cylinder", radius: 1, height: 1, segments: 64).build()
        let globe = Mesh.sphere(segments: 32)
        let draws = [
            Draw(mesh: .cube(), material: clay, offset: V3(0, -0.42, -2), scale: V3(5, 0.1, 5)),
            Draw(mesh: .cube(), material: clay, offset: V3(0, 0.6, -3), scale: V3(5, 2, 0.06)),
            Draw(mesh: cylinder, material: glass, offset: V3(-0.32, -0.02, -1.75), scale: V3(0.25, 0.7, 0.25)),
            Draw(mesh: cylinder, material: water, offset: V3(-0.32, 0.005, -1.75), scale: V3(0.228, 0.634, 0.228)),
            Draw(mesh: cylinder, material: air, offset: V3(-0.32, 0.24, -1.75), scale: V3(0.226, 0.15, 0.226)),
            Draw(mesh: globe, material: wax, offset: V3(0.18, -0.1, -1.72), scale: V3(0.17, 0.27, 0.14)),
            Draw(mesh: globe, material: wax, offset: V3(0.52, -0.1, -1.72), scale: V3(0.13, 0.27, 0.023)),
            Draw(mesh: .cube(), material: Material(color: .zero, emission: V3(19, 18, 16)),
                 offset: V3(-1.24, 0.45, -2.36), scale: V3(0.02, 0.65, 0.44))
        ]
        return RenderScene(camera: Camera(pitch: -0.1, fovY: 0.67), draws: draws, sunColor: .zero, fogDensity: 0)
    }

    func testWindowStudy() throws {
        let scene = try windowStudy()
        let directory = ProcessInfo.processInfo.environment["MERIDIAN_TRANSPORT_PNG_DIR"]
        let write = directory?.isEmpty == false
        let settings = try RenderSettings(width: write ? 224 : 16, height: write ? 140 : 10)
        let renderer = RayRenderer()
        for transport in RayTransport.allCases {
            renderer.transport = transport
            let frame = try renderer.render(scene, settings: settings, samples: write ? 128 : 4, bounces: 12, seed: 5)
            XCTAssertTrue(frame.pixels.allSatisfy { $0.min() >= 0 && $0.max().isFinite })
            XCTAssertTrue(frame.pixels.contains { $0.max() > 0 })
            if let directory, write {
                let folder = URL(fileURLWithPath: directory, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try frame.png(settings: settings).write(to: folder.appendingPathComponent("window-\(transport.rawValue).png"))
            }
        }
    }
}
