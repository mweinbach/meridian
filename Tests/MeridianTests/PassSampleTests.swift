import Foundation
import XCTest
@testable import Meridian

/// Passes traced with the beauty's own samples: pixel footprint, lens and shutter.
final class PassSampleTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    /// A red-glowing panel 4 m ahead, ±1 m, against nothing.
    private func panel(at x: Float = 0, lens: CameraLens? = nil, emission: V3 = V3(3, 0, 0)) -> RenderScene {
        let vertices = [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)].map {
            Vertex(position: V3($0.x, $0.y, 0), normal: V3(0, 0, 1), uv: ($0 + 1) * 0.5)
        }
        var draw = Draw(mesh: Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3]),
                        material: Material(color: V3(0.2, 0.4, 0.6), emission: emission), offset: V3(x, 0, -4), scale: V3(repeating: 1))
        draw.object = ObjectMatte.id("panel")
        var camera = Camera(fovY: 1)
        camera.lens = lens
        return RenderScene(camera: camera, draws: [draw], sunColor: .zero, fogDensity: 0)
    }

    private func sampled(_ scenes: [(scene: RenderScene, weight: Float, scale: Float)], previous: RenderScene? = nil,
                         samples: Int = 16, seed: UInt32 = 7) -> PassFrame {
        let passes = PassSamples(width: 32, height: 32, passes: Set(RenderPass.allCases)), tracer = PassTracer()
        for pose in scenes {
            passes.add(tracer, scene: pose.scene, previous: previous, motionScale: pose.scale, samples: samples, seed: seed, weight: pose.weight)
        }
        return passes.frame(names: ["panel"])
    }

    func testEachPassIsFilteredByItsOwnRule() {
        let frame = sampled([(panel(), 1, 1)])
        let center = 16 * 32 + 16, coverage = frame.coverage(of: "panel")
        XCTAssertEqual(frame.depth[center], 4, accuracy: 1e-3)
        XCTAssertEqual(frame.normal[center].z, 1, accuracy: 1e-3)
        XCTAssertEqual(frame.albedo[center].y, 0.4, accuracy: 1e-3)
        XCTAssertEqual(frame.emission[center].x, 3, accuracy: 1e-5)
        XCTAssertEqual(coverage[center], 1, accuracy: 1e-6)
        XCTAssertEqual(frame.depth[0], PassFrame.background)
        XCTAssertEqual(coverage.reduce(0, +), Float(32 * 32) * pow(2 / (8 * tanf(0.5)), 2), accuracy: 2)
        let edges = (0..<(32 * 32)).filter { coverage[$0] > 0.05 && coverage[$0] < 0.95 }
        XCTAssertGreaterThan(edges.count, 40, "the panel's edge crosses pixels")
        for p in 0..<(32 * 32) {
            // Colour passes average the same samples that make the coverage.
            XCTAssertEqual(frame.emission[p].x, 3 * coverage[p], accuracy: 1e-4)
            XCTAssertEqual(frame.albedo[p].z, 0.6 * coverage[p], accuracy: 1e-4)
            // Depth and normal are one surface point, never a blend with the background.
            XCTAssertEqual(frame.depth[p], coverage[p] > 0 ? 4 : PassFrame.background, accuracy: 1e-3)
            XCTAssertEqual(frame.normal[p].z, coverage[p] > 0 ? 1 : 0, accuracy: 1e-3)
            XCTAssertEqual((0..<PassFrame.matteRanks).reduce(0) { $0 + frame.matte[p * PassFrame.matteRanks + $1].coverage }, 1, accuracy: 1e-5)
        }
    }

    func testPassSamplesAreThePathTracersPrimaryRays() throws {
        // Two traced beauties with one seed follow the same paths, so they
        // differ by exactly the panel's emission wherever a primary ray meets
        // it: through the pixel's footprint and, out of focus, through the lens.
        var soft = [Int]()
        for lens in [nil, CameraLens(fStop: 0.7, focusDistance: 0.5, sensorHeightMM: 70)] {
            let scene = panel(lens: lens), dark = panel(lens: lens, emission: .zero)
            let settings = try RenderSettings(width: 32, height: 32)
            let lit = try RayRenderer().render(scene, settings: settings, samples: 8, bounces: 1, seed: 7)
            let unlit = try RayRenderer().render(dark, settings: settings, samples: 8, bounces: 1, seed: 7)
            let passes = PassSamples(width: 32, height: 32, passes: [.emission])
            passes.add(PassTracer(), scene: scene, previous: nil, samples: 8, seed: 7)
            let emission = passes.frame().emission
            for p in 0..<(32 * 32) {
                // Emission also changes how later bounces are sampled, which
                // adds a little noise; the count of samples on the panel is exact.
                let step: Float = 3 / 8, difference = lit.pixels[p].x - unlit.pixels[p].x
                XCTAssertEqual((difference / step).rounded(), (emission[p].x / step).rounded(), "pixel \(p), lens \(lens != nil)")
                XCTAssertEqual(difference, emission[p].x, accuracy: 0.08, "pixel \(p), lens \(lens != nil)")
            }
            soft.append(emission.filter { $0.x > 0.15 && $0.x < 2.85 }.count)
        }
        XCTAssertGreaterThan(soft[1], 2 * soft[0], "defocus spreads the panel across more pixels")
    }

    func testPosesAddWithTheirWeightsAndMotionIsScaledToOneInterval() {
        // Two shutter poses: the panel moves 0.5 m right between them.
        let first = panel(at: -0.25), second = panel(at: 0.25)
        let frame = sampled([(first, 1, 1), (second, 3, 0.5)], previous: panel(at: -0.75))
        let coverage = frame.coverage(of: "panel"), row = 16 * 32
        let pixelsPerMeter = 16 / (4 * tanf(0.5))
        // Left of the second pose's panel only the first covers the pixel, a quarter of the exposure.
        let left = row + Int(16 - 1.1 * pixelsPerMeter), right = row + Int(16 + 1.1 * pixelsPerMeter), center = row + 16
        XCTAssertEqual(coverage[left], 0.25, accuracy: 1e-5)
        XCTAssertEqual(coverage[right], 0.75, accuracy: 1e-5)
        XCTAssertEqual(coverage[center], 1, accuracy: 1e-5)
        XCTAssertEqual(frame.emission[left].x, 0.75, accuracy: 1e-4)
        XCTAssertEqual(frame.depth[left], 4, accuracy: 1e-3, "the closest sample of any pose")
        // Both poses report the motion of one interval: 0.5 m.
        XCTAssertEqual(frame.motion[left].x, 0.5 * pixelsPerMeter, accuracy: 0.01)
        XCTAssertEqual(frame.motion[right].x, 0.5 * pixelsPerMeter, accuracy: 0.01)
        XCTAssertEqual(frame.motion[center].y, 0, accuracy: 1e-4)
    }

    func testJobsValidateAndRenderSampledPasses() throws {
        func item(_ edit: (inout RenderJobItem) -> Void) -> RenderJobItem {
            var item = RenderJobItem(output: "p/f.####.exr")
            (item.width, item.height, item.fps, item.shutter, item.ticks) = (32, 20, 24, 180, 5)
            (item.renderer, item.samples, item.bounces, item.passes) = (.cpuPath, 4, 1, [.depth, .emission, .motion, .object])
            edit(&item)
            return item
        }
        XCTAssertThrowsError(try item { $0.passSamples = 0 }.plan())
        XCTAssertThrowsError(try item { $0.passSamples = 257 }.plan())
        XCTAssertThrowsError(try item { $0.passSamples = 4; $0.passes = nil }.plan(), "pass samples without passes")
        XCTAssertThrowsError(try item { $0.passSamples = 4; $0.matteSamples = 2 }.plan(), "the grid and the samples are exclusive")
        let plain = try JSONEncoder().encode(item { _ in })
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("passSamples"), "unset fields stay out of job files")
        let decoded = try JSONDecoder().decode(RenderJobItem.self, from: JSONEncoder().encode(item { $0.passSamples = 4 }))
        XCTAssertEqual(decoded.passSamples, 4)

        let game = Game(terrain: false)
        var runner = Entity(id: "runner", position: D3(-2, 0.5, -4), velocity: D3(30, 0, 0))
        runner.emission = V3(2, 2, 2)
        try game.upsert(runner)
        func render(_ name: String, _ edit: @escaping (inout RenderJobItem) -> Void) throws -> ImageLayers {
            let plan = try item { $0.output = "\(name)/f.####.exr"; edit(&$0) }.plan()
            let (copy, ticks) = try RenderSequence.prepare(plan, base: root, game: game.fork())
            _ = try RenderSequence.run(plan, game: copy, ticks: ticks, base: root, renderer: FrameRenderer.portable(plan))
            return try ImageLayers(exr: Data(contentsOf: root.appendingPathComponent("\(name)/f.0002.exr")))
        }
        /// Pixels the runner partly covers.
        func partial(_ layers: ImageLayers) -> Int { layers.channels["CryptoObject00.G"]!.filter { $0 > 0.02 && $0 < 0.98 }.count }
        let centre = try render("centre") { _ in }
        for (name, timed) in [("stepped", false), ("timed", true)] {
            let layers = try render(name) {
                $0.passSamples = 4
                if timed { $0.shutterSamples = 4 }
            }
            XCTAssertEqual(Set(layers.channels.keys), Set(centre.channels.keys), name)
            // The runner smears across the shutter in the matte as it does in the beauty.
            XCTAssertGreaterThan(partial(layers), max(15, 2 * partial(centre)), name)
            let emission = layers.channels["emission.R"]!
            XCTAssertTrue(emission.contains { $0 > 0.05 && $0 < 1.9 }, "\(name): emission is averaged over the shutter")
            XCTAssertTrue(layers.channels["Z"]!.allSatisfy { $0 == PassFrame.background || ($0 > 3 && $0 < 5) }, "\(name): depth is never a blend")
            XCTAssertGreaterThan(layers.channels["motion.u"]!.max()!, 1, name)
        }
    }
}
