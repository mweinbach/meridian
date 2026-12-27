import Foundation
import XCTest
@testable import Meridian

final class TemporalDenoiseTests: XCTestCase {
    // The orthographic camera sees exactly eight pixels per metre. The prop
    // covers columns 6..<14 on the left and 18..<26 on the right.
    private let quad = Mesh(vertices: [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)].map {
        Vertex(position: V3($0.x, $0.y, 0), normal: V3(0, 0, 1), uv: ($0 + 1) * 0.5)
    }, indices: [0, 1, 2, 0, 2, 3])

    private func set(prop x: Float? = nil, material: Material = Material(),
                     camera: Camera = Camera(orthographicHeight: 2)) -> RenderScene {
        var wall = Draw(mesh: quad, material: Material(), offset: V3(0, 0, -6), scale: V3(3, 2, 1))
        wall.object = 1
        var draws = [wall]
        if let x {
            var prop = Draw(mesh: quad, material: material, offset: V3(x, 0, -3), scale: V3(0.5, 0.5, 1))
            prop.object = 2
            draws.append(prop)
        }
        return RenderScene(camera: camera, draws: draws)
    }

    private func image(width: Int = 32, _ value: (Int, Int) -> Float) -> HDRFrame {
        let rgb = (0..<(width * 16)).map { V3(repeating: value($0 % width, $0 / width)) }
        return HDRFrame(width: width, height: 16, pixels: rgb)
    }

    func testPropFollowsMotionAndUncoveredWallGetsNoTrail() {
        let left = set(prop: -0.75), right = set(prop: 0.75)
        let a = image { x, y in (6..<14).contains(x) && (4..<12).contains(y) ? 0.5 : 0.8 }
        let b = image { x, y in (18..<26).contains(x) && (4..<12).contains(y) ? 0.55 : 0.83 }
        let t = TemporalDenoiser(strength: 1)
        _ = t.resolve(a, scene: left, index: 0, samples: 2)
        let beauty = t.resolve(b, scene: right, index: 1, samples: 2)
        let row = 8 * 32
        XCTAssertLessThan(beauty.pixels[row + 22].x, 0.55, "the prop must find its old position")
        XCTAssertGreaterThan(beauty.pixels[row + 22].x, 0.5)
        XCTAssertLessThan(beauty.pixels[row + 3].x, 0.83, "the static wall also accumulates")
        for x in 6..<14 { XCTAssertEqual(beauty.pixels[row + x], b.pixels[row + x], "disocclusion \(x)") }
        XCTAssertGreaterThan(t.report.reusedPixels, 0)
        XCTAssertGreaterThanOrEqual(t.report.rejectedPixels, 64)
        XCTAssertEqual(t.report.reusedPixels + t.report.rejectedPixels, b.pixels.count)
        XCTAssertLessThanOrEqual(t.report.historyBytes, b.pixels.count * 24)
    }

    func testVerticalPanUsesYUpMotionAndRejectsChangedNormalsAndMaterial() {
        func wall(_ mesh: Mesh, y: Double, material: Material = Material()) -> RenderScene {
            var surface = Draw(mesh: mesh, material: material, offset: V3(0, -Float(y), -4), scale: V3(3, 3, 1))
            surface.object = 1
            return RenderScene(camera: Camera(position: D3(0, y, 0), orthographicHeight: 2), draws: [surface])
        }
        let before = wall(quad, y: 0), pan = wall(quad, y: 0.5)
        let motion = PassTracer().render(pan, previous: before, width: 32, height: 16, passes: [.motion])
        let i = 8 * 32 + 12
        XCTAssertEqual(motion.motion[i].y, -4, accuracy: 0.001)
        let t = TemporalDenoiser(strength: 1)
        let first = image { _, y in y < 8 ? 0.9 : 1.1 }, next = image { _, _ in 1 }
        _ = t.resolve(first, scene: before, index: 0, samples: 2)
        XCTAssertLessThan(t.resolve(next, scene: pan, index: 1, samples: 2).pixels[i].x, 1)
        let bent = Mesh(vertices: quad.vertices.map {
            Vertex(position: $0.position, normal: V3(0.8, 0, 0.6), uv: $0.uv)
        }, indices: quad.indices)
        XCTAssertEqual(t.resolve(first, scene: wall(bent, y: 0.5), index: 2, samples: 2).pixels, first.pixels)
        let changed = wall(bent, y: 0.5, material: Material(color: V3(1, 0.8, 0.8)))
        XCTAssertEqual(t.resolve(next, scene: changed, index: 3, samples: 2).pixels, next.pixels)
    }

    func testStaticNoiseAndConvergenceUseRawHistoryOnly() {
        let scene = set(), t = TemporalDenoiser(strength: 1)
        let a = image { x, y in (x + y).isMultiple(of: 2) ? 0.9 : 1.1 }
        let b = image { x, y in (x + y).isMultiple(of: 2) ? 1.1 : 0.9 }
        let first = t.resolve(a, scene: scene, index: 0, samples: 4)
        let second = t.resolve(b, scene: scene, index: 1, samples: 4)
        let third = t.resolve(a, scene: scene, index: 2, samples: 4)
        func energy(_ x: HDRFrame, _ y: HDRFrame) -> Float {
            var sum: Float = 0
            for i in x.pixels.indices {
                let d = x.pixels[i] - y.pixels[i]
                sum += dot(d, d)
            }
            return sum
        }
        let truth = image { _, _ in 1 }
        XCTAssertLessThan(energy(second, truth), 0.1 * energy(b, truth))
        XCTAssertLessThan(energy(second, third), 0.1 * energy(first, b))
        let sought = TemporalDenoiser(strength: 1)
        _ = sought.resolve(b, scene: scene, index: 1, samples: 4, warmup: true)
        XCTAssertEqual(sought.resolve(a, scene: scene, index: 2, samples: 4).pixels, third.pixels)
        let settled = t.resolve(truth, scene: scene, index: 3, samples: 1024)
        XCTAssertLessThan(energy(settled, truth), energy(third, truth))
    }

    func testAdaptiveCountsFavorTheMoreConvergedEstimateAndLimitHistory() {
        let scene = set(), t = TemporalDenoiser(strength: 1)
        let a = image { _, _ in 0.75 }, b = image { _, _ in 1 }
        let n: [UInt32] = (0..<512).map { $0.isMultiple(of: 2) ? 4 : 64 }
        _ = t.resolve(a, scene: scene, index: 0, samples: 64, counts: n)
        let filtered = t.resolve(b, scene: scene, index: 1, samples: 64, counts: Array(n.reversed()))
        let i = 8 * 32 + 8
        XCTAssertLessThan(filtered.pixels[i + 1].x, filtered.pixels[i].x)
        XCTAssertGreaterThan(filtered.pixels[i + 1].x, 0.95, "clamp a stale shadow to current support")
        XCTAssertGreaterThan(t.report.clippedPixels, 0)
        let dark = image { _, _ in 0.08 }
        XCTAssertEqual(t.resolve(dark, scene: scene, index: 2, samples: 16).pixels, dark.pixels)
    }

    func testDepthRejectsSelfOcclusionEvenWhenDrawAndNormalsMatch() {
        // One deforming draw. Its front quad slides off the rear quad.
        // A Cryptomatte ID, material and normal alone cannot reject this tap.
        func occluder(_ x: Float) -> RenderScene {
            var vertices = quad.vertices.map { v in
                Vertex(position: V3(v.position.x * 3, v.position.y * 2, -6), normal: v.normal, uv: v.uv)
            }
            for v in quad.vertices {
                vertices.append(Vertex(position: v.position * 0.5 + V3(x, 0, -3), normal: v.normal, uv: v.uv))
            }
            let mesh = Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7])
            var draw = Draw(mesh: mesh, material: Material(), offset: .zero)
            draw.object = 7
            return RenderScene(camera: Camera(orthographicHeight: 2), draws: [draw])
        }
        let t = TemporalDenoiser(strength: 1), a = image { _, _ in 0.92 }, b = image { _, _ in 1 }
        _ = t.resolve(a, scene: occluder(-0.75), index: 0, samples: 4)
        let beauty = t.resolve(b, scene: occluder(0.75), index: 1, samples: 4)
        XCTAssertEqual(beauty.pixels[8 * 32 + 10], b.pixels[8 * 32 + 10])
        XCTAssertLessThan(beauty.pixels[8 * 32 + 3].x, 1)
    }

    func testCutProjectionResolutionAndSeekNeverBlendAcrossDiscontinuities() {
        let t = TemporalDenoiser(strength: 1), scene = set()
        let a = image { _, _ in 1 }, b = image { _, _ in 1.05 }
        _ = t.resolve(a, scene: scene, index: 0, samples: 2)
        XCTAssertEqual(t.resolve(b, scene: scene, index: 1, cut: true, samples: 2).pixels, b.pixels)
        XCTAssertEqual(t.resolve(a, scene: scene, index: 5, samples: 2).pixels, a.pixels)
        XCTAssertEqual(t.resolve(b, scene: set(camera: Camera()), index: 6, samples: 2).pixels, b.pixels)
        let jumped = set(camera: Camera(yaw: 0.8, orthographicHeight: 2))
        XCTAssertEqual(t.resolve(a, scene: jumped, index: 7, samples: 2).pixels, a.pixels)
        let smaller = image(width: 16) { _, _ in 1.02 }
        XCTAssertEqual(t.resolve(smaller, scene: scene, index: 8, samples: 2).pixels, smaller.pixels)
        XCTAssertEqual(t.report.resets, 6)
        XCTAssertEqual(t.report.reusedPixels, 0)
        let independent = TemporalDenoiser(strength: 1)
        XCTAssertEqual(independent.resolve(b, scene: scene, index: 9, samples: 2).pixels, b.pixels)
    }

    func testMovingAlphaEdgeRejectsPartialCoverageAndTransparentForeground() throws {
        let t = TemporalDenoiser(strength: 1)
        let texture = try Texture2D(width: 2, height: 1, pixels: [V4(1, 1, 1, 0), V4(1, 1, 1, 1)])
        let mask = Material(albedo: texture, alphaCutoff: 0.5)
        let a = image { _, _ in 0.9 }, b = image { _, _ in 1.0 }, i = 8 * 32 + 10
        _ = t.resolve(a, scene: set(prop: 0.75, material: mask), index: 0, samples: 4)
        // Alpha=0.5 lands between the center and right coverage taps at x=10.65.
        let moving = set(prop: (10.65 - 16) / 8, material: mask)
        let filtered = t.resolve(b, scene: moving, index: 1, samples: 4)
        XCTAssertEqual(filtered.pixels[i], b.pixels[i])
        XCTAssertLessThan(filtered.pixels[i - 2].x, b.pixels[i - 2].x)
        var pane = Material()
        pane.opacity = 0.55
        let layered = set(prop: -0.75, material: pane)
        _ = t.resolve(a, scene: layered, index: 2, samples: 4)
        XCTAssertEqual(t.resolve(b, scene: layered, index: 3, samples: 4).pixels[i], b.pixels[i])
    }

    #if os(macOS)
    func testMetalAdaptiveSpatialAndTemporalBeautyKeepTheRawTraceAndPasses() throws {
        guard MetalRayRenderer.isSupported else { throw XCTSkip("Metal ray tracing unavailable") }
        let tracer = try MetalRayRenderer(), settings = try RenderSettings(width: 32, height: 16)
        tracer.recordSampleCounts = true
        let scene = set(prop: -0.75)
        func trace(_ denoise: Bool) throws -> (frame: HDRFrame, passes: PassFrame) {
            try tracer.renderWithPasses(scene, settings: settings, samples: 16, bounces: 1, denoise: denoise,
                                        seed: 15, noiseThreshold: 0.2, minSamples: 2, passes: [.position, .diffuse])
        }
        let raw = try trace(false)
        let count = try XCTUnwrap(tracer.lastSampleCounts)
        let spatial = try trace(true)
        XCTAssertEqual(tracer.lastSampleCounts, count)
        XCTAssertEqual(spatial.passes.position, raw.passes.position)
        XCTAssertEqual(spatial.passes.diffuse, raw.passes.diffuse)
        let t = TemporalDenoiser(strength: 1)
        _ = t.resolve(spatial.frame, scene: scene, index: 0, samples: 16, counts: count)
        let filtered = t.resolve(spatial.frame, scene: scene, index: 1, samples: 16, counts: count)
        XCTAssertTrue(filtered.pixels.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        XCTAssertGreaterThan(t.report.reusedPixels, 0)
        XCTAssertEqual(try trace(false).frame.pixels, raw.frame.pixels)
    }
    #endif

    private func job(_ path: String = "take.####.png") -> RenderJobItem {
        var item = RenderJobItem(output: path)
        item.renderer = .cpuPath
        item.width = 32
        item.height = 16
        item.fps = 60
        item.ticks = 5
        item.samples = 4
        item.temporalDenoise = 1
        return item
    }

    func testOldJobsRawOutputsAndValidation() throws {
        let old = try RenderJob.decode(Data(#"{"items":[{"output":"still.####.png","renderer":"cpuPath"}]}"#.utf8))
        XCTAssertNil(try old.plans()[0].item.temporalDenoise)
        let jobValue = RenderJob(items: [job()])
        XCTAssertEqual(try RenderJob.decode(JSONEncoder().encode(jobValue)), jobValue)
        XCTAssertThrowsError(try job("take.####.exr").plan())
        var item = job()
        item.temporalDenoise = 1.1
        XCTAssertThrowsError(try item.plan())
        item.temporalDenoise = 1
        item.renderer = .software
        item.samples = nil
        XCTAssertThrowsError(try item.plan())
        item.renderer = .cpuPath
        item.width = 4096
        item.height = 2161
        XCTAssertThrowsError(try item.plan())
        item.temporalDenoise = nil
        XCTAssertFalse(try item.plan().timed)
    }

    func testRangeAndInterruptedResumeReproduceBeautyAndPassBytes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "wall", position: D3(0, 0, -4)))
        var sequence = Cutscene(duration: 6, cameras: [CameraKey(tick: 0, position: D3(0, 0, 2))])
        sequence.shots = [Shot(name: "A", start: 0, end: 2), Shot(name: "B", start: 2, end: 6)]
        try game.setCutscene(sequence, named: "take")
        var item = job()
        item.sequence = "take"
        item.passes = [.depth, .motion]
        item.noiseThreshold = 0.1
        item.minSamples = 2
        func run(_ request: RenderJobItem) throws -> RenderItemReport {
            let plan = try request.plan()
            return try RenderSequence.render(plan, base: root, live: game, renderer: FrameRenderer.portable(plan))
        }
        func file(_ request: RenderJobItem, _ pass: RenderPass? = nil) throws -> URL {
            root.appendingPathComponent(try request.plan().path(frame: 3, pass: pass))
        }
        let full = try run(item)
        XCTAssertEqual(full.written, 5)
        XCTAssertEqual(full.temporal?.resets, 2, "the shot boundary resets even identical cameras")
        let reference = try Data(contentsOf: file(item))
        XCTAssertEqual(try run(item).skipped, 5)
        try FileManager.default.removeItem(at: file(item))
        let resumed = try run(item)
        XCTAssertEqual(resumed.written, 1)
        XCTAssertEqual(resumed.temporal?.warmupFrames, 1)
        XCTAssertEqual(try Data(contentsOf: file(item)), reference)
        var range = item
        range.output = "seek.####.png"
        range.frameRange = [4, 4]
        let seek = try run(range)
        XCTAssertEqual(seek.temporal?.warmupFrames, 1)
        XCTAssertEqual(try Data(contentsOf: file(range)), reference)
        range.output = "raw.####.png"
        range.temporalDenoise = nil
        _ = try run(range)
        for pass in [RenderPass.depth, .motion] {
            XCTAssertEqual(try Data(contentsOf: file(range, pass)), try Data(contentsOf: file(item, pass)))
        }
    }
}
