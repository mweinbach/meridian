import Foundation
import XCTest
@testable import Meridian

final class SoftwareRainShadowsTests: XCTestCase {
    private static func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func compare(
        _ a: [UInt8], _ b: [UInt8], width: Int, rowRange: Range<Int>? = nil, colRange: Range<Int>? = nil
    ) -> (meanChan: Double, meanMax: Double, maxDiff: Int, off24: Double) {
        let height = a.count / (width * 4)
        let rows = rowRange ?? (0..<height)
        let cols = colRange ?? (0..<width)
        var sumChan = 0, sumMax = 0, worst = 0, off = 0, count = 0
        for y in rows {
            for x in cols {
                let i = (y * width + x) * 4
                let dr = abs(Int(a[i]) - Int(b[i]))
                let dg = abs(Int(a[i + 1]) - Int(b[i + 1]))
                let db = abs(Int(a[i + 2]) - Int(b[i + 2]))
                let m = max(dr, dg, db)
                sumChan += dr + dg + db
                sumMax += m
                if m > worst { worst = m }
                if m > 24 { off += 1 }
                count += 1
            }
        }
        guard count > 0 else { return (0, 0, 0, 0) }
        return (Double(sumChan) / Double(count * 3), Double(sumMax) / Double(count), worst, Double(off) / Double(count))
    }

    private static func digestBytes(_ bytes: [UInt8]) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in bytes {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return hash
    }

    private static func save(_ frame: HDRFrame, settings: RenderSettings, dir: String, name: String) throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try frame.png(settings: settings).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1e3 + Double(duration.components.attoseconds) * 1e-15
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

    func testWaterFilmPuddlesAndBeadsAndEdgeCases() {
        let camera = Camera(position: D3(12.3, 2, -7.8), pitch: -0.4)
        let wetScene = RenderScene(camera: camera, draws: [], sunDirection: normalized(V3(-0.6, 0.5, 0.6)),
                                   sunColor: V3(3, 2.8, 2.6), time: 1.37,
                                   weather: Weather(rain: 0.72, wetness: 0.92))
        let calmWetScene = RenderScene(camera: camera, draws: [], sunDirection: wetScene.sunDirection,
                                       sunColor: wetScene.sunColor, time: 1.37,
                                       weather: Weather(rain: 0, wetness: 0.92))
        let wetLight = SoftwareLighting(wetScene, extent: V2(1, 1), shadows: nil, reflection: nil)
        let calmLight = SoftwareLighting(calmWetScene, extent: V2(1, 1), shadows: nil, reflection: nil)
        let identity: (V3, V3) -> V3 = { n, m in normalized(V3(m.x, m.z, m.y) + n * 0) }
        let fineDXZ: () -> (dx: V2, dy: V2) = { (V2(0.002, 0), V2(0, 0.002)) }
        let coarseDXZ: () -> (dx: V2, dy: V2) = { (V2(0.1, 0), V2(0, 0.1)) }
        let bumped = normalized(V3(0.35, 0.9, -0.25))

        // Dry and threshold (wet <= 0.001) must leave normal and roughness unchanged.
        for wet: Float in [0, 0.001] {
            var s = SoftwareSurface(Material(roughness: 0.8), V3(0, 1, 0), SoftwareUV(uv: .zero, dx: .zero, dy: .zero))
            s.normal = bumped
            s.applyWaterFilm(wetLight, kind: .terrain, wetness: wet, at: V3(1, -2, -3),
                             uv: SoftwareUV(uv: .zero, dx: .zero, dy: .zero), dXZ: fineDXZ, mappedNormal: identity)
            XCTAssertEqual(s.normal, bumped)
            XCTAssertEqual(s.roughness, 0.8)
        }

        // Upward-facing standard and terrain develop puddles where pool + wet*0.31 > 0.63;
        // slopes with n.y <= 0.78 and unsupported kinds stay untouched.
        for kind in [SurfaceKind.standard, .terrain] {
            var puddles = 0, drySpots = 0, rippled = 0
            for iy in -20..<20 {
                for ix in -20..<20 {
                    let pos = V3(Float(ix) * 0.17, -2, Float(iy) * 0.17)
                    let uv = SoftwareUV(uv: .zero, dx: .zero, dy: .zero)
                    var s = SoftwareSurface(Material(roughness: 0.8, kind: kind), V3(0, 1, 0), uv)
                    s.normal = bumped
                    s.applyWaterFilm(wetLight, kind: kind, wetness: 0.92, at: pos, uv: uv, dXZ: fineDXZ, mappedNormal: identity)
                    if s.roughness < 0.8 {
                        puddles += 1
                        XCTAssertGreaterThan(s.normal.y, bumped.y, "puddle should flatten bumpy normal toward +Y")
                        XCTAssertGreaterThanOrEqual(s.roughness, 0.069 - 1e-5)
                        // Check calm rain=0 and coarse-footprint ripple suppression at the same point.
                        var calm = SoftwareSurface(Material(roughness: 0.8, kind: kind), V3(0, 1, 0), uv)
                        calm.normal = bumped
                        calm.applyWaterFilm(calmLight, kind: kind, wetness: 0.92, at: pos, uv: uv, dXZ: fineDXZ, mappedNormal: identity)
                        var coarse = SoftwareSurface(Material(roughness: 0.8, kind: kind), V3(0, 1, 0), uv)
                        coarse.normal = bumped
                        coarse.applyWaterFilm(wetLight, kind: kind, wetness: 0.92, at: pos, uv: uv, dXZ: coarseDXZ, mappedNormal: identity)
                        XCTAssertEqual(coarse.normal, calm.normal, "coarse footprint must fade ripples to match rain=0")
                        if length(s.normal - calm.normal) > 1e-4 { rippled += 1 }
                    } else {
                        drySpots += 1
                        XCTAssertLessThan(length(s.normal - bumped), 1e-6)
                    }
                }
            }
            XCTAssertGreaterThan(puddles, 200, "\(kind) expected puddles across sample grid")
            XCTAssertGreaterThan(drySpots, 100, "\(kind) expected non-puddle patches across sample grid")
            XCTAssertGreaterThan(rippled, 10, "\(kind) expected rain ripple tilt inside puddles")
        }

        // Steep slopes and non-puddle kinds stay unchanged even over a puddle.
        for slopeY: Float in [0, 0.5, 0.78] {
            let g = normalized(V3(sqrtf(max(0, 1 - slopeY * slopeY)), slopeY, 0))
            var s = SoftwareSurface(Material(roughness: 0.8, kind: .terrain), g, SoftwareUV(uv: .zero, dx: .zero, dy: .zero))
            s.normal = bumped
            for i in 0..<20 {
                s.applyWaterFilm(wetLight, kind: .terrain, wetness: 1, at: V3(Float(i) * 0.3, 0, Float(i) * 0.2),
                                 uv: SoftwareUV(uv: .zero, dx: .zero, dy: .zero), dXZ: fineDXZ, mappedNormal: identity)
            }
            XCTAssertEqual(s.roughness, 0.8)
            XCTAssertEqual(s.normal, bumped)
        }
        for kind in [SurfaceKind.foliage, .hair, .glass] {
            var s = SoftwareSurface(Material(roughness: 0.8, kind: kind), V3(0, 1, 0), SoftwareUV(uv: .zero, dx: .zero, dy: .zero))
            s.normal = bumped
            for i in 0..<20 {
                s.applyWaterFilm(wetLight, kind: kind, wetness: 1, at: V3(Float(i) * 0.3, 0, Float(i) * 0.2),
                                 uv: SoftwareUV(uv: .zero, dx: .zero, dy: .zero), dXZ: fineDXZ, mappedNormal: identity)
            }
            XCTAssertEqual(s.roughness, 0.8)
        }

        // Skin and fabric droplets: localized sheen, fade out at coarse UV footprint,
        // and remain finite with zero derivatives or extreme UVs.
        for (kind, targetRough) in [(SurfaceKind.skin, Float(0.217)), (.fabric, Float(0.165))] {
            var hits = 0
            for iy in 0..<120 {
                for ix in 0..<120 {
                    let uv = SoftwareUV(uv: V2(Float(ix) * 0.0011, Float(iy) * 0.0011), dx: V2(0.0002, 0), dy: V2(0, 0.0002))
                    var s = SoftwareSurface(Material(roughness: 0.9, kind: kind), V3(0, 1, 0), uv)
                    s.applyWaterFilm(wetLight, kind: kind, wetness: 1, at: .zero, uv: uv, dXZ: fineDXZ, mappedNormal: identity)
                    if s.roughness < 0.89 {
                        hits += 1
                        XCTAssertGreaterThanOrEqual(s.roughness, targetRough - 1e-5)
                        XCTAssertTrue(s.normal.x.isFinite && s.normal.y.isFinite && s.normal.z.isFinite)
                    }
                    var coarse = SoftwareSurface(Material(roughness: 0.9, kind: kind), V3(0, 1, 0),
                                                 SoftwareUV(uv: uv.uv, dx: V2(0.05, 0), dy: V2(0, 0.05)))
                    coarse.applyWaterFilm(wetLight, kind: kind, wetness: 1, at: .zero,
                                          uv: SoftwareUV(uv: uv.uv, dx: V2(0.05, 0), dy: V2(0, 0.05)),
                                          dXZ: fineDXZ, mappedNormal: identity)
                    XCTAssertEqual(coarse.roughness, 0.9)
                }
            }
            XCTAssertGreaterThan(hits, 5, "\(kind) expected localized water beads")
            for extreme in [V2.zero, V2(1e9, -1e9), V2(Float.nan, 0)] {
                var s = SoftwareSurface(Material(roughness: 0.8, kind: kind), V3(0, 1, 0),
                                        SoftwareUV(uv: extreme, dx: .zero, dy: .zero))
                s.applyWaterFilm(wetLight, kind: kind, wetness: 1, at: .zero,
                                 uv: SoftwareUV(uv: extreme, dx: .zero, dy: .zero),
                                 dXZ: { (.zero, .zero) }, mappedNormal: identity)
                XCTAssertTrue(s.roughness.isFinite && s.normal.x.isFinite && s.normal.y.isFinite && s.normal.z.isFinite)
            }
        }
    }

    @MainActor func testSoftwareShadowsResolutionCutoutAndEdgeCases() async throws {
        let sun = normalized(V3(-0.4, 0.8, 0.45))
        let floor = Draw(mesh: .cube(), material: Material(color: V3(repeating: 0.6), roughness: 0.8),
                         offset: V3(0, -1, -5), scale: V3(400, 0.2, 400))
        let openScene = RenderScene(camera: Camera(position: D3(0, 4, 0), pitch: -0.25, far: 500),
                                    draws: [floor], sunDirection: sun)
        let autoShadows = try XCTUnwrap(SoftwareShadows(openScene, width: 64, height: 64))
        XCTAssertEqual(autoShadows.debugDescription, "SoftwareShadows(close: 2048, distant: 1024)")

        var explicitScene = openScene
        explicitScene.shadowRadius = 12
        explicitScene.effects = SceneEffects(farShadowRadius: 80)
        let explicitShadows = try XCTUnwrap(SoftwareShadows(explicitScene, width: 64, height: 64))
        XCTAssertEqual(explicitShadows.debugDescription, "SoftwareShadows(close: 2048, distant: 2048)")

        // Empty-index, behind-cascade, and NaN casters do not crash and leave visibility at 1.
        let emptyMesh = Mesh(vertices: [], indices: [])
        let nanMesh = Mesh(vertices: [Vertex(position: V3(.nan, 0, 0), normal: V3(0, 1, 0), uv: .zero),
                                      Vertex(position: V3(1, 0, 0), normal: V3(0, 1, 0), uv: .zero),
                                      Vertex(position: V3(0, 0, 1), normal: V3(0, 1, 0), uv: .zero)],
                           indices: [0, 1, 2])
        let behind = Draw(mesh: .cube(), material: Material(), offset: -sun * 10_000, scale: V3(repeating: 2))
        var edgeScene = RenderScene(camera: Camera(position: D3(0, 2, 0)),
                                    draws: [Draw(mesh: emptyMesh, material: Material(), offset: .zero),
                                            Draw(mesh: nanMesh, material: Material(), offset: .zero),
                                            behind],
                                    sunDirection: sun)
        edgeScene.shadowRadius = 5
        let edgeShadows = try XCTUnwrap(SoftwareShadows(edgeScene, width: 64, height: 64))
        XCTAssertEqual(edgeShadows.visibility(.zero, normal: V3(0, 1, 0)), 1)

        // Alpha-cutout textures across linear, rgba8, and gray16 storage match Metal and repeat bit-for-bit.
        let linearTex = try Texture2D(width: 4, height: 4, pixels: (0..<16).map { i in
            let x = i % 4, y = i / 4
            let a: Float = (x == 1 || x == 2) && (y == 1 || y == 2) ? 1 : 0
            return V4(0.4, 0.7, 0.3, a)
        })
        let rgba8Bytes: [SIMD4<UInt8>] = (0..<16).map { i in
            let x = i % 4, y = i / 4
            return SIMD4(100, 180, 80, (x == 1 || x == 2) && (y == 1 || y == 2) ? 255 : 0)
        }
        let rgba8Tex = Texture2D(base: Texture2D.Level(validatedWidth: 4, height: 4, storage: .rgba8(rgba8Bytes, sRGB: true)))
        let grayTex = Texture2D(base: Texture2D.Level(validatedWidth: 2, height: 2, storage: .gray16([30000, 30000, 30000, 30000])))

        let sw = SoftwareRenderer()
        let settings = try RenderSettings(width: 120, height: 120)
        let cardVerts = [V3(-1, 1.5, -3), V3(1, 1.5, -3), V3(1, 1.5, -5), V3(-1, 1.5, -5)]
        let cardUVs = [V2(0, 0), V2(2, 0), V2(2, 2), V2(0, 2)]
        let cardMesh = Mesh(vertices: zip(cardVerts, cardUVs).map { Vertex(position: $0, normal: V3(0, 1, 0), uv: $1) },
                            indices: [0, 1, 2, 0, 2, 3])
        let recv = Draw(mesh: .cube(), material: Material(color: V3(repeating: 0.7), roughness: 0.9),
                        offset: V3(0, -1, -4), scale: V3(12, 0.2, 12))
        let cam = Camera(position: D3(0, 3.5, 0), pitch: -0.75)

        func cutoutFrame(_ tex: Texture2D) -> HDRFrame {
            var mat = Material(albedo: tex, kind: .foliage, alphaCutoff: 0.5)
            mat.roughness = 0.8
            let scene = RenderScene(camera: cam, draws: [recv, Draw(mesh: cardMesh, material: mat, offset: .zero)],
                                    sunDirection: normalized(V3(0, 1, 0.05)), sunColor: V3(repeating: 4), fogDensity: 0)
            return sw.render(scene, settings: settings)
        }
        let linA = cutoutFrame(linearTex)
        let linB = cutoutFrame(linearTex)
        Self.assertFramesBitEqual(linA, linB, "linear cutout shadow determinism")
        let byteA = cutoutFrame(rgba8Tex)
        Self.assertFramesBitEqual(byteA, cutoutFrame(rgba8Tex), "rgba8 cutout shadow determinism")
        // Verify gray16 treats alpha as opaque (blocks a corner of the tile where linearTex is alpha=0).
        let grayMat = Material(albedo: grayTex, kind: .foliage, alphaCutoff: 0.5)
        let linMat = Material(albedo: linearTex, kind: .foliage, alphaCutoff: 0.5)
        let grayShadows = try XCTUnwrap(SoftwareShadows(
            RenderScene(camera: cam, draws: [recv, Draw(mesh: cardMesh, material: grayMat, offset: .zero)],
                        sunDirection: V3(0, 1, 0), sunColor: V3(repeating: 4)),
            width: 120, height: 120))
        let linShadows = try XCTUnwrap(SoftwareShadows(
            RenderScene(camera: cam, draws: [recv, Draw(mesh: cardMesh, material: linMat, offset: .zero)],
                        sunDirection: V3(0, 1, 0), sunColor: V3(repeating: 4)),
            width: 120, height: 120))
        let holePoint = V3(-0.9, -0.9, -3.1)
        let solidPoint = V3(-0.5, -0.9, -3.5)
        XCTAssertLessThan(grayShadows.visibility(holePoint, normal: V3(0, 1, 0)), 0.1)
        XCTAssertGreaterThan(linShadows.visibility(holePoint, normal: V3(0, 1, 0)), 0.9)
        XCTAssertLessThan(linShadows.visibility(solidPoint, normal: V3(0, 1, 0)), 0.1)

        #if canImport(MetalKit)
        if let metal4 = try? AppleRenderer(backend: .metal4) {
            var mat = Material(albedo: linearTex, kind: .foliage, alphaCutoff: 0.5)
            mat.roughness = 0.8
            let scene = RenderScene(camera: cam, draws: [recv, Draw(mesh: cardMesh, material: mat, offset: .zero)],
                                    sunDirection: normalized(V3(0, 1, 0.05)), sunColor: V3(repeating: 4), fogDensity: 0)
            let diff = Self.compare(linA.rgba8(settings: settings),
                                    try metal4.render(scene, settings: settings).rgba8(settings: settings), width: 120)
            XCTAssertLessThan(diff.meanMax, 3.0, "cutout shadow parity meanMax=\(diff.meanMax)")
            XCTAssertLessThan(diff.off24, 0.03, "cutout shadow parity off24=\(diff.off24)")
        }
        #endif
    }

    @MainActor func testWetGroundAndExampleScenesMatchMetal4() async throws {
        let sw = SoftwareRenderer()
        let settings = try RenderSettings(width: 320, height: 180)
        // Determinism on a wet rippled ground quad with rain.
        let quadVerts = [V3(-10, -1.5, -1), V3(10, -1.5, -1), V3(10, -1.5, -20), V3(-10, -1.5, -20)]
        let quadUVs = [V2(0, 0), V2(4, 0), V2(4, 4), V2(0, 4)]
        let quad = Mesh(vertices: zip(quadVerts, quadUVs).map { Vertex(position: $0, normal: V3(0, 1, 0), uv: $1) },
                        indices: [0, 1, 2, 0, 2, 3])
        let wetGround = Draw(mesh: quad, material: Material(color: V3(0.32, 0.36, 0.28), roughness: 0.88), offset: .zero)
        let wetScene = RenderScene(camera: Camera(position: D3(3.1, 1.5, 4.7), pitch: -0.35),
                                   draws: [wetGround], sunDirection: normalized(V3(-0.7, 0.35, 0.35)),
                                   sunColor: V3(2.3, 2.0, 1.9), fogDensity: 0.002, time: 0.35,
                                   weather: Weather(rain: 0.68, wetness: 0.92))
        let wetSmall = try RenderSettings(width: 96, height: 64)
        let wa = sw.render(wetScene, settings: wetSmall)
        let wb = sw.render(wetScene, settings: wetSmall)
        Self.assertFramesBitEqual(wa, wb, "wet ground waterFilm determinism")

        #if canImport(MetalKit)
        let metal4 = try (try? AppleRenderer(backend: .metal4)) ?? AppleRenderer(backend: .classic)
        let synthDiff = Self.compare(wa.rgba8(settings: wetSmall),
                                     try metal4.render(wetScene, settings: wetSmall).rgba8(settings: wetSmall), width: 96)
        XCTAssertLessThan(synthDiff.meanMax, 2.0, "synthetic wet ground meanMax=\(synthDiff.meanMax)")
        XCTAssertLessThan(synthDiff.off24, 0.01, "synthetic wet ground off24=\(synthDiff.off24)")

        // Wet fabric without a normal map still computes a tangent frame for droplet beads.
        let fabricMat = Material(color: V3(0.5, 0.42, 0.38), roughness: 0.78, kind: .fabric)
        let fabricScene = RenderScene(camera: Camera(position: D3(0, 1.5, 0), pitch: -0.35),
                                      draws: [Draw(mesh: quad, material: fabricMat, offset: .zero)],
                                      sunDirection: normalized(V3(-0.5, 0.7, 0.5)), sunColor: V3(repeating: 3),
                                      fogDensity: 0, weather: Weather(rain: 0.5, wetness: 0.9))
        let fabricDiff = Self.compare(sw.render(fabricScene, settings: wetSmall).rgba8(settings: wetSmall),
                                      try metal4.render(fabricScene, settings: wetSmall).rgba8(settings: wetSmall), width: 96)
        XCTAssertLessThan(fabricDiff.meanMax, 4.0, "wet fabric meanMax=\(fabricDiff.meanMax)")

        // All four example scenes at 320x180 stay within 4 mean and 4% (>24) full frame and lower third.
        let root = Self.repoRoot()
        for name in ["foundry", "harbor", "lightkeeper", "stormwatch"] {
            let game = Game(terrain: false)
            try game.openScene(at: root.appendingPathComponent("Examples/\(name).scene.json"))
            let scene = game.scene(aspect: settings.renderAspect)
            let swBytes = sw.render(scene, settings: settings).rgba8(settings: settings)
            let mtBytes = try metal4.render(scene, settings: settings).rgba8(settings: settings)
            let full = Self.compare(swBytes, mtBytes, width: 320)
            let low = Self.compare(swBytes, mtBytes, width: 320, rowRange: 120..<180)
            XCTAssertLessThanOrEqual(full.meanMax, 4.0, "\(name) full meanMax=\(full.meanMax)")
            XCTAssertLessThanOrEqual(full.off24, 0.04, "\(name) full off24=\(full.off24)")
            XCTAssertLessThanOrEqual(low.meanMax, 4.0, "\(name) low3 meanMax=\(low.meanMax)")
            XCTAssertLessThanOrEqual(low.off24, 0.04, "\(name) low3 off24=\(low.off24)")
        }
        #endif
    }

    /// Gated parity and timing capture for the four example scenes plus small/wide floor.
    @MainActor func testDiagnosticRainShadows() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["MERIDIAN_SRS_OUT"] else {
            throw XCTSkip("Set MERIDIAN_SRS_OUT to run rain/shadows diagnostic capture")
        }
        let sdRuns = Int(env["MERIDIAN_SRS_SD_RUNS"] ?? "7") ?? 7
        let hdRuns = Int(env["MERIDIAN_SRS_HD_RUNS"] ?? "0") ?? 0
        let filter = env["MERIDIAN_SRS_SCENES"]?.split(separator: ",").map(String.init)
        let scenes = filter ?? ["foundry", "harbor", "lightkeeper", "stormwatch"]
        let root = Self.repoRoot()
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

        let sdSettings = try RenderSettings(width: 320, height: 180)
        let hdSettings = try RenderSettings(width: 1920, height: 1080)
        let clock = ContinuousClock()

        for name in scenes {
            let game = Game(terrain: false)
            try game.openScene(at: root.appendingPathComponent("Examples/\(name).scene.json"))
            let scene = game.scene(aspect: sdSettings.renderAspect)
            let layout = scene.shadowCascades(aspect: sdSettings.renderAspect)
            print("SCENE \(name) draws=\(scene.allDraws.count) nearHW=\(layout.near.halfWidth) farHW=\(layout.far?.halfWidth ?? -1) explicitFar=\(scene.effects?.farShadowRadius ?? -1) wet=\(scene.weather?.wetness ?? 0) rain=\(scene.weather?.rain ?? 0)")

            var bytes: [String: [UInt8]] = [:]
            for (bname, render) in backends {
                let frame = try render(scene, sdSettings)
                let rgba = frame.rgba8(settings: sdSettings)
                bytes[bname] = rgba
                try Self.save(frame, settings: sdSettings, dir: dir, name: "\(name)-\(bname).png")
                print(String(format: "DIGEST %@ %@ %016llx", name, bname, Self.digestBytes(rgba)))
            }
            if let swBytes = bytes["software"] {
                for (bname, ref) in bytes where bname != "software" {
                    let full = Self.compare(swBytes, ref, width: 320)
                    let low = Self.compare(swBytes, ref, width: 320, rowRange: 120..<180)
                    print(String(format: "PARITY %@ sw vs %@ full=(meanMax=%.3f off24=%.3f%% max=%d) low3=(meanMax=%.3f off24=%.3f%% max=%d)",
                                 name, bname, full.meanMax, full.off24 * 100, full.maxDiff,
                                 low.meanMax, low.off24 * 100, low.maxDiff))
                }
            }

            if sdRuns > 0 {
                // Measure SoftwareShadows construction alone at 320x180 and 1920x1080.
                _ = SoftwareShadows(scene, width: 320, height: 180)
                var shSD = [Double]()
                for _ in 0..<sdRuns {
                    shSD.append(Self.milliseconds(clock.measure { _ = SoftwareShadows(scene, width: 320, height: 180) }))
                }
                shSD.sort()

                _ = SoftwareShadows(scene, width: 1920, height: 1080)
                var shHD = [Double]()
                for _ in 0..<max(3, sdRuns / 2) {
                    shHD.append(Self.milliseconds(clock.measure { _ = SoftwareShadows(scene, width: 1920, height: 1080) }))
                }
                shHD.sort()

                for _ in 0..<2 { _ = sw.render(scene, settings: sdSettings) }
                var times = [Double]()
                for _ in 0..<sdRuns {
                    times.append(Self.milliseconds(clock.measure { _ = sw.render(scene, settings: sdSettings) }))
                }
                times.sort()
                let raw = times.map { String(format: "%.2f", $0) }.joined(separator: ",")
                print(String(format: "TIME_SD %@ min=%.2fms med=%.2fms shadowSD_min=%.2fms shadowHD_min=%.2fms all=[%@]",
                             name, times[0], times[times.count / 2], shSD[0], shHD[0], raw))
            }

            if hdRuns > 0 {
                let hdScene = game.scene(aspect: hdSettings.renderAspect)
                _ = sw.render(hdScene, settings: hdSettings)
                var times = [Double]()
                for _ in 0..<hdRuns {
                    times.append(Self.milliseconds(clock.measure { _ = sw.render(hdScene, settings: hdSettings) }))
                }
                times.sort()
                let raw = times.map { String(format: "%.1f", $0) }.joined(separator: ",")
                print(String(format: "TIME_HD %@ min=%.1fms med=%.1fms all=[%@]",
                             name, times[0], times[times.count / 2], raw))
            }
        }
    }
}
