import Foundation
import XCTest
@testable import Meridian

final class ExpandedAOVTests: XCTestCase {
    private static func makeScene() throws -> (scene: RenderScene, game: Game) {
        let game = Game(terrain: false)
        let eye = D3(0.4, 1.4, 4.2)
        let dir = normalized(V3(D3(0, 0.4, 0) - eye))
        game.camera = Camera(position: eye, yaw: atan2f(dir.x, -dir.z), pitch: asinf(dir.y),
                             fovY: 0.72, near: 0.1, far: 30)
        game.environment.sunDirection = normalized(V3(0.65, 0.75, 0.35))
        game.environment.sunColor = V3(3.8, 3.5, 3.1)
        game.environment.fogDensity = 0
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                               scale: V3(12, 1, 12), color: V3(0.5, 0.5, 0.48), roughness: 0.85))
        try game.upsert(Entity(id: "boxA", mesh: "cube", position: D3(-0.75, 0.5, 0),
                               scale: V3(1, 1, 1), yaw: 0.35, color: V3(0.85, 0.25, 0.2), roughness: 0.25))
        let sphereMesh = try ShapeRecipe(kind: "sphere", radius: 0.6, segments: 24).build()
        game.register(mesh: sphereMesh, as: "aovSphere")
        try game.upsert(Entity(id: "ballB", mesh: "aovSphere", position: D3(0.8, 0.6, -0.3),
                               color: V3(0.2, 0.55, 0.88), metallic: 0.85, roughness: 0.18))
        var lamp = Entity(id: "lamp", mesh: "cube", position: D3(0, 2.0, -1.6),
                          scale: V3(0.8, 0.4, 0.1), color: .zero, emission: V3(4.0, 3.2, 2.0), roughness: 1)
        lamp.emissionLight = true
        try game.upsert(lamp)
        let scene = game.scene(indirect: false, aspect: 4.0 / 3.0)
        return (scene, game)
    }

    func testChannelNamesAndEXRPixelTypesAndUnrequestedEmpty() throws {
        XCTAssertEqual(RenderPass.position.channels, ["P.X", "P.Y", "P.Z"])
        XCTAssertEqual(RenderPass.uv.channels, ["UV.u", "UV.v"])
        XCTAssertEqual(RenderPass.ao.channels, ["ao"])
        XCTAssertEqual(RenderPass.mist.channels, ["mist"])
        XCTAssertEqual(RenderPass.shadow.channels, ["shadow"])
        XCTAssertEqual(RenderPass.diffuse.channels, ["diffuse.R", "diffuse.G", "diffuse.B"])
        XCTAssertEqual(RenderPass.specular.channels, ["specular.R", "specular.G", "specular.B"])
        XCTAssertEqual(RenderPass.indirect.channels, ["indirect.R", "indirect.G", "indirect.B"])

        let (scene, _) = try Self.makeScene()
        let settings = try RenderSettings(width: 32, height: 24)
        let cpu = RayRenderer()

        // Requesting no expanded passes leaves all arrays empty.
        let (_, emptyPasses) = try cpu.renderWithPasses(scene, settings: settings, samples: 2, bounces: 1,
                                                        passes: [.depth, .normal])
        XCTAssertTrue(emptyPasses.position.isEmpty)
        XCTAssertTrue(emptyPasses.uv.isEmpty)
        XCTAssertTrue(emptyPasses.ao.isEmpty)
        XCTAssertTrue(emptyPasses.mist.isEmpty)
        XCTAssertTrue(emptyPasses.shadow.isEmpty)
        XCTAssertTrue(emptyPasses.diffuse.isEmpty)
        XCTAssertTrue(emptyPasses.specular.isEmpty)
        XCTAssertTrue(emptyPasses.indirect.isEmpty)

        // Legacy 6 passes stay bit-identical in PassTracer.
        let tracer = PassTracer()
        let legacy: Set<RenderPass> = [.depth, .normal, .albedo, .emission, .motion, .object]
        let p1 = tracer.render(scene, previous: nil, width: 32, height: 24, passes: legacy)
        XCTAssertTrue(p1.position.isEmpty)
        XCTAssertTrue(p1.diffuse.isEmpty)
        let pAll = tracer.render(scene, previous: nil, width: 32, height: 24, passes: Set(RenderPass.allCases))
        XCTAssertEqual(p1.depth, pAll.depth)
        XCTAssertEqual(p1.normal, pAll.normal)
        XCTAssertEqual(p1.albedo, pAll.albedo)
        XCTAssertEqual(p1.emission, pAll.emission)
        XCTAssertEqual(p1.motion, pAll.motion)

        // EXR round-trip with default pixel types (P.* and UV.* stay float; ao/mist/shadow/diffuse/specular/indirect are half).
        var layers = ImageLayers(width: 32, height: 24)
        pAll.write(into: &layers)
        layers.store(nil)
        for ch in ["P.X", "P.Y", "P.Z", "UV.u", "UV.v", "Z"] {
            XCTAssertFalse(layers.half.contains(ch), "\(ch) should remain float")
        }
        for ch in ["ao", "mist", "shadow", "diffuse.R", "specular.G", "indirect.B"] {
            XCTAssertTrue(layers.half.contains(ch), "\(ch) should default to half")
        }
        let tmpExr = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".exr")
        defer { try? FileManager.default.removeItem(at: tmpExr) }
        try layers.writeEXR(to: tmpExr, compression: .preferred)
        let decoded = try ImageLayers(exr: Data(contentsOf: tmpExr))
        XCTAssertEqual(Set(decoded.channels.keys), Set(RenderPass.allCases.flatMap(\.channels)))
    }

    func testCPUBeautyDecompositionAndSequenceEXRRoundTrip() throws {
        let (scene, game) = try Self.makeScene()
        let settings = try RenderSettings(width: 48, height: 36)
        let cpu = RayRenderer()
        let allTraced = RenderPass.tracedAOVs.union([.emission])
        let (beauty, pf) = try cpu.renderWithPasses(scene, settings: settings, samples: 8, bounces: 2,
                                                    passes: allTraced)
        XCTAssertEqual(pf.position.count, 48 * 36)
        XCTAssertEqual(pf.uv.count, 48 * 36)
        XCTAssertEqual(pf.ao.count, 48 * 36)
        XCTAssertEqual(pf.mist.count, 48 * 36)
        XCTAssertEqual(pf.shadow.count, 48 * 36)
        XCTAssertEqual(pf.diffuse.count, 48 * 36)
        XCTAssertEqual(pf.specular.count, 48 * 36)
        XCTAssertEqual(pf.indirect.count, 48 * 36)
        XCTAssertEqual(pf.emission.count, 48 * 36)

        var maxErr: Float = 0
        var hasShadowed = false, hasLit = false, hasAO = false, hasDiff = false, hasSpec = false
        for i in beauty.pixels.indices {
            let sum = pf.diffuse[i] + pf.specular[i] + pf.indirect[i] + pf.emission[i]
            let err = length(sum - beauty.pixels[i])
            maxErr = max(maxErr, err)
            if pf.shadow[i] < 0.2 { hasShadowed = true }
            if pf.shadow[i] > 0.8 && pf.position[i] != .zero { hasLit = true }
            if pf.ao[i] < 0.85 { hasAO = true }
            if pf.diffuse[i].max() > 0.1 { hasDiff = true }
            if pf.specular[i].max() > 0.05 { hasSpec = true }
        }
        XCTAssertLessThan(maxErr, 1e-4, "diffuse + specular + indirect + emission must match beauty (maxErr=\(maxErr))")
        XCTAssertTrue(hasShadowed && hasLit && hasAO && hasDiff && hasSpec)

        // RenderSequence integration + float EXR exact round-trip.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var item = RenderJobItem(output: "shot.####.exr")
        item.renderer = .cpuPath
        item.width = 32; item.height = 24
        item.samples = 4; item.bounces = 2
        item.ticks = 2; item.fps = 30
        item.pixelType = .float
        item.passes = Array(allTraced).sorted()
        let plan = try item.plan()
        let renderer = try FrameRenderer.portable(plan)
        let report = try RenderSequence.run(plan, game: game, ticks: 2, base: dir, renderer: renderer)
        XCTAssertEqual(report.written, 1)
        let read = try ImageLayers(exr: Data(contentsOf: dir.appendingPathComponent("shot.0001.exr")))
        XCTAssertNotNil(read.channels["P.X"])
        XCTAssertNotNil(read.channels["diffuse.R"])
        XCTAssertNotNil(read.channels["indirect.B"])
        XCTAssertNotNil(read.channels["emission.R"])
    }

    #if os(macOS)
    func testMetalBeautyDecompositionAndContactSheet() throws {
        guard MetalRayRenderer.isSupported else { throw XCTSkip("Metal ray tracing unavailable") }
        let (scene, _) = try Self.makeScene()
        let outDir = ProcessInfo.processInfo.environment["MERIDIAN_LANE1_PNG_OUT"]
        let w = outDir != nil ? 192 : 64
        let h = outDir != nil ? 144 : 48
        let settings = try RenderSettings(width: w, height: h)
        let gpu = try MetalRayRenderer()
        let allTraced = RenderPass.tracedAOVs.union([.emission])

        // Warm up AOV and non-AOV PSOs before timing steady-state cost.
        let warm = try RenderSettings(width: 16, height: 16)
        _ = try gpu.renderWithPasses(scene, settings: warm, samples: 1, bounces: 1, passes: allTraced)
        _ = try gpu.renderWithPasses(scene, settings: warm, samples: 1, bounces: 1, passes: [])

        let t0 = ContinuousClock.now
        let (beauty, pf) = try gpu.renderWithPasses(scene, settings: settings, samples: 16, bounces: 2,
                                                    passes: allTraced)
        let dAov = ContinuousClock.now - t0
        let t1 = ContinuousClock.now
        let (_, none) = try gpu.renderWithPasses(scene, settings: settings, samples: 16, bounces: 2, passes: [])
        let dNoAov = ContinuousClock.now - t1
        if ProcessInfo.processInfo.environment["MERIDIAN_LANE1_BENCH"] != nil {
            let aovMs = Double(dAov.components.seconds) * 1000 + Double(dAov.components.attoseconds) * 1e-15
            let noMs = Double(dNoAov.components.seconds) * 1000 + Double(dNoAov.components.attoseconds) * 1e-15
            print(String(format: "BENCH aov %dx%d 16spp noAOV=%.1fms all9AOV=%.1fms", w, h, noMs, aovMs))
        }
        var maxErr: Float = 0
        for i in beauty.pixels.indices {
            let sum = pf.diffuse[i] + pf.specular[i] + pf.indirect[i] + pf.emission[i]
            maxErr = max(maxErr, length(sum - beauty.pixels[i]))
        }
        XCTAssertLessThan(maxErr, 1e-4, "Metal diffuse + specular + indirect + emission must match beauty (maxErr=\(maxErr))")

        // Verify disabled AOV path allocates nothing.
        XCTAssertTrue(none.position.isEmpty && none.diffuse.isEmpty && none.ao.isEmpty)

        if let outDir {
            let folder = URL(fileURLWithPath: outDir, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // 3x3 contact sheet: beauty, position, uv, ao, mist, shadow, diffuse, specular, indirect
            let tiles: [[V3]] = [
                beauty.pixels,
                pf.position.map { p in p == .zero ? .zero : V3(saturate((p.x + 3) / 6), saturate((p.y + 1) / 4), saturate((p.z + 3) / 6)) },
                pf.uv.map { u in V3(u.x - floorf(u.x), u.y - floorf(u.y), 0) },
                pf.ao.map { V3(repeating: $0) },
                pf.mist.map { V3(repeating: min(1, $0 * 4)) },
                pf.shadow.map { V3(repeating: $0) },
                pf.diffuse,
                pf.specular,
                pf.indirect,
            ]
            let cw = w * 3, ch = h * 3
            var sheet = [V3](repeating: .zero, count: cw * ch)
            for (t, pixels) in tiles.enumerated() {
                let ox = (t % 3) * w, oy = (t / 3) * h
                for y in 0..<h {
                    for x in 0..<w {
                        sheet[(oy + y) * cw + (ox + x)] = pixels[y * w + x]
                    }
                }
            }
            let frame = HDRFrame(width: cw, height: ch, pixels: sheet)
            try frame.png(settings: try RenderSettings(width: cw, height: ch)).write(to: folder.appendingPathComponent("aov-contact-sheet.png"))
        }
    }
    #endif
}
