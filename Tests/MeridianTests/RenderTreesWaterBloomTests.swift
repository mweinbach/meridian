import Foundation
import XCTest
@testable import Meridian

final class RenderTreesWaterBloomTests: XCTestCase {
    private static func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func save(_ frame: HDRFrame, settings: RenderSettings, dir: String, name: String) throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try frame.png(settings: settings).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    private static func compare(_ a: [UInt8], _ b: [UInt8], width: Int, rowRange: Range<Int>? = nil) -> (meanChan: Double, meanMax: Double, off24: Double) {
        let height = a.count / (width * 4)
        let rows = rowRange ?? (0..<height)
        var sumChan = 0, sumMax = 0, off = 0, n = 0
        for y in rows {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let dr = abs(Int(a[i]) - Int(b[i]))
                let dg = abs(Int(a[i + 1]) - Int(b[i + 1]))
                let db = abs(Int(a[i + 2]) - Int(b[i + 2]))
                let m = max(dr, dg, db)
                sumChan += dr + dg + db
                sumMax += m
                if m > 24 { off += 1 }
                n += 1
            }
        }
        guard n > 0 else { return (0, 0, 0) }
        return (Double(sumChan) / Double(n * 3), Double(sumMax) / Double(n), Double(off) / Double(n))
    }

    private static func northPointGame() -> Game {
        let game = Game(terrain: true)
        let ground = game.groundHeight(x: -56, z: -82) ?? 0
        let viewHeight = max(ground + 12.5, (game.groundHeight(x: -60, z: -48) ?? 0) + 6)
        game.camera = Camera(position: D3(-60, viewHeight, -48), yaw: -0.105,
                             pitch: Float(atan2(ground + 8.5 - viewHeight, 34)), fovY: 0.94)
        return game
    }

    /// Rebuilds the scene with a filtered draw list while preserving environment,
    /// lighting, camera, and water settings.
    private static func filteredScene(_ base: RenderScene, draws: [Draw], noShadows: Bool = false, noFog: Bool = false) -> RenderScene {
        var s = RenderScene(camera: base.camera, draws: draws, sunDirection: base.sunDirection,
                            sunColor: base.sunColor, fogDensity: noFog ? 0 : base.fogDensity,
                            time: base.time, lights: base.lights, waterLevel: base.waterLevel,
                            weather: base.weather, cloudOffset: base.cloudOffset)
        s.imageLighting = base.imageLighting
        s.effects = base.effects
        s.ocean = base.ocean
        if noShadows {
            // Move a tiny shadow box far below the world so all geometry is unshadowed
            // while keeping the exact same direct sunlight color and angle.
            s.shadowRadius = 1
            s.shadowCenter = V3(0, -10_000, 0)
            s.effects = nil
        }
        return s
    }

    /// Builds a single conifer draw triple (foliage, crowns, bark) at a world offset from the camera.
    private static func singleConifer(lod: Int, angle: Float, fir: Bool = false, height: Float = 18,
                                      seed: UInt32 = 42) -> (foliage: Mesh, crowns: Mesh, bark: Mesh) {
        var leaves = SceneryMesh()
        var crowns = SceneryMesh()
        var bark = SceneryMesh(repeatMetres: 1.65)
        leaves.conifer(base: .zero, height: height, angle: angle, fir: fir, lod: lod, seed: seed,
                       bark: &bark, crowns: &crowns)
        return (Mesh(vertices: leaves.vertices, indices: leaves.indices),
                Mesh(vertices: crowns.vertices, indices: crowns.indices),
                Mesh(vertices: bark.vertices, indices: bark.indices))
    }

    /// Measures the strongest narrow bright vertical ridge inside a foliage mask.
    private static func maxVerticalRidge(_ bytes: [UInt8], width: Int, height: Int,
                                         mask: [Bool], xRange: Range<Int>? = nil) -> (score: Double, x: Int, yRange: Range<Int>, run: Int) {
        func luma(_ x: Int, _ y: Int) -> Double {
            let i = (y * width + x) * 4
            return 0.2126 * Double(bytes[i]) + 0.7152 * Double(bytes[i + 1]) + 0.0722 * Double(bytes[i + 2])
        }
        var best = (score: 0.0, x: 0, yRange: 0..<0, run: 0)
        let loX = max(6, xRange?.lowerBound ?? 6)
        let hiX = min(width - 6, xRange?.upperBound ?? (width - 6))
        guard loX < hiX else { return best }
        // Check ridges of half-width 1...2 against flanking columns at +/-4...6 inside the silhouette.
        for x in loX..<hiX {
            var curRun = 0, curSum = 0.0, curStart = 0
            for y in 0..<height {
                let inside = mask[y * width + x]
                    && mask[y * width + (x - 4)] && mask[y * width + (x + 4)]
                    && mask[y * width + (x - 5)] && mask[y * width + (x + 5)]
                var spike = 0.0
                if inside {
                    let center = max(luma(x - 1, y), luma(x, y), luma(x + 1, y))
                    let left = (luma(x - 6, y) + luma(x - 5, y) + luma(x - 4, y)) / 3.0
                    let right = (luma(x + 4, y) + luma(x + 5, y) + luma(x + 6, y)) / 3.0
                    spike = center - max(left, right)
                }
                if spike > 8.0 {
                    if curRun == 0 { curStart = y }
                    curRun += 1
                    curSum += spike
                } else {
                    if curRun >= 20 {
                        let mean = curSum / Double(curRun)
                        if mean > best.score { best = (mean, x, curStart..<(curStart + curRun), curRun) }
                    }
                    curRun = 0; curSum = 0
                }
            }
            if curRun >= 20 {
                let mean = curSum / Double(curRun)
                if mean > best.score { best = (mean, x, curStart..<(curStart + curRun), curRun) }
            }
        }
        return best
    }

    private static func lookCamera(from eye: D3, at target: D3, fovY: Float, near: Float = 0.1, far: Float = 5000) -> Camera {
        let d = normalized(V3(target - eye))
        return Camera(position: eye, yaw: atan2f(d.x, -d.z), pitch: asinf(d.y), fovY: fovY, near: near, far: far)
    }

    @MainActor
    private static func availableBackends() throws -> [(String, (RenderScene, RenderSettings) throws -> HDRFrame)] {
        let sw = SoftwareRenderer()
        var backends: [(String, (RenderScene, RenderSettings) throws -> HDRFrame)] = [
            ("software", { sw.render($0, settings: $1) })
        ]
        #if canImport(MetalKit)
        let classic = try AppleRenderer(backend: .classic)
        backends.append(("classic", { try classic.render($0, settings: $1) }))
        if let direct = try? AppleRenderer(backend: .metal4) {
            backends.append(("metal4", { try direct.render($0, settings: $1) }))
        }
        #endif
        return backends
    }

    private static func assertFramesBitEqual(_ a: HDRFrame, _ b: HDRFrame, _ message: String,
                                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.width, b.width, message, file: file, line: line)
        XCTAssertEqual(a.height, b.height, message, file: file, line: line)
        XCTAssertEqual(a.pixels.count, b.pixels.count, message, file: file, line: line)
        for i in a.pixels.indices {
            if a.pixels[i].x.bitPattern != b.pixels[i].x.bitPattern
                || a.pixels[i].y.bitPattern != b.pixels[i].y.bitPattern
                || a.pixels[i].z.bitPattern != b.pixels[i].z.bitPattern {
                XCTFail("\(message): pixel \(i) differs (\(a.pixels[i]) vs \(b.pixels[i]))", file: file, line: line)
                return
            }
        }
    }

    // MARK: - Permanent regression tests

    @MainActor func testConiferCrownsHaveNoVerticalBrightLines() async throws {
        let backends = try Self.availableBackends()
        let sw = SoftwareRenderer()

        // Fixed North Point camera centered on the far conifers.
        let np = Self.northPointGame()
        let studioAspect: Float = 1876.0 / 1528.0
        let npBase = np.scene(aspect: studioAspect)
        let treeRay = npBase.camera.ray(through: V2(0.27, 0.20), aspect: studioAspect)
        let treeCam = Camera(position: npBase.camera.position,
                             yaw: atan2f(treeRay.x, -treeRay.z),
                             pitch: asinf(treeRay.y), fovY: 0.36)
        let treeFull = np.scene(from: treeCam, aspect: 1000.0 / 600.0)
        let foliageDraws = treeFull.allDraws.filter { $0.material.kind == .foliage }
        let noShadow = Self.filteredScene(treeFull, draws: foliageDraws, noShadows: true)
        let npSettings = try RenderSettings(width: 1000, height: 600)

        let magentaDraws = foliageDraws.map { draw in
            let mat = Material(color: .zero, metallic: 1, emission: V3(10, 0, 10),
                               albedo: draw.material.albedo, kind: .foliage, alphaCutoff: draw.material.alphaCutoff)
            return Draw(mesh: draw.mesh, material: mat, offset: draw.offset, scale: draw.scale, yaw: draw.yaw)
        }
        let maskScene = RenderScene(camera: treeFull.camera, draws: magentaDraws, sunDirection: treeFull.sunDirection,
                                    sunColor: .zero, fogDensity: 0, waterLevel: nil)
        let maskImg = sw.render(maskScene, settings: npSettings).rgba8(settings: npSettings)
        var npMask = [Bool](repeating: false, count: 1000 * 600)
        for i in 0..<(1000 * 600) {
            npMask[i] = maskImg[i * 4] > 180 && maskImg[i * 4 + 2] > 180 && maskImg[i * 4 + 1] < 80
        }

        // Before the fix, edge-on crossed crown cards produced spikes of 91.6 (Software)
        // and 96.3 (Metal 4.1) in the unshadowed foliage pass (up to +135 at x=609, +112 at x=833).
        for (name, render) in backends {
            let bytes = try render(noShadow, npSettings).rgba8(settings: npSettings)
            let ridge = Self.maxVerticalRidge(bytes, width: 1000, height: 600, mask: npMask)
            XCTAssertLessThan(ridge.score, 45.0,
                              "\(name) unshadowed North Point ridge=\(ridge.score) at x=\(ridge.x) run=\(ridge.run)")
            let r609 = Self.maxVerticalRidge(bytes, width: 1000, height: 600, mask: npMask, xRange: 606..<613)
            let r833 = Self.maxVerticalRidge(bytes, width: 1000, height: 600, mask: npMask, xRange: 830..<837)
            XCTAssertLessThan(r609.score, 25.0, "\(name) ridge near x=609: \(r609.score)")
            XCTAssertLessThan(r833.score, 25.0, "\(name) ridge near x=833: \(r833.score)")
        }

        // Isolated far (lod 2) and near (lod 0) conifer at edge-on angles: check the central seam.
        let isoSettings = try RenderSettings(width: 240, height: 360)
        let mMat = Material(color: .zero, metallic: 1, emission: V3(10, 0, 10),
                            albedo: SceneryFoliage.material.albedo, kind: .foliage,
                            alphaCutoff: SceneryFoliage.material.alphaCutoff)
        for (lod, dist, fov) in [(2, Float(160), Float(0.14)), (0, Float(28), Float(0.75))] {
            let cam = Self.lookCamera(from: D3(0, 10, Double(dist)), at: D3(0, 8, 0), fovY: fov)
            for deg in [2, 178, 180, 182] {
                let (leaves, crowns, bark) = Self.singleConifer(lod: lod, angle: Float(deg) * .pi / 180,
                                                                fir: false, height: 18, seed: 101)
                var draws = [Draw](), maskDraws = [Draw]()
                if leaves.indexCount > 0 {
                    draws.append(Draw(mesh: leaves, material: SceneryFoliage.material, offset: V3(0, -10, -dist)))
                    maskDraws.append(Draw(mesh: leaves, material: mMat, offset: V3(0, -10, -dist)))
                }
                if crowns.indexCount > 0 {
                    draws.append(Draw(mesh: crowns, material: SceneryFoliage.crown, offset: V3(0, -10, -dist)))
                    maskDraws.append(Draw(mesh: crowns, material: mMat, offset: V3(0, -10, -dist)))
                }
                if bark.indexCount > 0 {
                    draws.append(Draw(mesh: bark, material: ScenerySurfaces.bark, offset: V3(0, -10, -dist)))
                }
                let scene = RenderScene(camera: cam, draws: draws, sunDirection: npBase.sunDirection,
                                        sunColor: npBase.sunColor, fogDensity: 0)
                let mBytes = sw.render(RenderScene(camera: cam, draws: maskDraws, sunColor: .zero, fogDensity: 0),
                                       settings: isoSettings).rgba8(settings: isoSettings)
                var mask = [Bool](repeating: false, count: 240 * 360)
                for i in 0..<(240 * 360) {
                    mask[i] = mBytes[i * 4] > 180 && mBytes[i * 4 + 2] > 180 && mBytes[i * 4 + 1] < 80
                }
                for (name, render) in backends {
                    let bytes = try render(scene, isoSettings).rgba8(settings: isoSettings)
                    let center = Self.maxVerticalRidge(bytes, width: 240, height: 360, mask: mask, xRange: 117..<124)
                    XCTAssertEqual(center.score, 0, "\(name) lod=\(lod) deg=\(deg) center seam ridge=\(center.score)")
                }
            }
        }
    }

    @MainActor func testSoftwareLakeWaterMatchesMetalAndIsDeterministic() async throws {
        let sw = SoftwareRenderer()
        let root = Self.repoRoot()
        let settings = try RenderSettings(width: 320, height: 180)

        // Determinism on a rippled lake with reflection and a non-spectral ocean.
        let small = try RenderSettings(width: 97, height: 63)
        let verts = [V2(-20, -0.1), V2(20, -0.1), V2(20, -25), V2(-20, -25)].map { p in
            Vertex(position: V3(p.x, -1, p.y), normal: V3(0, 3, 0), uv: p / 12)
        }
        let waterDraw = Draw(mesh: Mesh(vertices: verts, indices: [0, 1, 2, 2, 3, 0]),
                             material: Material(roughness: 0.12, kind: .water), offset: .zero)
        let cam = Camera(position: D3(0, 1.5, 0), pitch: -0.3)
        let lakeScene = RenderScene(camera: cam, draws: [waterDraw],
                                    sunDirection: normalized(V3(-0.6, 0.45, -0.66)),
                                    sunColor: V3(5.8, 4.4, 3.0), fogDensity: 0.001, time: 1.25, waterLevel: 0)
        Self.assertFramesBitEqual(sw.render(lakeScene, settings: small), sw.render(lakeScene, settings: small),
                                  "Software lake determinism")
        var oceanScene = lakeScene
        oceanScene.ocean = Ocean(height: 0.4, foam: 0.6, reflections: true, windSpeed: 0)
        let oa = sw.render(oceanScene, settings: small)
        let ob = sw.render(oceanScene, settings: small)
        Self.assertFramesBitEqual(oa, ob, "Software non-spectral ocean determinism")
        XCTAssertGreaterThan(oa.pixels[small.renderHeight * 3 / 4 * small.renderWidth + 48].z, 0.05)

        #if canImport(MetalKit)
        let backends = try Self.availableBackends().filter { $0.0 != "software" }
        for (name, fullLimit, offLimit, lowLimit, waterOnlyLimit) in [
            ("harbor", 4.0, 0.04, 4.0, 3.0),
            ("lightkeeper", 5.0, 0.05, 5.2, 3.0),
        ] {
            let game = Game(terrain: false)
            try game.openScene(at: root.appendingPathComponent("Examples/\(name).scene.json"))
            let scene = game.scene(aspect: settings.renderAspect)
            let swBytes = sw.render(scene, settings: settings).rgba8(settings: settings)
            let waterDraws = scene.allDraws.filter { $0.material.kind == .water }
            var waterOnly = RenderScene(camera: scene.camera, draws: waterDraws, sunDirection: scene.sunDirection,
                                        sunColor: scene.sunColor, fogDensity: scene.fogDensity, time: scene.time,
                                        waterLevel: scene.waterLevel, cloudOffset: scene.cloudOffset)
            waterOnly.imageLighting = scene.imageLighting
            waterOnly.effects = SceneEffects(occlusion: 0, vignette: 0, saturation: 1, bloom: false)
            let swWater = sw.render(waterOnly, settings: settings).rgba8(settings: settings)
            for (bname, render) in backends {
                let ref = try render(scene, settings).rgba8(settings: settings)
                let full = Self.compare(swBytes, ref, width: 320)
                let low = Self.compare(swBytes, ref, width: 320, rowRange: 120..<180)
                let wo = Self.compare(swWater, try render(waterOnly, settings).rgba8(settings: settings),
                                      width: 320, rowRange: 120..<180)
                XCTAssertLessThanOrEqual(full.meanMax, fullLimit, "\(name) vs \(bname) full meanMax=\(full.meanMax)")
                XCTAssertLessThanOrEqual(full.off24, offLimit, "\(name) vs \(bname) full off24=\(full.off24)")
                XCTAssertLessThanOrEqual(low.meanMax, lowLimit, "\(name) vs \(bname) low3 meanMax=\(low.meanMax)")
                XCTAssertLessThanOrEqual(wo.meanMax, waterOnlyLimit, "\(name) vs \(bname) water-only=\(wo.meanMax)")
            }
        }
        #endif
    }

    @MainActor func testSoftwareBloomMatchesMetalAndEdgeCases() async throws {
        let sw = SoftwareRenderer()
        let black = try Texture2D(width: 2, height: 1, pixels: [.zero, .zero])
        let probe = ImageLighting(probe: EnvironmentProbe(panorama: black), sky: SkyLight(map: "black"))
        let pts = [V3(-0.2, -0.2, -2), V3(0.2, -0.2, -2), V3(0.2, 0.2, -2), V3(-0.2, 0.2, -2)]
        let quadMesh = Mesh(vertices: pts.map { Vertex(position: $0, normal: V3(0, 0, 1), uv: .zero) },
                            indices: [0, 1, 2, 0, 2, 3])
        func squareScene(emission: V3, bloom: Bool) -> RenderScene {
            var mat = Material(color: .zero, metallic: 1, emission: emission)
            mat.emissionLight = false
            var s = RenderScene(camera: Camera(fovY: 0.9),
                                draws: [Draw(mesh: quadMesh, material: mat, offset: .zero)],
                                sunColor: .zero, fogDensity: 0)
            s.imageLighting = probe
            s.effects = SceneEffects(occlusion: 0, vignette: 0, saturation: 1, bloom: bloom)
            return s
        }

        let s128 = try RenderSettings(width: 128, height: 128)
        let off = sw.render(squareScene(emission: V3(12, 6, 2), bloom: false), settings: s128)
        let on = sw.render(squareScene(emission: V3(12, 6, 2), bloom: true), settings: s128)
        XCTAssertEqual(off.pixels[64 * 128 + 90], .zero)
        let p80 = on.pixels[64 * 128 + 80], p90 = on.pixels[64 * 128 + 90]
        let p100 = on.pixels[64 * 128 + 100], p115 = on.pixels[64 * 128 + 115]
        XCTAssertGreaterThan(p90.x, p90.y)
        XCTAssertGreaterThan(p90.y, p90.z)
        XCTAssertGreaterThan(p80.x, p90.x)
        XCTAssertGreaterThan(p90.x, p100.x)
        XCTAssertGreaterThan(p100.x, p115.x)
        XCTAssertGreaterThan(p115.x, 0)

        // Sub-threshold emitters (peak <= 1) produce no bloom halo.
        let dim = sw.render(squareScene(emission: V3(0.8, 0.5, 0.3), bloom: true), settings: s128)
        XCTAssertEqual(dim.pixels[64 * 128 + 90], .zero)

        // Extreme values stay finite and clamped to IEEE-754 half-float maximum.
        let huge = sw.render(squareScene(emission: V3(100_000, 100_000, 100_000), bloom: true), settings: s128)
        for px in huge.pixels {
            XCTAssertTrue(px.x.isFinite && px.y.isFinite && px.z.isFinite)
            XCTAssertLessThanOrEqual(px.max(), 65504)
            XCTAssertGreaterThanOrEqual(px.min(), 0)
        }

        // Odd and degenerate sizes are deterministic and finite.
        for (w, h) in [(1, 1), (3, 5), (127, 73)] {
            let rs = try RenderSettings(width: w, height: h)
            let a = sw.render(squareScene(emission: V3(12, 6, 2), bloom: true), settings: rs)
            let b = sw.render(squareScene(emission: V3(12, 6, 2), bloom: true), settings: rs)
            Self.assertFramesBitEqual(a, b, "bloom determinism \(w)x\(h)")
            XCTAssertTrue(a.pixels.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.min() >= 0 })
        }

        #if canImport(MetalKit)
        let backends = try Self.availableBackends().filter { $0.0 != "software" }
        let sOdd = try RenderSettings(width: 127, height: 73)
        let onOdd = sw.render(squareScene(emission: V3(12, 6, 2), bloom: true), settings: sOdd)
        for (name, render) in backends {
            let ref = try render(squareScene(emission: V3(12, 6, 2), bloom: true), s128)
            for (x, y) in [(64, 64), (80, 64), (90, 64), (100, 64), (115, 64), (10, 10)] {
                let diff = length(on.pixels[y * 128 + x] - ref.pixels[y * 128 + x])
                XCTAssertLessThan(diff, 0.02, "128x128 bloom vs \(name) at (\(x),\(y)) diff=\(diff)")
            }
            let refOdd = try render(squareScene(emission: V3(12, 6, 2), bloom: true), sOdd)
            for (x, y) in [(63, 36), (76, 36), (85, 36), (100, 36)] {
                let diff = length(onOdd.pixels[y * 127 + x] - refOdd.pixels[y * 127 + x])
                XCTAssertLessThan(diff, 0.02, "127x73 bloom vs \(name) at (\(x),\(y)) diff=\(diff)")
            }
        }
        // Remaining example scenes parity guard.
        let root = Self.repoRoot()
        let exSettings = try RenderSettings(width: 320, height: 180)
        for (name, fullLimit, offLimit) in [("foundry", 5.2, 0.045), ("stormwatch", 6.5, 0.06)] {
            let game = Game(terrain: false)
            try game.openScene(at: root.appendingPathComponent("Examples/\(name).scene.json"))
            let scene = game.scene(aspect: exSettings.renderAspect)
            let swBytes = sw.render(scene, settings: exSettings).rgba8(settings: exSettings)
            for (bname, render) in backends {
                let d = Self.compare(swBytes, try render(scene, exSettings).rgba8(settings: exSettings), width: 320)
                XCTAssertLessThanOrEqual(d.meanMax, fullLimit, "\(name) vs \(bname) meanMax=\(d.meanMax)")
                XCTAssertLessThanOrEqual(d.off24, offLimit, "\(name) vs \(bname) off24=\(d.off24)")
            }
        }
        #endif
    }

    @MainActor func testDiagnosticCaptureAll() async throws {
        guard let dir = ProcessInfo.processInfo.environment["MERIDIAN_RTWB_OUT"] else {
            throw XCTSkip("Set MERIDIAN_RTWB_OUT to run diagnostic capture")
        }
        let sw = SoftwareRenderer()
        var backends: [(String, (RenderScene, RenderSettings) throws -> HDRFrame)] = [
            ("software", { sw.render($0, settings: $1) })
        ]
        #if canImport(MetalKit)
        let classic = try AppleRenderer(backend: .classic)
        backends.append(("classic", { try classic.render($0, settings: $1) }))
        if let direct = try? AppleRenderer(backend: .metal4) {
            backends.append(("metal4", { try direct.render($0, settings: $1) }))
        }
        #endif

        // 1. North Point trees isolation
        let np = Self.northPointGame()
        let studioAspect: Float = 1876.0 / 1528.0
        let npBase = np.scene(aspect: studioAspect)
        let treeRay = npBase.camera.ray(through: V2(0.27, 0.20), aspect: studioAspect)
        let treeCam = Camera(position: npBase.camera.position,
                             yaw: atan2f(treeRay.x, -treeRay.z),
                             pitch: asinf(treeRay.y), fovY: 0.36)
        let treeFull = np.scene(from: treeCam, aspect: 1000.0 / 600.0)
        let foliageDraws = treeFull.allDraws.filter { $0.material.kind == .foliage }
        let barkDraws = treeFull.allDraws.filter { $0.material.albedo === ScenerySurfaces.bark.albedo }
        print("NP_DRAWS total=\(treeFull.allDraws.count) foliage=\(foliageDraws.count) bark=\(barkDraws.count)")

        let npSettings = try RenderSettings(width: 1000, height: 600)
        let npVariants: [(String, RenderScene)] = [
            ("full", treeFull),
            ("trees", Self.filteredScene(treeFull, draws: foliageDraws + barkDraws)),
            ("foliage", Self.filteredScene(treeFull, draws: foliageDraws)),
            ("trunks", Self.filteredScene(treeFull, draws: barkDraws)),
            ("foliage-noshadow", Self.filteredScene(treeFull, draws: foliageDraws, noShadows: true)),
            ("foliage-nofog", Self.filteredScene(treeFull, draws: foliageDraws, noFog: true)),
        ]
        // Compute foliage mask using pure-black vs magenta background on Software.
        let magentaDraws = foliageDraws.map { draw in
            let mat = Material(color: .zero, metallic: 1, emission: V3(10, 0, 10),
                               albedo: draw.material.albedo, kind: .foliage, alphaCutoff: draw.material.alphaCutoff)
            return Draw(mesh: draw.mesh, material: mat, offset: draw.offset, scale: draw.scale, yaw: draw.yaw)
        }
        let maskScene = RenderScene(camera: treeFull.camera, draws: magentaDraws, sunDirection: treeFull.sunDirection,
                                    sunColor: V3.zero, fogDensity: 0, waterLevel: nil)
        let maskImg = sw.render(maskScene, settings: npSettings).rgba8(settings: npSettings)
        var npMask = [Bool](repeating: false, count: 1000 * 600)
        for i in 0..<(1000 * 600) {
            npMask[i] = maskImg[i * 4] > 180 && maskImg[i * 4 + 2] > 180 && maskImg[i * 4 + 1] < 80
        }

        for (tag, scene) in npVariants {
            for (bname, render) in backends {
                if tag != "full" && tag != "foliage" && bname == "classic" { continue }
                let frame = try render(scene, npSettings)
                let bytes = frame.rgba8(settings: npSettings)
                try Self.save(frame, settings: npSettings, dir: dir, name: "np-\(tag)-\(bname).png")
                if tag == "foliage" || tag == "full" || tag == "foliage-noshadow" || tag == "foliage-nofog" {
                    let ridge = Self.maxVerticalRidge(bytes, width: 1000, height: 600, mask: npMask)
                    print(String(format: "NP_RIDGE %@ %@ score=%.2f x=%d run=%d y=%d..<%d",
                                 tag, bname, ridge.score, ridge.x, ridge.run, ridge.yRange.lowerBound, ridge.yRange.upperBound))
                }
            }
        }

        // Single conifer at near (lod 0, 28m) and far (lod 2, 160m) across angles.
        let isoSettings = try RenderSettings(width: 240, height: 360)
        for (lod, dist, fov) in [(2, Float(160), Float(0.14)), (0, Float(28), Float(0.75))] {
            let eye = D3(0, 10, Double(dist))
            let cam = Self.lookCamera(from: eye, at: D3(0, 8, 0), fovY: fov)
            for deg in [0, 2, 178, 180, 182] {
                let rad = Float(deg) * .pi / 180
                let (leaves, crowns, bark) = Self.singleConifer(lod: lod, angle: rad, fir: false, height: 18, seed: 101)
                var draws = [Draw]()
                var maskDraws = [Draw]()
                let mMat = Material(color: .zero, metallic: 1, emission: V3(10, 0, 10),
                                    albedo: SceneryFoliage.material.albedo, kind: .foliage,
                                    alphaCutoff: SceneryFoliage.material.alphaCutoff)
                if leaves.indexCount > 0 {
                    draws.append(Draw(mesh: leaves, material: SceneryFoliage.material, offset: V3(0, -10, -dist)))
                    maskDraws.append(Draw(mesh: leaves, material: mMat, offset: V3(0, -10, -dist)))
                }
                if crowns.indexCount > 0 {
                    draws.append(Draw(mesh: crowns, material: SceneryFoliage.crown, offset: V3(0, -10, -dist)))
                    maskDraws.append(Draw(mesh: crowns, material: mMat, offset: V3(0, -10, -dist)))
                }
                if bark.indexCount > 0 {
                    draws.append(Draw(mesh: bark, material: ScenerySurfaces.bark, offset: V3(0, -10, -dist)))
                }
                let scene = RenderScene(camera: cam, draws: draws, sunDirection: npBase.sunDirection,
                                        sunColor: npBase.sunColor, fogDensity: 0)
                let mScene = RenderScene(camera: cam, draws: maskDraws,
                                         sunColor: V3.zero, fogDensity: 0)
                let mBytes = sw.render(mScene, settings: isoSettings).rgba8(settings: isoSettings)
                var mask = [Bool](repeating: false, count: 240 * 360)
                for i in 0..<(240 * 360) {
                    mask[i] = mBytes[i * 4] > 180 && mBytes[i * 4 + 2] > 180 && mBytes[i * 4 + 1] < 80
                }
                for (bname, render) in backends {
                    let frame = try render(scene, isoSettings)
                    let bytes = frame.rgba8(settings: isoSettings)
                    try Self.save(frame, settings: isoSettings, dir: dir, name: "iso-lod\(lod)-deg\(deg)-\(bname).png")
                    let ridge = Self.maxVerticalRidge(bytes, width: 240, height: 360, mask: mask)
                    print(String(format: "ISO_RIDGE lod=%d deg=%d %@ score=%.2f x=%d run=%d",
                                 lod, deg, bname, ridge.score, ridge.x, ridge.run))
                }
            }
        }

        // 2. Example scenes parity (320x180) + lower-third water band + timing (320x180 & 1920x1080)
        let root = Self.repoRoot()
        let exSettings = try RenderSettings(width: 320, height: 180)
        let hdSettings = try RenderSettings(width: 1920, height: 1080)
        let skipHD = ProcessInfo.processInfo.environment["MERIDIAN_SKIP_HD"] == "1"
        for name in ["foundry", "harbor", "lightkeeper", "stormwatch"] {
            let game = Game(terrain: false)
            try game.openScene(at: root.appendingPathComponent("Examples/\(name).scene.json"))
            let scene = game.scene(aspect: exSettings.renderAspect)
            var bytes: [String: [UInt8]] = [:]
            for (bname, render) in backends {
                let frame = try render(scene, exSettings)
                bytes[bname] = frame.rgba8(settings: exSettings)
                try Self.save(frame, settings: exSettings, dir: dir, name: "ex-\(name)-\(bname).png")
            }
            if let ref = bytes["software"] {
                for (bname, img) in bytes where bname != "software" {
                    let full = Self.compare(ref, img, width: 320)
                    let low = Self.compare(ref, img, width: 320, rowRange: 120..<180)
                    print(String(format: "PARITY %@ sw vs %@ full=(meanMax=%.3f meanChan=%.3f off24=%.3f%%) low3=(meanMax=%.3f meanChan=%.3f off24=%.3f%%)",
                                 name, bname, full.meanMax, full.meanChan, full.off24 * 100,
                                 low.meanMax, low.meanChan, low.off24 * 100))
                }
            }

            // Timing 320x180
            let clock = ContinuousClock()
            for _ in 0..<2 { _ = sw.render(scene, settings: exSettings) }
            var sdTimes = [Double]()
            for _ in 0..<7 {
                let d = clock.measure { _ = sw.render(scene, settings: exSettings) }
                sdTimes.append(Double(d.components.seconds) * 1e3 + Double(d.components.attoseconds) * 1e-15)
            }
            sdTimes.sort()
            var hdStr = "skipped"
            if !skipHD {
                let hdScene = game.scene(aspect: hdSettings.renderAspect)
                _ = sw.render(hdScene, settings: hdSettings)
                var hdTimes = [Double]()
                for _ in 0..<3 {
                    let d = clock.measure { _ = sw.render(hdScene, settings: hdSettings) }
                    hdTimes.append(Double(d.components.seconds) * 1e3 + Double(d.components.attoseconds) * 1e-15)
                }
                hdTimes.sort()
                hdStr = String(format: "%.2f", hdTimes[1])
            }
            print(String(format: "SW_TIME %@ 320x180=%.3fms 1920x1080=%@ms", name, sdTimes[3], hdStr))
        }

        // 3. Small and wide floor scene parity (matches RenderParityAndCostTests.checkScene)
        let floorSettings = try RenderSettings(width: 200, height: 200)
        for wide in [false, true] {
            let eye = D3(2.2, 1.6, 2.6)
            let cam = Self.lookCamera(from: eye, at: D3(0, 0.4, 0), fovY: 0.56, near: 0.01, far: 50)
            let rel = -V3(eye)
            let grey = Material(color: V3(repeating: 0.55), roughness: 0.8)
            let floor = Draw(mesh: .cube(), material: grey, offset: rel + V3(0, -0.1, 0),
                             scale: wide ? V3(400, 0.2, 400) : V3(6, 0.2, 6))
            let box = Draw(mesh: .cube(), material: grey, offset: rel + V3(0, 0.5, 0), scale: V3(repeating: 1))
            let post = Draw(mesh: .cube(), material: grey, offset: rel + V3(1.1, 0.6, -0.4), scale: V3(0.08, 1.2, 0.08))
            let fScene = RenderScene(camera: cam, draws: [floor, box, post],
                                     sunDirection: normalized(V3(-0.5, 0.72, 0.87)),
                                     sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0)
            let swBytes = sw.render(fScene, settings: floorSettings).rgba8(settings: floorSettings)
            for (bname, render) in backends where bname != "software" {
                let d = Self.compare(swBytes, try render(fScene, floorSettings).rgba8(settings: floorSettings), width: 200)
                print(String(format: "FLOOR wide=%@ sw vs %@ meanMax=%.3f meanChan=%.3f off24=%.3f%%",
                             wide ? "true" : "false", bname, d.meanMax, d.meanChan, d.off24 * 100))
            }
        }
    }
}
