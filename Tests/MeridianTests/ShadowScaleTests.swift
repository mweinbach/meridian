import Dispatch
import Foundation
import XCTest
@testable import Meridian

/// Verifies scale-invariant directional shadow cascades across Software,
/// classic Metal, and Metal 4.1, including close-ups on huge casters,
/// explicit radius/far-cascade overrides, and texel-size stability.
final class ShadowScaleTests: XCTestCase {
    private static let sun = normalized(V3(-0.5, 0.72, 0.87))

    private static func lookCamera(from eye: D3, at target: D3, fovY: Float = 1.05, near: Float, far: Float) -> Camera {
        let d = normalized(V3(target - eye))
        return Camera(position: eye, yaw: atan2f(d.x, -d.z), pitch: asinf(d.y), fovY: fovY, near: near, far: far)
    }

    private static func benchmarkScene(scale s: Float, fovY: Float = 1.05) -> RenderScene {
        let eye = D3(Double(2.2 * s), Double(1.6 * s), Double(2.6 * s))
        let target = D3(0, Double(0.4 * s), 0)
        let camera = lookCamera(from: eye, at: target, fovY: fovY, near: 0.01 * s, far: 50 * s)
        let shift = -V3(eye)
        let floor = Draw(mesh: .cube(), material: Material(color: V3(0.6, 0.58, 0.55), roughness: 0.8),
                         offset: shift + V3(0, -0.1 * s, 0), scale: V3(6 * s, 0.2 * s, 6 * s))
        let box = Draw(mesh: .cube(), material: Material(color: V3(0.52, 0.52, 0.55), roughness: 0.7),
                       offset: shift + V3(0, 0.5 * s, 0), scale: V3(repeating: s))
        let post = Draw(mesh: .cube(), material: Material(color: V3(0.52, 0.52, 0.55), roughness: 0.7),
                        offset: shift + V3(-1.2 * s, 1.0 * s, 0.3 * s), scale: V3(0.1 * s, 2.0 * s, 0.1 * s))
        return RenderScene(camera: camera, draws: [floor, box, post], sunDirection: sun,
                           sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0)
    }

    private static func ringMesh() throws -> Mesh {
        let json = #"""
        {"kind":"cylinder","radius":0.005,"height":0.006,"segments":32,"edits":[
          {"kind":"inset","select":{"kind":"normal","direction":[0,1,0]},"amount":0.0005},
          {"kind":"extrude","select":{"kind":"shrink","of":[{"kind":"normal","direction":[0,1,0]}]},"amount":-0.005},
          {"kind":"crease","select":{"kind":"union","of":[
            {"kind":"box","element":"edge","low":[-0.02,0.0028,-0.02],"high":[0.02,0.0032,0.02]},
            {"kind":"box","element":"edge","low":[-0.02,-0.0032,-0.02],"high":[0.02,-0.0028,0.02]}
          ]},"amount":1},
          {"kind":"subdivide","count":1}
        ]}
        """#
        return try JSONDecoder().decode(ShapeRecipe.self, from: Data(json.utf8)).build()
    }

    private static func ringOnSlabScene(eye: D3) throws -> RenderScene {
        let ring = try ringMesh()
        let camera = lookCamera(from: eye, at: D3(0, 0.003, 0), fovY: 0.56, near: 0.001, far: 500)
        let shift = -V3(eye)
        let slab = Draw(mesh: .cube(), material: Material(color: V3(0.6, 0.58, 0.55), roughness: 0.8),
                        offset: shift + V3(0, -0.1, 0), scale: V3(400, 0.2, 400))
        let ringDraw = Draw(mesh: ring, material: Material(color: V3(repeating: 0.52), roughness: 0.7),
                            offset: shift + V3(0, 0.003, 0))
        return RenderScene(camera: camera, draws: [slab, ringDraw], sunDirection: sun,
                           sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0)
    }

    private static func compare(_ a: [UInt8], _ b: [UInt8]) -> (meanChannelDiff: Double, outlierFraction: Double) {
        let pixels = a.count / 4
        var sum = 0
        var outliers = 0
        for i in stride(from: 0, to: a.count, by: 4) {
            let dr = abs(Int(a[i]) - Int(b[i]))
            let dg = abs(Int(a[i + 1]) - Int(b[i + 1]))
            let db = abs(Int(a[i + 2]) - Int(b[i + 2]))
            sum += dr + dg + db
            if max(dr, dg, db) > 24 { outliers += 1 }
        }
        return (Double(sum) / Double(pixels * 3), Double(outliers) / Double(pixels))
    }

    private static func luminance(_ bytes: [UInt8], width: Int, x: Int, y: Int) -> Float {
        let i = (y * width + x) * 4
        return (0.2126 * Float(bytes[i]) + 0.7152 * Float(bytes[i + 1]) + 0.0722 * Float(bytes[i + 2])) / 255
    }

    private static func saveIfRequested(_ frame: HDRFrame, settings: RenderSettings, name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["MERIDIAN_SAVE_SHADOW_TESTS"] else { return }
        let url = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name + ".png")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try frame.png(settings: settings).write(to: url)
    }

    @MainActor func testSceneMatchesAcrossScalesOnAllRasterBackends() async throws {
        let scales: [Float] = [0.01, 1.0 / 64.0, 1.0, 64.0, 100.0, 1000.0]
        let settings = try RenderSettings(width: 200, height: 200)

        let refLayout = Self.benchmarkScene(scale: 1).shadowCascades(aspect: 1)
        XCTAssertNil(refLayout.far, "bounded benchmark scene fits in one cascade")
        for s in scales {
            let layout = Self.benchmarkScene(scale: s).shadowCascades(aspect: 1)
            XCTAssertEqual(layout.near.halfWidth / s, refLayout.near.halfWidth, accuracy: 1e-4,
                           "cascade halfWidth did not scale linearly at s=\(s)")
            XCTAssertNil(layout.far, "bounded scene at s=\(s) should stay in one cascade")
        }

        func verify(label: String, render: (RenderScene) throws -> HDRFrame) throws {
            let refFrame = try render(Self.benchmarkScene(scale: 1))
            let ref = refFrame.rgba8(settings: settings)
            // Confirm a visible cast shadow exists to the right of the box.
            let litFloor = Self.luminance(ref, width: 200, x: 100, y: 180)
            let darkShadow = Self.luminance(ref, width: 200, x: 150, y: 115)
            XCTAssertGreaterThan(litFloor - darkShadow, 0.15, "\(label) s=1 missing box shadow (lit=\(litFloor), shadow=\(darkShadow))")

            for s in scales {
                let frame = try render(Self.benchmarkScene(scale: s))
                if s == 64 || s == 1000 || s == 0.01 || s == 1 {
                    let tag = s == 1 ? "1" : s == 64 ? "64" : s == 1000 ? "1000" : "0.01"
                    try Self.saveIfRequested(frame, settings: settings, name: "scale-\(tag)-\(label)")
                }
                let bytes = frame.rgba8(settings: settings)
                let diff = Self.compare(ref, bytes)
                print(String(format: "SCALE %@ s=%g mean=%.4f outliers=%.3f%%", label, s, diff.meanChannelDiff, diff.outlierFraction * 100))
                XCTAssertLessThan(diff.meanChannelDiff, 1.0, "\(label) s=\(s) mean channel diff \(diff.meanChannelDiff)")
                XCTAssertLessThan(diff.outlierFraction, 0.01, "\(label) s=\(s) outliers \(diff.outlierFraction * 100)%")
            }

            // Byte-identical determinism at s=64.
            let s64 = Self.benchmarkScene(scale: 64)
            let a = try render(s64).rgba8(settings: settings)
            let b = try render(s64).rgba8(settings: settings)
            XCTAssertEqual(a, b, "\(label) s=64 must be deterministic")
        }

        let software = SoftwareRenderer()
        try verify(label: "software") { software.render($0, settings: settings) }

        #if canImport(MetalKit)
        let classic = try AppleRenderer(backend: .classic)
        try verify(label: "classic") { try classic.render($0, settings: settings) }

        if let direct = try? AppleRenderer(backend: .metal4) {
            try verify(label: "metal4") { try direct.render($0, settings: settings) }
        }
        #endif
    }

    @MainActor func testTinyRingOnHugeSlabGetsSharpShadow() async throws {
        let steep = try Self.ringOnSlabScene(eye: D3(0.01, 0.022, 0.016))
        let steepLayout = steep.shadowCascades(aspect: 1)
        print("RING_STEEP near=\(steepLayout.near.halfWidth) depth=\(steepLayout.near.halfDepth) far=\(String(describing: steepLayout.far?.halfWidth))")
        XCTAssertLessThan(steepLayout.near.halfWidth, 0.05)

        let shallow = try Self.ringOnSlabScene(eye: D3(0.015, 0.008, 0.024))
        let shallowLayout = shallow.shadowCascades(aspect: 1)
        print("RING_SHALLOW near=\(shallowLayout.near.halfWidth) depth=\(shallowLayout.near.halfDepth) far=\(String(describing: shallowLayout.far?.halfWidth))")
        XCTAssertLessThan(shallowLayout.near.halfWidth, 0.1)
        XCTAssertNotNil(shallowLayout.far, "shallow view across 400 m slab should keep a far cascade")

        let settings = try RenderSettings(width: 240, height: 240)
        func checkRing(_ frame: HDRFrame, label: String) throws {
            try Self.saveIfRequested(frame, settings: settings, name: "ring-slab-\(label)")
            let bytes = frame.rgba8(settings: settings)
            func mean(_ xs: Range<Int>, _ ys: Range<Int>) -> Float {
                var sum: Float = 0, count: Float = 0
                for y in ys { for x in xs { sum += Self.luminance(bytes, width: 240, x: x, y: y); count += 1 } }
                return sum / count
            }
            // Same regions as ThinWallShadowTests' standalone 1 cm ring.
            let lit = mean(145..<180, 55..<85)
            let dark = mean(58..<95, 95..<120)
            XCTAssertGreaterThan(lit - dark, 0.15, "\(label): ring-on-slab inner shadow missing (lit=\(lit), dark=\(dark))")
            // Also verify the slab outside the shadow stays uniformly lit (no giant-triangle self-shadowing)
            // and the ring's cast shadow falls on the slab to its right.
            let slabTopLeft = mean(10..<40, 10..<40)
            let slabBottomLeft = mean(10..<40, 200..<230)
            XCTAssertEqual(slabTopLeft, slabBottomLeft, accuracy: 0.05,
                           "\(label): unshadowed slab is uneven (top=\(slabTopLeft), bottom=\(slabBottomLeft))")
            let slabShadow = mean(205..<235, 100..<150)
            XCTAssertGreaterThan(slabTopLeft - slabShadow, 0.15,
                                 "\(label): ring-on-slab cast shadow missing (lit=\(slabTopLeft), shadow=\(slabShadow))")
        }

        try checkRing(SoftwareRenderer().render(steep, settings: settings), label: "software")
        #if canImport(MetalKit)
        try checkRing(try AppleRenderer(backend: .classic).render(steep, settings: settings), label: "classic")
        if let direct = try? AppleRenderer(backend: .metal4) {
            try checkRing(try direct.render(steep, settings: settings), label: "metal4")
        }
        #endif
    }

    func testExplicitOverridesAndFarShadowRadius() {
        let floor = Draw(mesh: .cube(), material: Material(), offset: V3(0, -1, 0), scale: V3(400, 0.2, 400))
        var scene = RenderScene(camera: Camera(position: D3(0, 2, 0)), draws: [floor], sunDirection: Self.sun)
        scene.shadowRadius = 12
        let noFar = scene.shadowCascades(aspect: 16.0 / 9.0)
        XCTAssertEqual(noFar.near.halfWidth, 12)
        XCTAssertEqual(noFar.near.halfDepth, 36)
        XCTAssertNil(noFar.far)

        scene.effects = SceneEffects(farShadowRadius: 80)
        let withFar = scene.shadowCascades(aspect: 16.0 / 9.0)
        XCTAssertEqual(withFar.near.halfWidth, 12)
        XCTAssertEqual(withFar.far?.halfWidth, 80)
        XCTAssertEqual(withFar.far?.halfDepth, 240)
        XCTAssertNil(withFar.far?.center)

        scene.effects = SceneEffects(farShadowRadius: 10)
        XCTAssertNil(scene.shadowCascades(aspect: 1).far)

        scene.shadowRadius = nil
        scene.effects = SceneEffects(farShadowRadius: 120)
        let autoWithFar = scene.shadowCascades(aspect: 16.0 / 9.0)
        XCTAssertEqual(autoWithFar.far?.halfWidth, 120)
        XCTAssertNil(autoWithFar.far?.center)

        scene.shadowRadius = 1.5
        scene.shadowCenter = V3(0, 0, -2)
        scene.effects = nil
        let centered = scene.shadowCascades(aspect: 1)
        XCTAssertEqual(centered.near.center, V3(0, 0, -2))
        XCTAssertEqual(centered.near.halfWidth, 1.5)
        XCTAssertEqual(centered.near.halfDepth, 4.5)
        XCTAssertNil(centered.far)

        // Verify a scene with explicit farShadowRadius casts a distant shadow past near.
        let farFloor = Draw(mesh: .cube(), material: Material(color: V3(repeating: 0.6)), offset: V3(0, -1, 0), scale: V3(400, 0.2, 400))
        let distantTower = Draw(mesh: .cube(), material: Material(color: V3(repeating: 0.5)), offset: V3(0, 15, -45), scale: V3(8, 30, 8))
        var farScene = RenderScene(camera: Camera(position: D3(0, 20, 0), pitch: -0.35, fovY: 0.9, near: 0.1, far: 500),
                                   draws: [farFloor, distantTower], sunDirection: Self.sun, fogDensity: 0)
        farScene.shadowRadius = 8
        farScene.effects = SceneEffects(farShadowRadius: 80)
        let farLayout = farScene.shadowCascades(aspect: 1)
        XCTAssertEqual(farLayout.near.halfWidth, 8)
        XCTAssertEqual(farLayout.far?.halfWidth, 80)
        let shadows = SoftwareShadows(farScene, width: 160, height: 160)
        XCTAssertNotNil(shadows)
        // A point on the floor directly behind the tower along -sun must be shadowed via the far cascade.
        let shadowPoint = V3(0, 15, -45) - Self.sun * (15.9 / Self.sun.y)
        XCTAssertLessThan(shadows?.visibility(shadowPoint, normal: V3(0, 1, 0)) ?? 1, 0.5)
    }

    func testStabilityAndEdgeCases() {
        // Empty scene returns default without crashing.
        let empty = RenderScene(camera: Camera(), draws: [], sunDirection: Self.sun)
        XCTAssertEqual(empty.shadowCascades(aspect: 1).near.halfWidth, 60)
        XCTAssertNil(empty.shadowCascades(aspect: 1).far)
        XCTAssertNil(SoftwareShadows(empty, width: 64, height: 64))

        // Invalid aspect ratios remain finite.
        let base = Self.benchmarkScene(scale: 1)
        for bad: Float in [0, -1, .nan, .infinity] {
            let layout = base.shadowCascades(aspect: bad)
            XCTAssertTrue(layout.near.halfWidth.isFinite && layout.near.halfWidth > 0)
            XCTAssertTrue(layout.near.halfDepth.isFinite && layout.near.halfDepth > 0)
        }

        // Bounded scene keeps identical halfWidth across small camera moves.
        let refWidth = base.shadowCascades(aspect: 1).near.halfWidth
        for step in 1...5 {
            let dx = Float(step) * 0.03
            let eye = D3(Double(2.2 + dx), 1.6, 2.6)
            let cam = Self.lookCamera(from: eye, at: D3(0, 0.4, 0), near: 0.01, far: 50)
            let moved = RenderScene(camera: cam, draws: base.allDraws.map {
                Draw(mesh: $0.mesh, material: $0.material, offset: $0.offset - V3(dx, 0, 0), scale: $0.scale)
            }, sunDirection: Self.sun, fogDensity: 0)
            XCTAssertEqual(moved.shadowCascades(aspect: 1).near.halfWidth, refWidth, accuracy: 1e-5)
        }

        // Open scene quantizes halfWidth so tiny translations do not change texel size every frame.
        var widths = Set<Float>()
        for step in 0..<10 {
            let dx = Float(step) * 0.01
            let slab = Draw(mesh: .cube(), material: Material(), offset: V3(-dx, -2, 0), scale: V3(1000, 0.2, 1000))
            let open = RenderScene(camera: Camera(position: D3(Double(dx), 2, 0), pitch: -0.05),
                                   draws: [slab], sunDirection: Self.sun)
            widths.insert(open.shadowCascades(aspect: 16.0 / 9.0).near.halfWidth)
        }
        XCTAssertEqual(widths.count, 1, "open-scene near halfWidth jittered under small horizontal motion: \(widths)")

        // Camera looking away from geometry into sky falls back cleanly to finite bounds.
        let away = RenderScene(camera: Camera(position: D3(0, 10, 0), pitch: 1.4),
                               draws: [Draw(mesh: .cube(), material: Material(), offset: V3(0, -10, 0), scale: V3(400, 1, 400))],
                               sunDirection: Self.sun)
        let awayLayout = away.shadowCascades(aspect: 1)
        XCTAssertTrue(awayLayout.near.halfWidth.isFinite && awayLayout.near.halfWidth > 0)

        // Camera inside a large box refines zMin to the wall distance rather than camera.near.
        let room = RenderScene(camera: Camera(position: .zero, near: 0.1, far: 1000),
                               draws: [
                                   Draw(mesh: .cube(), material: Material(), offset: .zero, scale: V3(20, 10, 20)),
                                   Draw(mesh: .cube(), material: Material(), offset: V3(0, -5, -1000), scale: V3(2000, 1, 2000)),
                               ], sunDirection: Self.sun)
        let roomLayout = room.shadowCascades(aspect: 1)
        XCTAssertGreaterThan(roomLayout.near.halfWidth, 5)
    }

    func testMetalFrameMatchesSharedLayout() throws {
        #if canImport(MetalKit)
        let s64 = Self.benchmarkScene(scale: 64)
        let frame = MetalFrame(s64, width: 200, height: 200)
        XCTAssertEqual(frame.casters.count, 3)
        XCTAssertNil(frame.distantCasters)

        let shallow = try Self.ringOnSlabScene(eye: D3(0.015, 0.008, 0.024))
        let shallowFrame = MetalFrame(shallow, width: 240, height: 240)
        XCTAssertNotNil(shallowFrame.distantCasters)
        #endif
    }

    func testExampleSceneCascades() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for name in ["foundry", "harbor", "lightkeeper", "stormwatch"] {
            let url = root.appendingPathComponent("Examples/\(name).scene.json")
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let game = Game(terrain: false)
            try game.load(Data(contentsOf: url), assetRoot: root)
            let scene = game.scene(aspect: 16.0 / 9.0)
            let start = DispatchTime.now().uptimeNanoseconds
            var layout = scene.shadowCascades(aspect: 16.0 / 9.0)
            for _ in 0..<99 { layout = scene.shadowCascades(aspect: 16.0 / 9.0) }
            let us = Double(DispatchTime.now().uptimeNanoseconds - start) / 100_000.0
            let nc = layout.near.center ?? .zero
            var casterInfo = ""
            #if canImport(MetalKit)
            let mf = MetalFrame(scene, width: 1280, height: 720)
            casterInfo = " casters=\(mf.casters.count) farCasters=\(mf.distantCasters?.count ?? -1)"
            #endif
            print("EXAMPLE \(name) draws=\(scene.allDraws.count)\(casterInfo) layoutUS=\(String(format: "%.1f", us)) near=(hw=\(layout.near.halfWidth) hd=\(layout.near.halfDepth) fwd=\(dot(nc, scene.camera.forward))) far=\(layout.far.map { "(hw=\($0.halfWidth) hd=\($0.halfDepth) fwd=\(dot($0.center ?? .zero, scene.camera.forward)))" } ?? "nil")")
            XCTAssertGreaterThan(layout.near.halfWidth, 10, "\(name) near cascade collapsed: \(layout.near)")
            XCTAssertTrue(layout.near.halfWidth.isFinite)
            XCTAssertGreaterThan(layout.far?.halfWidth ?? 0, 100, "\(name) far cascade too small: \(String(describing: layout.far))")
        }
    }
}
