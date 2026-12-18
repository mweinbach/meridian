import Dispatch
import Foundation
import XCTest
@testable import Meridian

final class RenderParityAndCostTests: XCTestCase {
    private static func lookCamera(from eye: D3, at target: D3, fovY: Float = 0.56, near: Float, far: Float) -> Camera {
        let d = normalized(V3(target - eye))
        return Camera(position: eye, yaw: atan2f(d.x, -d.z), pitch: asinf(d.y), fovY: fovY, near: near, far: far)
    }

    private static func checkScene(scale s: Float, wide: Bool) -> RenderScene {
        let eye = D3(2.2, 1.6, 2.6) * Double(s)
        let cam = lookCamera(from: eye, at: D3(0, 0.4, 0) * Double(s), fovY: 0.56, near: 0.01 * s, far: 50 * s)
        let rel = -V3(eye)
        let grey = Material(color: V3(repeating: 0.55), roughness: 0.8)
        let floor = Draw(mesh: .cube(), material: grey, offset: rel + V3(0, -0.1, 0) * s,
                         scale: (wide ? V3(400, 0.2, 400) : V3(6, 0.2, 6)) * s)
        let box = Draw(mesh: .cube(), material: grey, offset: rel + V3(0, 0.5, 0) * s, scale: V3(repeating: s))
        let post = Draw(mesh: .cube(), material: grey, offset: rel + V3(1.1, 0.6, -0.4) * s, scale: V3(0.08, 1.2, 0.08) * s)
        return RenderScene(camera: cam, draws: [floor, box, post], sunDirection: normalized(V3(-0.5, 0.72, 0.87)),
                           sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0)
    }

    private static func compare(_ a: [UInt8], _ b: [UInt8]) -> (meanChan: Double, meanMax: Double, off24: Double) {
        var sumChan = 0, sumMax = 0, off = 0
        for i in stride(from: 0, to: a.count, by: 4) {
            let dr = abs(Int(a[i]) - Int(b[i]))
            let dg = abs(Int(a[i + 1]) - Int(b[i + 1]))
            let db = abs(Int(a[i + 2]) - Int(b[i + 2]))
            let m = max(dr, dg, db)
            sumChan += dr + dg + db
            sumMax += m
            if m > 24 { off += 1 }
        }
        let n = a.count / 4
        return (Double(sumChan) / Double(n * 3), Double(sumMax) / Double(n), Double(off) / Double(n))
    }

    private static func save(_ frame: HDRFrame, settings: RenderSettings, dir: String?, name: String) throws {
        guard let dir else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try frame.png(settings: settings).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    private static func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func assertV3BitsEqual(_ a: V3, _ b: V3, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x.bitPattern, b.x.bitPattern, "\(message) x (\(a.x) vs \(b.x))", file: file, line: line)
        XCTAssertEqual(a.y.bitPattern, b.y.bitPattern, "\(message) y (\(a.y) vs \(b.y))", file: file, line: line)
        XCTAssertEqual(a.z.bitPattern, b.z.bitPattern, "\(message) z (\(a.z) vs \(b.z))", file: file, line: line)
    }

    private func assertCascadeBitsEqual(_ a: ShadowCascade, _ b: ShadowCascade, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.center == nil, b.center == nil, "\(message) center presence", file: file, line: line)
        if let ca = a.center, let cb = b.center {
            assertV3BitsEqual(ca, cb, "\(message) center", file: file, line: line)
        }
        XCTAssertEqual(a.halfWidth.bitPattern, b.halfWidth.bitPattern, "\(message) halfWidth (\(a.halfWidth) vs \(b.halfWidth))", file: file, line: line)
        XCTAssertEqual(a.halfDepth.bitPattern, b.halfDepth.bitPattern, "\(message) halfDepth (\(a.halfDepth) vs \(b.halfDepth))", file: file, line: line)
    }

    private func assertLayoutBitsEqual(_ a: ShadowCascadeLayout, _ b: ShadowCascadeLayout, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        assertV3BitsEqual(a.x, b.x, "\(message) axis x", file: file, line: line)
        assertV3BitsEqual(a.y, b.y, "\(message) axis y", file: file, line: line)
        assertV3BitsEqual(a.z, b.z, "\(message) axis z", file: file, line: line)
        assertCascadeBitsEqual(a.near, b.near, "\(message) near", file: file, line: line)
        XCTAssertEqual(a.far == nil, b.far == nil, "\(message) far presence", file: file, line: line)
        if let fa = a.far, let fb = b.far {
            assertCascadeBitsEqual(fa, fb, "\(message) far", file: file, line: line)
        }
    }

    // MARK: - Permanent tests

    @MainActor func testSoftwareMatchesMetalSkyAndLighting() async throws {
        #if canImport(MetalKit)
        let settings = try RenderSettings(width: 200, height: 200)
        let sw = SoftwareRenderer()
        var metalBackends: [(String, (RenderScene, RenderSettings) throws -> HDRFrame)] = []
        let classic = try AppleRenderer(backend: .classic)
        metalBackends.append(("classic", { try classic.render($0, settings: $1) }))
        if let direct = try? AppleRenderer(backend: .metal4) {
            metalBackends.append(("metal4", { try direct.render($0, settings: $1) }))
        }
        let small = Self.checkScene(scale: 1, wide: false)
        let swSmall = sw.render(small, settings: settings).rgba8(settings: settings)
        for (name, render) in metalBackends {
            let d = Self.compare(swSmall, try render(small, settings).rgba8(settings: settings))
            XCTAssertLessThanOrEqual(d.meanChan, 2.0, "small scene software vs \(name) meanChan=\(d.meanChan)")
            XCTAssertLessThanOrEqual(d.meanMax, 2.0, "small scene software vs \(name) meanMax=\(d.meanMax)")
            XCTAssertLessThan(d.off24, 0.01, "small scene software vs \(name) off24=\(d.off24)")
        }
        let wide = Self.checkScene(scale: 1, wide: true)
        let swWide = sw.render(wide, settings: settings).rgba8(settings: settings)
        for (name, render) in metalBackends {
            let d = Self.compare(swWide, try render(wide, settings).rgba8(settings: settings))
            XCTAssertLessThanOrEqual(d.meanChan, 2.0, "wide scene software vs \(name) meanChan=\(d.meanChan)")
            XCTAssertLessThanOrEqual(d.meanMax, 2.0, "wide scene software vs \(name) meanMax=\(d.meanMax)")
            XCTAssertLessThan(d.off24, 0.01, "wide scene software vs \(name) off24=\(d.off24)")
        }
        #else
        throw XCTSkip("Metal unavailable on this platform")
        #endif
    }

    func testShadowCascadeCacheMatchesUncachedBitForBit() throws {
        let cache = ShadowCascadeCache()
        func check(_ scene: RenderScene, aspect: Float, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
            let expected = scene.shadowCascades(aspect: aspect)
            let cached = scene.shadowCascades(aspect: aspect, cache: cache)
            assertLayoutBitsEqual(cached, expected, label, file: file, line: line)
        }

        // Small and wide scenes, initial + unchanged hit + transforms + insert/remove.
        var s = Self.checkScene(scale: 1, wide: true)
        check(s, aspect: 16.0 / 9.0, "wide initial")
        check(s, aspect: 16.0 / 9.0, "wide repeat")

        var draws = s.allDraws
        draws[1] = Draw(mesh: draws[1].mesh, material: draws[1].material,
                        offset: draws[1].offset + V3(0.4, 0.1, -0.3), scale: V3(1.2, 0.8, 1.5), yaw: 0.7)
        s = RenderScene(camera: s.camera, draws: draws, sunDirection: s.sunDirection, sunColor: s.sunColor, fogDensity: 0)
        check(s, aspect: 16.0 / 9.0, "wide moved draw")

        draws.append(Draw(mesh: .cube(), material: draws[1].material, offset: draws[2].offset + V3(-3, 2, 1), scale: V3(2, 4, 2), yaw: -0.4))
        s = RenderScene(camera: s.camera, draws: draws, sunDirection: s.sunDirection, sunColor: s.sunColor, fogDensity: 0)
        check(s, aspect: 16.0 / 9.0, "wide appended draw")

        draws.remove(at: 2)
        s = RenderScene(camera: s.camera, draws: draws, sunDirection: s.sunDirection, sunColor: s.sunColor, fogDensity: 0)
        check(s, aspect: 16.0 / 9.0, "wide removed draw")

        // Camera move, rotation, aspect, sun move.
        var cam = s.camera
        cam.yaw += 0.25; cam.pitch -= 0.08; cam.fovY = 0.72
        s = RenderScene(camera: cam, draws: draws, sunDirection: s.sunDirection, sunColor: s.sunColor, fogDensity: 0)
        check(s, aspect: 16.0 / 9.0, "wide rotated camera")
        check(s, aspect: 4.0 / 3.0, "wide changed aspect")

        s = RenderScene(camera: cam, draws: draws, sunDirection: normalized(V3(0.4, 0.55, -0.73)), sunColor: s.sunColor, fogDensity: 0)
        check(s, aspect: 4.0 / 3.0, "wide moved sun")

        // Explicit shadowRadius / shadowCenter / farShadowRadius and back to auto.
        var explicit = s
        explicit.shadowRadius = 25
        check(explicit, aspect: 4.0 / 3.0, "explicit radius")
        explicit.shadowCenter = V3(1, 0, -2)
        check(explicit, aspect: 4.0 / 3.0, "explicit radius and center")
        explicit.effects = SceneEffects(farShadowRadius: 120)
        check(explicit, aspect: 4.0 / 3.0, "explicit near and far")
        check(s, aspect: 4.0 / 3.0, "back to auto after explicit")

        // Small scene (single cascade) and empty scene releasing old meshes immediately.
        weak var droppedMesh: Mesh?
        do {
            let temp = Mesh(vertices: [Vertex(position: V3(0, 0, 0), normal: V3(0, 1, 0), uv: .zero),
                                       Vertex(position: V3(1, 0, 0), normal: V3(0, 1, 0), uv: .zero),
                                       Vertex(position: V3(0, 0, 1), normal: V3(0, 1, 0), uv: .zero)],
                            indices: [0, 1, 2])
            droppedMesh = temp
            let one = RenderScene(camera: cam, draws: [Draw(mesh: temp, material: Material(), offset: .zero)],
                                  sunDirection: s.sunDirection, sunColor: s.sunColor)
            check(one, aspect: 1, "single temp mesh")
            let empty = RenderScene(camera: cam, draws: [], sunDirection: s.sunDirection, sunColor: s.sunColor)
            check(empty, aspect: 1, "empty after temp mesh")
        }
        XCTAssertNil(droppedMesh, "ShadowCascadeCache must release meshes dropped from the scene")

        // Also check release when returning early on explicit radius + center.
        do {
            let temp = Mesh(vertices: [Vertex(position: V3(0, 0, 0), normal: V3(0, 1, 0), uv: .zero),
                                       Vertex(position: V3(1, 0, 0), normal: V3(0, 1, 0), uv: .zero),
                                       Vertex(position: V3(0, 0, 1), normal: V3(0, 1, 0), uv: .zero)],
                            indices: [0, 1, 2])
            droppedMesh = temp
            let one = RenderScene(camera: cam, draws: [Draw(mesh: temp, material: Material(), offset: .zero)],
                                  sunDirection: s.sunDirection, sunColor: s.sunColor)
            check(one, aspect: 1, "single temp mesh before explicit")
            var fixed = one
            fixed.shadowRadius = 10
            fixed.shadowCenter = .zero
            check(fixed, aspect: 1, "explicit clears cache")
        }
        XCTAssertNil(droppedMesh, "ShadowCascadeCache must release meshes on explicit radius+center early return")

        // Stepped production example scenes.
        let root = Self.repoRoot()
        for name in ["foundry", "harbor"] {
            let game = Game(terrain: false)
            try game.openScene(at: root.appendingPathComponent("Examples/\(name).scene.json"))
            let sceneCache = ShadowCascadeCache()
            game.step(ticks: 10)
            for tick in 0..<10 {
                game.step()
                let snap = game.scene(aspect: 16.0 / 9.0)
                let expected = snap.shadowCascades(aspect: 16.0 / 9.0)
                let cached = snap.shadowCascades(aspect: 16.0 / 9.0, cache: sceneCache)
                assertLayoutBitsEqual(cached, expected, "\(name) tick \(tick)")
            }
        }
    }

    #if canImport(MetalKit)
    func testDistantShadowCacheTransitionsAndRelease() throws {
        var cache = DistantShadowCache()
        let volA = DistantShadowCache.VolumeKey(farX: V4(1, 0, 0, 0), farY: V4(0, 1, 0, 0), farZ: V4(0, 0, 1, 0), resolution: 1024)
        let volB = DistantShadowCache.VolumeKey(farX: V4(2, 0, 0, 0), farY: V4(0, 1, 0, 0), farZ: V4(0, 0, 1, 0), resolution: 1024)
        let mat = Material()
        let s0 = Draw(mesh: .cube(), material: mat, offset: V3(0, 0, 0))
        let s1 = Draw(mesh: .cube(), material: mat, offset: V3(5, 0, 0))
        let s2 = Draw(mesh: .cube(), material: mat, offset: V3(10, 0, 0))
        let d0 = Draw(mesh: .cube(), material: mat, offset: V3(1, 2, 3))
        let d1 = Draw(mesh: .cube(), material: mat, offset: V3(2, 2, 3))
        let d2 = Draw(mesh: .cube(), material: mat, offset: V3(3, 2, 3))

        if case .rebuildAll(let list) = cache.plan(volume: volA, casters: [s0, s1, s2, d0]) {
            XCTAssertEqual(list.count, 4)
        } else { XCTFail("Expected rebuildAll on cold cache") }

        if case .reuseAll = cache.plan(volume: volA, casters: [s0, s1, s2, d0]) {
        } else { XCTFail("Expected reuseAll when casters match") }

        if case .rebuildStatic(let st, let dy) = cache.plan(volume: volA, casters: [s0, s1, s2, d1]) {
            XCTAssertEqual(st.count, 3)
            XCTAssertEqual(dy.count, 1)
        } else { XCTFail("Expected rebuildStatic when 3/4 casters stayed static") }

        if case .reuseStatic(let dy) = cache.plan(volume: volA, casters: [s0, s1, s2, d2]) {
            XCTAssertEqual(dy.count, 1)
        } else { XCTFail("Expected reuseStatic when only dynamic caster moved") }

        if case .reuseStatic(let dy) = cache.plan(volume: volA, casters: [s0, s1, s2]) {
            XCTAssertEqual(dy.count, 0)
        } else { XCTFail("Expected reuseStatic(0) once dynamic caster leaves") }

        if case .reuseAll = cache.plan(volume: volA, casters: [s0, s1, s2]) {
        } else { XCTFail("Expected reuseAll once no dynamic caster remains") }

        if case .rebuildAll(let list) = cache.plan(volume: volB, casters: [s0, s1, s2]) {
            XCTAssertEqual(list.count, 3)
        } else { XCTFail("Expected rebuildAll on volume change") }

        // Release on reset and on replacement under the same volume.
        weak var weakMesh: Mesh?
        weak var weakTex: Texture2D?
        do {
            let m = Mesh(vertices: [Vertex(position: V3(0, 0, 0), normal: V3(0, 1, 0), uv: .zero),
                                    Vertex(position: V3(1, 0, 0), normal: V3(0, 1, 0), uv: .zero),
                                    Vertex(position: V3(0, 0, 1), normal: V3(0, 1, 0), uv: .zero)],
                         indices: [0, 1, 2])
            let t = try Texture2D(width: 1, height: 1, pixels: [V4(1, 1, 1, 1)])
            weakMesh = m; weakTex = t
            let cutout = Material(albedo: t, alphaCutoff: 0.5)
            _ = cache.plan(volume: volB, casters: [Draw(mesh: m, material: cutout, offset: .zero)])
            cache.reset()
        }
        XCTAssertNil(weakMesh, "DistantShadowCache must release meshes on reset")
        XCTAssertNil(weakTex, "DistantShadowCache must release cutout textures on reset")

        do {
            let m = Mesh(vertices: [Vertex(position: V3(0, 0, 0), normal: V3(0, 1, 0), uv: .zero),
                                    Vertex(position: V3(1, 0, 0), normal: V3(0, 1, 0), uv: .zero),
                                    Vertex(position: V3(0, 0, 1), normal: V3(0, 1, 0), uv: .zero)],
                         indices: [0, 1, 2])
            let t = try Texture2D(width: 1, height: 1, pixels: [V4(1, 1, 1, 1)])
            weakMesh = m; weakTex = t
            let cutout = Material(albedo: t, alphaCutoff: 0.5)
            _ = cache.plan(volume: volA, casters: [Draw(mesh: m, material: cutout, offset: .zero)])
            _ = cache.plan(volume: volA, casters: [s0])
        }
        XCTAssertNil(weakMesh, "DistantShadowCache must release replaced meshes on same volume")
        XCTAssertNil(weakTex, "DistantShadowCache must release replaced cutout textures on same volume")
    }

    @MainActor func testMetalBenchmarkReportsHardwareGPUTiming() throws {
        let game = Game(terrain: false)
        let settings = try RenderSettings(width: 320, height: 180)
        let sw = SoftwareRenderer()
        let noGPU = try FrameProfile.measure(game, frames: 2, warmup: 1, settings: settings, renderer: "Software") {
            sw.render($0, settings: $1)
        }
        XCTAssertNil(noGPU.gpu)

        var backends: [(String, AppleRenderer)] = [("classic", try AppleRenderer(backend: .classic))]
        if let direct = try? AppleRenderer(backend: .metal4) { backends.append(("metal4", direct)) }
        for (label, renderer) in backends {
            let sync = try FrameProfile.measure(game, frames: 3, warmup: 1, settings: settings, renderer: renderer.name,
                                                gpuDuration: { renderer.lastGPUDuration }) {
                try renderer.render($0, settings: $1)
            }
            let syncGPU = try XCTUnwrap(sync.gpu, "\(label) sync profile missing GPU timing")
            XCTAssertGreaterThan(syncGPU.mean, 0, "\(label) sync GPU mean must be > 0")
            XCTAssertGreaterThan(syncGPU.median, 0, "\(label) sync GPU median must be > 0")

            let live = try LiveFrameProfile.measure(try game.fork(), frames: 4, warmup: 2, settings: settings, renderer: renderer)
            let liveMean = try XCTUnwrap(live.gpuFrameMeanMS, "\(label) live profile missing GPU mean")
            let liveP50 = try XCTUnwrap(live.gpuFrameP50MS, "\(label) live profile missing GPU p50")
            XCTAssertGreaterThan(liveMean, 0, "\(label) live GPU mean must be > 0")
            XCTAssertGreaterThan(liveP50, 0, "\(label) live GPU p50 must be > 0")
        }
    }
    #endif

    // MARK: - Diagnostic captures (gated on MERIDIAN_DIAG_OUT)

    @MainActor func testDiagnosticSkyAndExampleParity() async throws {
        guard let dir = ProcessInfo.processInfo.environment["MERIDIAN_DIAG_OUT"] else {
            throw XCTSkip("Set MERIDIAN_DIAG_OUT to run diagnostic capture")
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

        let smallSettings = try RenderSettings(width: 200, height: 200)
        for wide in [false, true] {
            let tag = wide ? "check-wide" : "check-small"
            let scene = Self.checkScene(scale: 1, wide: wide)
            var bytes: [String: [UInt8]] = [:]
            for (name, render) in backends {
                let frame = try render(scene, smallSettings)
                bytes[name] = frame.rgba8(settings: smallSettings)
                try Self.save(frame, settings: smallSettings, dir: dir, name: "\(tag)-\(name).png")
            }
            if let ref = bytes["software"] {
                for (name, img) in bytes where name != "software" {
                    let d = Self.compare(ref, img)
                    print(String(format: "PARITY %@ sw vs %@ meanChan=%.3f meanMax=%.3f off24=%.3f%%",
                                 tag, name, d.meanChan, d.meanMax, d.off24 * 100))
                }
            }
        }

        let root = Self.repoRoot()
        let exSettings = try RenderSettings(width: 320, height: 180)
        for name in ["foundry", "harbor", "lightkeeper", "stormwatch"] {
            let url = root.appendingPathComponent("Examples/\(name).scene.json")
            let game = Game(terrain: false)
            try game.openScene(at: url)
            let scene = game.scene(aspect: exSettings.renderAspect)
            var bytes: [String: [UInt8]] = [:]
            for (bname, render) in backends {
                let frame = try render(scene, exSettings)
                bytes[bname] = frame.rgba8(settings: exSettings)
                try Self.save(frame, settings: exSettings, dir: dir, name: "ex-\(name)-\(bname).png")
            }
            if let ref = bytes["software"] {
                for (bname, img) in bytes where bname != "software" {
                    let d = Self.compare(ref, img)
                    print(String(format: "PARITY %@ sw vs %@ meanChan=%.3f meanMax=%.3f off24=%.3f%%",
                                 name, bname, d.meanChan, d.meanMax, d.off24 * 100))
                }
            }
            if name == "foundry" || name == "harbor" {
                let copy = try game.fork()
                copy.step(ticks: 15)
                let shadowCache = ShadowCascadeCache()
                var freshNS: UInt64 = 0, cachedNS: UInt64 = 0
                let iters = 30
                for _ in 0..<iters {
                    copy.step()
                    let cur = copy.scene(aspect: 16.0 / 9.0)
                    let t0 = DispatchTime.now().uptimeNanoseconds
                    _ = cur.shadowCascades(aspect: 16.0 / 9.0)
                    let t1 = DispatchTime.now().uptimeNanoseconds
                    _ = cur.shadowCascades(aspect: 16.0 / 9.0, cache: shadowCache)
                    let t2 = DispatchTime.now().uptimeNanoseconds
                    freshNS += t1 - t0
                    cachedNS += t2 - t1
                }
                print(String(format: "LAYOUT %@ freshUS=%.1f cachedUS=%.1f",
                             name, Double(freshNS) / Double(iters) / 1000, Double(cachedNS) / Double(iters) / 1000))
                #if canImport(MetalKit)
                var distCache = DistantShadowCache()
                let sCache = ShadowCascadeCache()
                var plans: [String: Int] = [:]
                for _ in 0..<15 {
                    copy.step()
                    let cur = copy.scene(aspect: 16.0 / 9.0)
                    let mf = MetalFrame(cur, width: 1920, height: 1080, shadowCache: sCache)
                    if let dc = mf.distantCasters, let vk = mf.distantVolumeKey {
                        switch distCache.plan(volume: vk, casters: dc) {
                        case .rebuildAll: plans["rebuildAll", default: 0] += 1
                        case .reuseAll: plans["reuseAll", default: 0] += 1
                        case .rebuildStatic(let st, let dy): plans["rebuildStatic(\(st.count),\(dy.count))", default: 0] += 1
                        case .reuseStatic(let dy): plans["reuseStatic(\(dy.count))", default: 0] += 1
                        }
                    } else {
                        plans["none", default: 0] += 1
                    }
                }
                print("DISTCACHE \(name) \(plans)")
                #endif
            }
        }
    }

    @MainActor func testDiagnosticNorthPointCliff() async throws {
        guard let dir = ProcessInfo.processInfo.environment["MERIDIAN_DIAG_OUT"] else {
            throw XCTSkip("Set MERIDIAN_DIAG_OUT to run diagnostic capture")
        }
        let game = Game(terrain: true)
        let ground = game.groundHeight(x: -56, z: -82) ?? 0
        let viewHeight = max(ground + 12.5, (game.groundHeight(x: -60, z: -48) ?? 0) + 6)
        game.camera = Camera(position: D3(-60, viewHeight, -48), yaw: -0.105,
                             pitch: Float(atan2(ground + 8.5 - viewHeight, 34)), fovY: 0.94)
        let base = game.scene(aspect: 16.0 / 10.0)
        let settings = try RenderSettings(width: 960, height: 600)
        let cliffRay = base.camera.ray(through: V2(0.76, 0.14), aspect: 16.0 / 10.0)
        let cliffCam = Camera(position: base.camera.position,
                              yaw: atan2f(cliffRay.x, -cliffRay.z),
                              pitch: asinf(cliffRay.y), fovY: 0.30)
        let cliffBase = game.scene(from: cliffCam, aspect: 16.0 / 10.0)
        for (s, tag) in [(base, "full"), (cliffBase, "cliff")] {
            let sw = SoftwareRenderer()
            try Self.save(sw.render(s, settings: settings), settings: settings, dir: dir, name: "np-\(tag)-sw.png")
            #if canImport(MetalKit)
            let classic = try AppleRenderer(backend: .classic)
            try Self.save(try classic.render(s, settings: settings), settings: settings, dir: dir, name: "np-\(tag)-classic.png")
            if let direct = try? AppleRenderer(backend: .metal4) {
                try Self.save(try direct.render(s, settings: settings), settings: settings, dir: dir, name: "np-\(tag)-metal4.png")
            }
            #endif
        }
    }
}
