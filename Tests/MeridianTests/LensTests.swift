import XCTest
@testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class LensTests: XCTestCase {
    @MainActor func testZeroSkinMaskLeavesFineDetailIntact() async throws {
        let game = Game(terrain: false)
        let stripes = (0..<64).map { i in V4(repeating: i.isMultiple(of: 2) ? 1 : 0.03) }
        game.register(texture: try Texture2D(width: 64, height: 1, pixels: stripes), as: "detail")
        game.register(texture: try Texture2D(width: 1, height: 1, pixels: [V4(1, 1, 1, 0)]), as: "mask")
        var face = Entity(id: "panel", position: D3(0, 0, -0.32), scale: V3(0.23, 0.23, 0.04),
                          texture: "detail", orm: "mask")
        game.camera.fovY = 0.4
        try game.upsert(face)
        let plain = game.scene()
        face.shading = .skin
        try game.upsert(face)
        let masked = game.scene()
        face.orm = nil
        try game.upsert(face)
        let diffused = game.scene()
        let settings = try RenderSettings(width: 160, height: 96)
        func check(_ draw: (RenderScene) throws -> HDRFrame) throws {
            let a = try draw(plain), b = try draw(masked), c = try draw(diffused)
            func deviation(_ image: HDRFrame) -> Float {
                zip(a.pixels, image.pixels).reduce(Float.zero) { max($0, length($1.0 - $1.1)) }
            }
            XCTAssertLessThan(deviation(b), 0.002)
            XCTAssertGreaterThan(deviation(c), 0.02)
        }
        let renderer = SoftwareRenderer()
        try check { renderer.render($0, settings: settings) }
        #if canImport(MetalKit)
        if MTLCreateSystemDefaultDevice() != nil {
            let gpu = try AppleRenderer()
            try check { try gpu.render($0, settings: settings) }
        }
        #endif
    }

    func testAutofocusAndDiopterInterpolationAtLargeCoordinates() throws {
        let game = Game(terrain: false)
        let p = D3(1e12, 1, -1e12)
        try game.upsert(Entity(id: "mark", position: p))
        let glass = CameraLens(fStop: 1.8)
        let tracking = Cutscene(duration: 120, cameras: [
            CameraKey(tick: 0, position: p + D3(-4, 0, 3), target: "mark", lens: glass),
            CameraKey(tick: 60, position: p + D3(4, 0, 3), target: "mark", lens: glass)])
        try game.setCutscene(tracking, named: "track")
        try game.playCutscene("track", at: 30)
        XCTAssertEqual(game.viewCamera.lens?.focusDistance, 3)
        var pull = tracking
        pull.cameras[0].lens?.focusDistance = 1
        pull.cameras[1].lens?.focusDistance = 9
        try game.setCutscene(pull, named: "pull")
        try game.playCutscene("pull", at: 30)
        XCTAssertEqual(try XCTUnwrap(game.viewCamera.lens?.focusDistance), 1.8, accuracy: 0.00001)
        let restored = Game()
        try restored.load(game.save())
        XCTAssertEqual(restored.viewCamera, game.viewCamera)
        pull.cameras[0].lens?.fStop = 0
        XCTAssertThrowsError(try game.setCutscene(pull, named: "pull"))
        XCTAssertEqual(game.cutsceneStatus?.name, "pull")
    }

    func testSkinDiffusionRejectsClothingAcrossSameDepthAndNonSkinEdges() {
        let w = 48, h = 24, n = w * h
        var depth = [Float](repeating: -0.35, count: n)
        var pixels = [V3](repeating: .zero, count: n)
        for i in 0..<n where i % w >= w / 2 { depth[i] = 0.35; pixels[i] = V3(0, 0, 1) }
        let left = w * 12 + 23
        pixels[left] = V3(1, 1, 0)
        let filtered = depth.withUnsafeBufferPointer {
            LensFilter.apply(pixels, depth: $0, width: w, height: h, optics: V4(0, 5, 0, 1.5))
        }
        XCTAssertEqual(filtered[left].z, 0)
        XCTAssertGreaterThan(filtered[left - 1].x + filtered[left - 2].x + filtered[left - w].x, 0)
        XCTAssertLessThan(filtered[left].x, filtered[left].y)
        XCTAssertEqual(filtered[left + 1], V3(0, 0, 1))
    }

    @MainActor func testDistantPointLightStaysContinuousBehindAFocusedPost() async throws {
        let w = 130, h = 114
        let settings = try RenderSettings(width: w, height: h)
        let camera = Camera(position: .zero, pitch: 0, fovY: 0.435,
                            lens: CameraLens(fStop: 0.7, focusDistance: 0.32))
        let corners = [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)]
        let vertices = corners.map { Vertex(position: V3($0.x, $0.y, 0), normal: V3(0, 0, 1), uv: .zero) }
        let quad = Mesh(vertices: vertices, indices: [0, 1, 2, 2, 3, 0])
        func panel(_ z: Float, _ x: Int, _ size: V2, _ light: V3) -> Draw {
            let metre = 2 * tanf(camera.fovY / 2) * z / Float(h)
            return Draw(mesh: quad, material: Material(color: .zero, metallic: 1, emission: light),
                        offset: V3(Float(x) * metre, 0, -z), scale: V3(size.x * metre / 2, size.y * metre / 2, 1))
        }
        let wall = panel(9, 0, V2(140, 120), .zero)
        func check(_ render: (RenderScene) throws -> HDRFrame) throws {
            // Traverse all four phases of the reduced image. The 2 x 2 light
            // should keep its energy, centroid and a smooth 22 px aperture.
            var last: [V3]?
            for shift in 0..<4 {
                let lamp = panel(4, shift, V2(2, 2), V3(24, 0, 0))
                func image(_ draws: [Draw]) throws -> [V3] {
                    try render(RenderScene(camera: camera, draws: draws, sunColor: .zero, fogDensity: 0)).pixels
                }
                let pixels = try image([wall, lamp])
                let center = w / 2 + shift
                var power: Float = 0, moment: Float = 0, delta: Float = 0
                var sum: Float = 0, squares: Float = 0, count: Float = 0
                for y in 0..<h {
                    for x in 1..<w {
                        let i = y * w + x, v = pixels[i].x
                        let dx = Float(x - center) + 0.5, dy = Float(y - h / 2) + 0.5
                        power += v
                        moment += v * dx
                        if let last { delta += abs(v - last[i - 1].x) }
                        if dx * dx + dy * dy < 169 {
                            sum += v
                            squares += v * v
                            count += 1
                        }
                    }
                }
                XCTAssertEqual(power, 96, accuracy: 4)
                XCTAssertLessThan(abs(moment / power), 0.5)
                XCTAssertLessThan(delta / power, 0.4)
                XCTAssertLessThan(count * squares / (sum * sum), 1.25)
                last = pixels
                let post = panel(0.32, shift + 9, V2(4, 80), V3(0, 5, 0))
                let occluded = try image([wall, lamp, post])
                let row = (h / 2) * w + center
                for x in 7...10 { XCTAssertLessThan(length(occluded[row + x] - V3(0, 5, 0)), 0.001) }
                XCTAssertLessThan(occluded[row + 6].y, 0.001)
                XCTAssertLessThan(occluded[row + 11].y, 0.001)
            }
        }
        let software = SoftwareRenderer()
        try check { software.render($0, settings: settings) }
        #if canImport(MetalKit)
        if MTLCreateSystemDefaultDevice() != nil {
            let metal = try MetalRenderer()
            try check { try metal.render($0, settings: settings) }
            let system = try AppleRenderer()
            try check { try system.render($0, settings: settings) }
        }
        #endif
    }

    @MainActor func testDefocusReducesBackgroundContrastOnAllRenderers() async throws {
        let game = Game(terrain: false)
        var pixels = [V4]()
        for i in 0..<64 { pixels.append(V4(repeating: (i / 4).isMultiple(of: 2) ? 1 : 0.03)) }
        game.register(texture: try Texture2D(width: 64, height: 1, pixels: pixels), as: "stripes")
        try game.upsert(Entity(id: "wall", position: D3(0, 0, -3.05), scale: V3(1.8, 1.8, 0.1), texture: "stripes"))
        game.camera.fovY = 0.36
        game.environment.sunDirection = V3(0, 0, 1)
        let settings = try RenderSettings(width: 100, height: 64)
        let sharp = game.scene()
        game.camera.lens = CameraLens(fStop: 1.2, focusDistance: 3)
        let focused = game.scene()
        game.camera.lens?.focusDistance = 0.55
        let blurred = game.scene()
        func contrast(_ image: HDRFrame) -> Float {
            var total: Float = 0
            for y in 12..<52 {
                for x in 12..<88 {
                    let k = y * image.width + x
                    total += abs(image.pixels[k].x - image.pixels[k - 1].x)
                }
            }
            return total
        }
        func check(_ render: (RenderScene) throws -> HDRFrame) throws {
            let a = try render(sharp), b = try render(focused), c = try render(blurred)
            XCTAssertGreaterThan(contrast(a), 1)
            XCTAssertEqual(contrast(a), contrast(b), accuracy: 0.005)
            XCTAssertLessThan(contrast(c), contrast(a) * 0.62)
            XCTAssertTrue(c.pixels.allSatisfy { Meridian.length($0).isFinite })
        }
        let software = SoftwareRenderer()
        try check { software.render($0, settings: settings) }
        let tracer = RayRenderer()
        let trace = try tracer.render(blurred, settings: settings, samples: 4, bounces: 1)
        XCTAssertTrue(trace.pixels.allSatisfy { Meridian.length($0).isFinite })
        XCTAssertNotEqual(trace.pixels, try tracer.render(sharp, settings: settings, samples: 4, bounces: 1).pixels)
        #if canImport(MetalKit)
        if let gpu = MTLCreateSystemDefaultDevice() {
            let metal = try MetalRenderer()
            try check { try metal.render($0, settings: settings) }
            let system = try AppleRenderer()
            try check { try system.render($0, settings: settings) }
            if gpu.supportsRaytracing {
                let rt = try MetalRayRenderer()
                let result = try rt.render(blurred, settings: settings, samples: 4, bounces: 1)
                XCTAssertTrue(result.pixels.allSatisfy { Meridian.length($0).isFinite })
            }
        }
        #endif
    }
}
