import Foundation
import XCTest
@testable import Meridian
#if canImport(MetalKit)
import MetalKit
#endif

final class PassVisibilityTests: XCTestCase {
    private let side = 24
    private var center: Int { side * (side / 2) + side / 2 }

    /// A 2 m card in front of a moving red light box. No files, lights or ambient fog.
    private func cards(_ front: Material, x: Float = 0, lens: CameraLens? = nil,
                       width: Float = 3, angle: Float = 0, sheetX: Float = 0) -> RenderScene {
        let vertices = [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)].map {
            Vertex(position: V3($0.x, $0.y, 0), normal: V3(0, 0, 1), uv: ($0 + 1) * 0.5)
        }
        let mesh = Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3])
        var sheet = Draw(mesh: mesh, material: front, offset: V3(sheetX, 0, -2), scale: V3(2, 2, 1), yaw: angle)
        sheet.object = ObjectMatte.id("sheet")
        var lamp = Draw(mesh: mesh, material: Material(color: .zero, metallic: 1, emission: V3(2, 0, 0)),
                        offset: V3(x, 0, -4), scale: V3(width, 3, 1))
        lamp.object = ObjectMatte.id("lamp")
        var camera = Camera(fovY: 1)
        camera.lens = lens
        return RenderScene(camera: camera, draws: [sheet, lamp], sunColor: .zero, fogDensity: 0)
    }

    private func trace(_ scene: RenderScene, previous: RenderScene? = nil, samples: Int = 8,
                       policy: PassPolicy = .visible) -> PassFrame {
        PassTracer().render(scene, previous: previous, width: side, height: side,
                            passes: [.depth, .object, .normal, .position, .motion, .emission, .uv],
                            policy: policy, samples: samples, seed: 7)
    }

    func testCutoutOpacityAndSurfaceOwnership() throws {
        let clear = try Texture2D(width: 1, height: 1, pixels: [.zero])
        let hole = cards(Material(albedo: clear, alphaCutoff: 0.5))
        let panel = cards(Material(opacityMap: clear))
        let settings = try RenderSettings(width: side, height: side)
        let raster = SoftwareRenderer().render(hole, settings: settings)
        XCTAssertGreaterThan(raster.pixels[center].x, 1.5)
        XCTAssertLessThan(raster.pixels[center].y, 0.1)
        let pane = cards(Material(kind: .glass))
        let defaultPass = PassTracer().render(pane, previous: nil, width: side, height: side, passes: [.object, .depth])
        XCTAssertEqual(defaultPass.depth[center], 2, accuracy: 0.001)
        XCTAssertEqual(defaultPass.coverage(of: "sheet")[center], 1, accuracy: 0.0001)
        XCTAssertEqual(defaultPass.sampling["meridian/matteGrid"], "3")
        XCTAssertEqual(trace(hole, policy: .surface).depth[center], 4, accuracy: 0.001)
        XCTAssertEqual(trace(panel, policy: .surface).depth[center], 2, accuracy: 0.001)
        for scene in [hole, panel, pane, cards(Material(transmission: 1, thinWalled: true))] {
            let frame = trace(scene)
            XCTAssertEqual(frame.depth[center], 4, accuracy: 0.001)
            XCTAssertEqual(frame.position[center].z, -4, accuracy: 0.001)
            XCTAssertEqual(frame.normal[center].z, 1, accuracy: 0.001)
            XCTAssertEqual(frame.emission[center].x, 2, accuracy: 0.001)
            XCTAssertEqual(frame.coverage(of: "lamp")[center], 1, accuracy: 0.001)
            XCTAssertEqual(frame.coverage(of: "sheet")[center], 0)
        }
    }

    func testOpacityCoverageAndLensMatchCPUEmission() throws {
        let settings = try RenderSettings(width: side, height: side)
        for lens in [nil, CameraLens(fStop: 0.7, focusDistance: 0.5, sensorHeightMM: 70)] {
            let scene = cards(Material(color: .zero, opacity: 0.5), lens: lens, width: 1)
            let guides = trace(scene)
            let beauty = try RayRenderer().renderWithPasses(scene, settings: settings, samples: 8, bounces: 1,
                                                            seed: 7, passes: [.diffuse, .specular, .indirect, .emission])
            let front = guides.coverage(of: "sheet"), rear = guides.coverage(of: "lamp")
            XCTAssertTrue(front.contains { $0 > 0 && $0 < 1 })
            XCTAssertTrue(rear.contains { $0 > 0 && $0 < 1 })
            for i in front.indices {
                XCTAssertEqual(guides.emission[i].x, 2 * rear[i], accuracy: 0.0001)
                XCTAssertEqual(guides.emission[i].x, beauty.passes.emission[i].x, accuracy: 0.0001, "pixel \(i)")
                if front[i] > 0 {
                    XCTAssertEqual(guides.depth[i], 2, accuracy: 0.001)
                    XCTAssertEqual(guides.position[i].z, -2, accuracy: 0.001)
                }
            }
        }
    }

    func testRefractionSelectsOneRealPointAndMotionBehindTheInterface() {
        // An angled air-to-glass interface bends the ray left. P, UV and the
        // vector follow the moving card behind it, including the refracted offset.
        let glass = Material(ior: 1.5, transmission: 1)
        let scene = cards(glass, angle: 0.45)
        let previous = cards(glass, x: -0.25, angle: 0.45)
        let through = trace(scene, previous: previous, samples: 1)
        let straight = trace(cards(Material(opacity: 0)), samples: 1)
        let p = through.position[center]
        XCTAssertEqual(p.z, -4, accuracy: 0.001)
        XCTAssertGreaterThan(abs(p.x - straight.position[center].x), 0.12)
        XCTAssertEqual(through.uv[center].x, (p.x / 3 + 1) / 2, accuracy: 0.001)
        XCTAssertEqual(through.motion[center].x, 0.25 * Float(side) / (8 * tanf(0.5)), accuracy: 0.01)
        XCTAssertGreaterThan(through.normal[center].z, 0.99)
        XCTAssertEqual(through.coverage(of: "lamp")[center], 1)
    }

    #if canImport(MetalKit)
    /// Measure a mask via the displayed pixel. The same red emitter stays
    /// visible through a cutout or a transmitting layer under the selected policy.
    @MainActor func testOffscreenRankedAndCutoutMasks() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let settings = try RenderSettings(width: side, height: side)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb,
                                                             width: side, height: side, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.renderTarget, .shaderRead]
        let target = try XCTUnwrap(device.makeTexture(descriptor: desc))
        let clear = try Texture2D(width: 1, height: 1, pixels: [.zero])
        let hole = cards(Material(albedo: clear, alphaCutoff: 0.5))
        let glass = cards(Material(kind: .glass))
        let half = cards(Material(color: .zero, emission: V3(2, 0, 0), opacity: 0.5))
        // One third of the central pixel belongs to the foreground at a 3×3 grid.
        let edge = cards(Material(color: .zero, emission: V3(2, 0, 0)), sheetX: -2 + 4 * tanf(0.5) / (3 * Float(side)))
        let fractional = PassTracer().render(edge, previous: nil, width: side, height: side, passes: [.object])
        XCTAssertEqual(fractional.coverage(of: "lamp")[center], 2.0 / 3, accuracy: 0.001)
        let masked = CompositeLayer(mask: CompositeMask(objects: ["lamp"]), kind: .exposure(ExposureGrade(stops: -5)))
        let native = CompositeStack(layers: [masked])
        let reference = CompositeStack(passPolicy: .visible, passSamples: 8, layers: [masked])
        let dark = CompositeStack(layers: [CompositeLayer(kind: .exposure(ExposureGrade(stops: -5)))])
        func red() -> Int {
            var bytes = [UInt8](repeating: 0, count: 4)
            target.getBytes(&bytes, bytesPerRow: 4, from: MTLRegionMake2D(side / 2, side / 2, 1, 1), mipmapLevel: 0)
            return Int(bytes[2])
        }
        func compare(_ name: String, draw: (RenderScene, CompositeStack?) throws -> Void) throws {
            try draw(hole, nil)
            let baseline = red()
            try draw(hole, native)
            XCTAssertLessThan(red(), baseline - 30, name + " cutout must reveal the back card")
            try draw(glass, native)
            let onGlass = red()
            try draw(glass, reference)
            XCTAssertLessThan(red(), onGlass - 20, name + " visible policy selects through the pane")
            try draw(edge, nil)
            let nativeOpen = red()
            try draw(edge, dark)
            let nativeClosed = red()
            try draw(edge, native)
            XCTAssertGreaterThan(red(), nativeClosed + 3, name + " fractional edge")
            XCTAssertLessThan(red(), nativeOpen - 3, name + " fractional edge")
            try draw(half, nil)
            let open = red()
            try draw(half, dark)
            let closed = red()
            try draw(half, reference)
            let ranked = PassTracer().render(half, previous: nil, width: side, height: side,
                                              passes: [.object], policy: .visible, samples: reference.passSamples)
            let coverage = ranked.coverage(of: "lamp")[center]
            XCTAssertGreaterThan(coverage, 0)
            XCTAssertLessThan(coverage, 1)
            XCTAssertGreaterThan(red(), closed + 2, name)
            XCTAssertLessThan(red(), open - 2, name)
        }
        let raster = try MetalRenderer()
        try compare("raster") { scene, grade in
            try XCTUnwrap(raster.submit(scene, settings: settings, to: .offscreen(target), grade: grade))()
        }
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let direct = try DirectMetalRenderer()
            try compare("Metal 4") { scene, grade in
                try XCTUnwrap(direct.submit(scene, settings: settings, to: .offscreen(target), metalFX: false, grade: grade))()
            }
        }
        #endif
        #if os(macOS)
        if MetalRayRenderer.isSupported {
            let tracer = try MetalRayRenderer()
            try compare("ray") { scene, grade in
                try tracer.presentOffscreen(scene, settings: settings, samples: 1, bounces: 2, to: target, denoise: false, grade: grade)
            }
        }
        #endif
    }
    #endif

    func testWeightedShutterThroughGlass() {
        let moving = PassSamples(width: side, height: side, passes: [.object, .depth, .motion, .normal, .emission], policy: .visible)
        let glass = Material(kind: .glass), tracer = PassTracer()
        let before = cards(glass, x: -1.25, width: 0.7)
        let poses: [(Float, Float, Float)] = [(-0.75, 1, 1), (0.75, 3, 0.25)]
        for (x, weight, fraction) in poses {
            moving.add(tracer, scene: cards(glass, x: x, width: 0.7), previous: before,
                       motionScale: fraction, samples: 4, seed: 1, weight: weight)
        }
        let frame = moving.frame()
        let share = frame.coverage(of: "lamp")
        let old = center - 5, new = center + 4
        XCTAssertEqual(share[old], 0.25, accuracy: 0.001)
        XCTAssertEqual(share[new], 0.75, accuracy: 0.001)
        XCTAssertEqual(frame.emission[new].x, 1.5, accuracy: 0.001)
        XCTAssertEqual(frame.depth[new], 4, accuracy: 0.001)
        XCTAssertEqual(frame.normal[new].z, 1, accuracy: 0.001)
        XCTAssertGreaterThan(frame.motion[old].x, 1)
        XCTAssertEqual(frame.motion[new].x, frame.motion[old].x, accuracy: 0.01)
    }

    func testPolicyDefaultsAndValidation() throws {
        var item = RenderJobItem(output: "guides.####.exr")
        item.ticks = 1
        item.passes = [.object]
        XCTAssertEqual(try item.plan().passPolicy, .surface)
        XCTAssertNil(try item.plan().passSamples)
        item.passPolicy = .visible
        XCTAssertEqual(try item.plan().passSamples, 9)
        item.matteSamples = 2
        XCTAssertThrowsError(try item.plan())
        item.matteSamples = nil
        item.passSamples = 16
        XCTAssertEqual(try item.plan().passSamples, 16)
        let mask = CompositeMask(objects: ["lamp"])
        let grade = CompositeStack(passPolicy: .visible, passSamples: 12, layers: [
            CompositeLayer(mask: mask, kind: .exposure(ExposureGrade(stops: -1)))
        ])
        item.passPolicy = nil
        item.passSamples = nil
        item.grade = grade
        XCTAssertEqual(try item.plan().passPolicy, .visible)
        XCTAssertEqual(try item.plan().passSamples, 12)
        XCTAssertEqual(try JSONDecoder().decode(CompositeStack.self, from: JSONEncoder().encode(grade)), grade)
        XCTAssertThrowsError(try CompositeStack(passSamples: 0).validate())
        XCTAssertThrowsError(try RenderJob.decode(Data(#"{"items":[{"output":"a.####.exr","passPolicy":"bad"}]}"#.utf8)))
    }

    func testTimedLightingUsesBeautyAndWritesActualGuideBudget() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let game = Game(terrain: false)
        var lamp = Entity(id: "lamp", position: D3(0, 0, -3))
        lamp.emission = V3(3, 1, 0.2)
        try game.upsert(lamp)
        var item = RenderJobItem(output: "shot.####.exr")
        item.width = 24; item.height = 16; item.ticks = 3
        item.renderer = .cpuPath; item.samples = 4; item.bounces = 1
        item.passPolicy = .visible; item.passSamples = 5
        item.fps = 30; item.shutter = 180; item.shutterSamples = 2
        item.passes = [.object, .depth, .normal, .motion, .position, .diffuse, .specular, .indirect, .emission]
        item.pixelType = .float
        let plan = try item.plan()
        let (copy, ticks) = try RenderSequence.prepare(plan, base: dir, game: game.fork())
        let report = try RenderSequence.run(plan, game: copy, ticks: ticks, base: dir, renderer: FrameRenderer.portable(plan))
        XCTAssertEqual(report.passPolicy, .visible)
        let image = try ImageLayers(exr: Data(contentsOf: dir.appendingPathComponent("shot.0001.exr")))
        XCTAssertEqual(image.attributes["meridian/passPolicy"], "visible")
        XCTAssertEqual(image.attributes["meridian/passSamples"], "4")
        XCTAssertEqual(image.attributes["meridian/passPoses"], "2")
        XCTAssertEqual(image.attributes["meridian/lighting"], "beauty")
        let z = try XCTUnwrap(image.channels["Z"]), pos = try XCTUnwrap(image.channels["P.Z"])
        XCTAssertTrue(z.contains { $0 < 4 })
        for i in z.indices where z[i] < PassFrame.background {
            XCTAssertEqual(z[i], -pos[i], accuracy: 0.001)
        }
        for c in ["R", "G", "B"] {
            let rgb = try XCTUnwrap(image.channels[c])
            let components = try ["diffuse", "specular", "indirect", "emission"].map {
                try XCTUnwrap(image.channels["\($0).\(c)"])
            }
            for i in rgb.indices {
                XCTAssertEqual(components.reduce(Float.zero) { $0 + $1[i] }, rgb[i], accuracy: 0.002)
            }
        }
    }
}
