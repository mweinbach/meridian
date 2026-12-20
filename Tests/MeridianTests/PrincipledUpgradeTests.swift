import Foundation
import XCTest
@testable import Meridian
#if os(macOS)
import Metal
#endif

final class PrincipledUpgradeTests: XCTestCase {
    private static let sphere = Mesh.sphere(segments: 40)

    private static func uniformScene(_ draws: [Draw], sky: V3 = V3(repeating: 1),
                                     eye: D3 = D3(0, 0, 3.2), target: D3 = .zero,
                                     fovY: Float = 0.55) throws -> RenderScene {
        let dir = normalized(V3(target - eye))
        let cam = Camera(position: eye, yaw: atan2f(dir.x, -dir.z), pitch: asinf(dir.y),
                         fovY: fovY, near: 0.05, far: 100)
        let rel = -V3(eye)
        let placed = draws.map {
            Draw(mesh: $0.mesh, material: $0.material, offset: $0.offset + rel, scale: $0.scale, yaw: $0.yaw)
        }
        var scene = RenderScene(camera: cam, draws: placed, sunColor: .zero, fogDensity: 0)
        let map = try Texture2D(width: 2, height: 1, pixels: [V4(sky, 1), V4(sky, 1)])
        scene.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: map), sky: SkyLight(map: "uniform"))
        return scene
    }

    private static func splitMap(width: Int = 64, height: Int = 64) throws -> Texture2D {
        var pixels = [V4](repeating: V4(0, 0, 0, 1), count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let v: Float = x >= width / 2 ? 1 : 0
                pixels[y * width + x] = V4(v, v, v, 1)
            }
        }
        return try Texture2D(width: width, height: height, pixels: pixels)
    }

    private static func quadMesh(half: Float = 1.0) -> Mesh {
        let n = V3(0, 0, 1)
        let verts = [
            Vertex(position: V3(-half, -half, 0), normal: n, uv: V2(0, 0)),
            Vertex(position: V3(half, -half, 0), normal: n, uv: V2(1, 0)),
            Vertex(position: V3(half, half, 0), normal: n, uv: V2(1, 1)),
            Vertex(position: V3(-half, half, 0), normal: n, uv: V2(0, 1)),
        ]
        return Mesh(vertices: verts, indices: [0, 1, 2, 0, 2, 3])
    }

    private static func rectMean(_ frame: HDRFrame, x0: Float, x1: Float, y0: Float, y1: Float) -> (mean: V3, anyBad: Bool) {
        let ix0 = max(0, Int(Float(frame.width) * x0))
        let ix1 = min(frame.width, Int(Float(frame.width) * x1))
        let iy0 = max(0, Int(Float(frame.height) * y0))
        let iy1 = min(frame.height, Int(Float(frame.height) * y1))
        var sum = V3.zero
        var count = 0
        var bad = false
        for y in iy0..<iy1 {
            for x in ix0..<ix1 {
                let p = frame.pixels[y * frame.width + x]
                if !p.x.isFinite || !p.y.isFinite || !p.z.isFinite || p.x < 0 || p.y < 0 || p.z < 0 {
                    bad = true
                    continue
                }
                sum = sum + p
                count += 1
            }
        }
        return (count > 0 ? sum * (1 / Float(count)) : .zero, bad)
    }

    private static func diskMean(_ frame: HDRFrame, cxFrac: Float = 0.5, cyFrac: Float = 0.5,
                                 rFrac: Float = 0.45) -> (mean: V3, anyBad: Bool) {
        let cx = Float(frame.width) * cxFrac
        let cy = Float(frame.height) * cyFrac
        let r = min(Float(frame.width), Float(frame.height)) * 0.5 * rFrac
        let r2 = r * r
        var sum = V3.zero
        var count = 0
        var bad = false
        for y in 0..<frame.height {
            for x in 0..<frame.width {
                let dx = Float(x) + 0.5 - cx
                let dy = Float(y) + 0.5 - cy
                guard dx * dx + dy * dy <= r2 else { continue }
                let p = frame.pixels[y * frame.width + x]
                if !p.x.isFinite || !p.y.isFinite || !p.z.isFinite || p.x < 0 || p.y < 0 || p.z < 0 {
                    bad = true
                    continue
                }
                sum = sum + p
                count += 1
            }
        }
        return (count > 0 ? sum * (1 / Float(count)) : .zero, bad)
    }

    /// High-accuracy VNDF-importance-sampled quadrature for isotropic height-correlated Smith-GGX directional albedo `E_ess(mu, alpha)`.
    /// Uses `u1 = 1 - t^2` (Jacobian `2t`) to resolve the sharp horizon cutoff at low roughness and `[0, pi]` symmetry in `phi`.
    private static func exactGGXEss(mu: Double, alpha: Double) -> Double {
        let a2 = alpha * alpha
        let nv = max(1e-6, mu)
        let sinV = sqrt(max(0, 1 - nv * nv))
        let av = sqrt(a2 + (1 - a2) * nv * nv)
        let vhx = alpha * sinV / av
        let vhz = nv / av
        let n1 = 800
        let n2 = sinV < 1e-9 ? 1 : 64
        var sum = 0.0
        for i1 in 0..<n1 {
            let t = (Double(i1) + 0.5) / Double(n1)
            let u1 = 1.0 - t * t
            let jac = 2.0 * t
            let z = 1.0 - u1 * (1.0 + vhz)
            let rCap = sqrt(max(0, 1.0 - z * z))
            var phiSum = 0.0
            for i2 in 0..<n2 {
                let phi = (Double(i2) + 0.5) * Double.pi / Double(n2)
                let mx = rCap * cos(phi) + vhx
                let my = rCap * sin(phi)
                let mz = z + vhz
                if mz <= 0 { continue }
                let ux = alpha * mx, uy = alpha * my, uz = mz
                let uLen = sqrt(ux * ux + uy * uy + uz * uz)
                guard uLen > 1e-12 else { continue }
                let hx = ux / uLen, hz = uz / uLen
                let vh = sinV * hx + nv * hz
                let lz = 2.0 * vh * hz - nv
                if lz <= 0 { continue }
                let al = sqrt(a2 + (1 - a2) * lz * lz)
                phiSum += lz * (nv + av) / (lz * av + nv * al)
            }
            sum += jac * (phiSum / Double(n2))
        }
        return sum / Double(n1)
    }

    #if os(macOS)
    private func metalRay() throws -> MetalRayRenderer {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
              device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2 else {
            throw XCTSkip("No ray-tracing Metal device")
        }
        return try MetalRayRenderer()
    }
    #endif

    // MARK: 1. Codable, validation, animation

    func testCodableValidationAndAnimationRoundTrip() throws {
        let plain = VisualMaterial(color: V3(0.5, 0.5, 0.5), roughness: 0.4)
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        let json = String(decoding: try enc.encode(plain), as: UTF8.self)
        for key in ["anisotropy", "anisotropyRotation", "energyCompensation",
                    "clearcoatMap", "sheenMap", "transmissionMap", "opacityMap"] {
            XCTAssertFalse(json.contains("\"\(key)\""), "Plain material should omit \(key)")
        }

        let full = VisualMaterial(
            color: V3(0.8, 0.75, 0.7), metallic: 1, roughness: 0.3,
            anisotropy: 0.75, anisotropyRotation: 0.25, energyCompensation: true,
            clearcoatMap: "coat", sheenMap: "sheen", transmissionMap: "trans", opacityMap: "opac"
        )
        XCTAssertTrue(full.isValid, full.validationError ?? "")
        let decoded = try JSONDecoder().decode(VisualMaterial.self, from: try enc.encode(full))
        XCTAssertEqual(decoded, full)
        XCTAssertEqual(Set(full.maps.map(\.key)), ["coat", "sheen", "trans", "opac"])

        for (label, bad) in [
            ("anisotropy low", VisualMaterial(anisotropy: -0.01)),
            ("anisotropy high", VisualMaterial(anisotropy: 1.01)),
            ("anisotropy nan", VisualMaterial(anisotropy: .nan)),
            ("rot low", VisualMaterial(anisotropyRotation: -0.1)),
            ("rot high", VisualMaterial(anisotropyRotation: 1.1)),
            ("empty coat", VisualMaterial(clearcoatMap: "  ")),
            ("empty sheen", VisualMaterial(sheenMap: "")),
            ("empty trans", VisualMaterial(transmissionMap: "\n")),
            ("empty opac", VisualMaterial(opacityMap: "")),
        ] as [(String, VisualMaterial)] {
            XCTAssertFalse(bad.isValid, "\(label) should fail validation")
            XCTAssertNotNil(bad.validationError)
        }

        var anim = VisualMaterial()
        AnimationRegistry.set([0.6], "anisotropy", on: &anim)
        XCTAssertEqual(anim.anisotropy, 0.6)
        XCTAssertEqual(AnimationRegistry.value("anisotropy", of: anim)?.first ?? -1, 0.6, accuracy: 1e-6)
        AnimationRegistry.set([0], "anisotropy", on: &anim)
        XCTAssertNil(anim.anisotropy)
        AnimationRegistry.set([0.25], "anisotropyRotation", on: &anim)
        XCTAssertEqual(anim.anisotropyRotation, 0.25)
    }

    // MARK: 2. Legacy bit-identity

    func testLegacyBitIdentityWhenNilOrFalse() throws {
        let base = Material(color: V3(0.75, 0.55, 0.35), metallic: 0.8, roughness: 0.45)
        let off = Material(color: V3(0.75, 0.55, 0.35), metallic: 0.8, roughness: 0.45,
                           anisotropy: 0, anisotropyRotation: 0, energyCompensation: false)
        XCTAssertEqual(base.principledFlags, 0)
        XCTAssertEqual(off.principledFlags, 0)

        let settings = try RenderSettings(width: 24, height: 24)
        let sBase = try Self.uniformScene([Draw(mesh: Self.sphere, material: base, offset: .zero, scale: V3(repeating: 0.6))],
                                          sky: V3(0.85, 0.88, 0.92))
        let sOff = try Self.uniformScene([Draw(mesh: Self.sphere, material: off, offset: .zero, scale: V3(repeating: 0.6))],
                                         sky: V3(0.85, 0.88, 0.92))
        let cpu = RayRenderer()
        XCTAssertEqual(try cpu.render(sBase, settings: settings, samples: 8, bounces: 4).png(settings: settings),
                       try cpu.render(sOff, settings: settings, samples: 8, bounces: 4).png(settings: settings),
                       "CPU PT bit-identity")
        let sw = SoftwareRenderer()
        XCTAssertEqual(sw.render(sBase, settings: settings).png(settings: settings),
                       sw.render(sOff, settings: settings).png(settings: settings),
                       "Software raster bit-identity")
        #if os(macOS)
        let gpu = try metalRay()
        XCTAssertEqual(try gpu.render(sBase, settings: settings, samples: 8, bounces: 4).png(settings: settings),
                       try gpu.render(sOff, settings: settings, samples: 8, bounces: 4).png(settings: settings),
                       "Metal PT bit-identity")
        let mr = try MetalRenderer()
        XCTAssertEqual(try mr.render(sBase, settings: settings).png(settings: settings),
                       try mr.render(sOff, settings: settings).png(settings: settings),
                       "Metal raster bit-identity")
        #endif
    }

    // MARK: 3. White-furnace MS-GGX energy conservation

    func testMSGGXDirectionalAlbedoAndWhiteFurnace() throws {
        // Exact LUT accuracy across roughness 0.1...1.0 and view cosines 0.1...1.0.
        for rStep in 1...10 {
            let r = Double(rStep) * 0.1
            let alpha = r * r
            for mStep in [1, 2, 4, 6, 8, 10] {
                let mu = Double(mStep) * 0.1
                let exact = Self.exactGGXEss(mu: mu, alpha: alpha)
                let lut = Double(PrincipledMath.ggxDirectionalAlbedo(mu: Float(mu), alpha: Float(alpha)))
                let comp = exact * (1.0 / lut)
                XCTAssertGreaterThanOrEqual(comp, 0.995, "r=\(r) mu=\(mu) comp=\(comp)")
                XCTAssertLessThanOrEqual(comp, 1.0003, "r=\(r) mu=\(mu) comp=\(comp)")
            }
        }

        // Verify PrincipledBSDF metallic hemisphere integration matches Turquin MS-GGX closely across roughness 0.1...1.0.
        let white = V3(repeating: 1)
        let n = V3(0, 0, 1)
        let v = normalized(V3(0.3, 0, 0.95))
        let uv = SoftwareUV(uv: V2(0.5, 0.5), dx: .zero, dy: .zero)
        for rStep in [1, 3, 5, 7, 10] {
            let r = Float(rStep) * 0.1
            let mat = Material(color: white, metallic: 1, roughness: r, energyCompensation: true)
            let surf = SoftwareSurface(mat, n, uv)
            let params = try XCTUnwrap(surf.principled)
            let bsdf = PrincipledBSDF(surf, params: params, view: v, face: n, frontFace: true)
            var rng = RaySampler(pixel: 0, sample: 0, seed: UInt32(1000 + rStep * 97))
            let samples = 24_000
            var sum: Double = 0
            for _ in 0..<samples {
                let s = bsdf.sample(&rng)
                if s.kind == .reflect {
                    sum += Double(s.weight.x)
                }
            }
            let mean = sum / Double(samples)
            XCTAssertGreaterThanOrEqual(mean, 0.985, "BSDF MC mean too low at r=\(r): \(mean)")
            XCTAssertLessThanOrEqual(mean, 1.015, "BSDF MC mean too high at r=\(r): \(mean)")
        }

        // White-furnace sphere: MS-GGX on removes high-roughness darkening compared to off.
        let settings = try RenderSettings(width: 24, height: 24)
        let cpu = RayRenderer()
        let mOff = Material(color: white, metallic: 1, roughness: 0.95)
        let mOn = Material(color: white, metallic: 1, roughness: 0.95, energyCompensation: true)
        let sOff = try Self.uniformScene([Draw(mesh: Self.sphere, material: mOff, offset: .zero, scale: V3(repeating: 0.65))])
        let sOn = try Self.uniformScene([Draw(mesh: Self.sphere, material: mOn, offset: .zero, scale: V3(repeating: 0.65))])
        let cOff = Self.diskMean(try cpu.render(sOff, settings: settings, samples: 64, bounces: 4))
        let cOn = Self.diskMean(try cpu.render(sOn, settings: settings, samples: 64, bounces: 4))
        XCTAssertFalse(cOff.anyBad || cOn.anyBad)
        XCTAssertLessThan(cOff.mean.x, 0.65, "Single-scattering rough metal darkens: \(cOff.mean.x)")
        XCTAssertGreaterThan(cOn.mean.x, 0.96, "MS-GGX rough metal recovers energy: \(cOn.mean.x)")
        XCTAssertLessThanOrEqual(cOn.mean.x, 1.02, "MS-GGX must not gain energy: \(cOn.mean.x)")

        #if os(macOS)
        let gpu = try metalRay()
        let gOff = Self.diskMean(try gpu.render(sOff, settings: settings, samples: 128, bounces: 4))
        let gOn = Self.diskMean(try gpu.render(sOn, settings: settings, samples: 128, bounces: 4))
        XCTAssertFalse(gOff.anyBad || gOn.anyBad)
        XCTAssertLessThan(gOff.mean.x, 0.65)
        XCTAssertGreaterThan(gOn.mean.x, 0.97)
        XCTAssertLessThanOrEqual(gOn.mean.x, 1.015)

        let mr = try MetalRenderer()
        let rOff = Self.diskMean(try mr.render(sOff, settings: settings))
        let rOn = Self.diskMean(try mr.render(sOn, settings: settings))
        XCTAssertFalse(rOff.anyBad || rOn.anyBad)
        XCTAssertGreaterThan(rOn.mean.x, rOff.mean.x + 0.15, "Metal raster MS-GGX should brighten rough metal")
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, *), DirectMetalRenderer.isSupported {
            let dmr = try DirectMetalRenderer()
            let dOn = Self.diskMean(try dmr.render(sOn, settings: settings))
            XCTAssertFalse(dOn.anyBad)
            XCTAssertEqual(dOn.mean.x, rOn.mean.x, accuracy: 0.05)
        }
        #endif
        #endif
    }

    // MARK: 4. Anisotropy lobe & rotation & degenerate tangent

    func testAnisotropyLobeRotationAndDegenerateTangent() throws {
        let n = V3(0, 0, 1)
        let v = n
        let uv = SoftwareUV(uv: V2(0.5, 0.5), dx: .zero, dy: .zero)
        let lx = normalized(V3(0.45, 0, 0.89))
        let ly = normalized(V3(0, 0.45, 0.89))

        func eval(rot: Float, tangent: V3) -> (Float, Float) {
            let mat = Material(color: V3(repeating: 1), metallic: 1, roughness: 0.35,
                               anisotropy: 0.9, anisotropyRotation: rot)
            var surf = SoftwareSurface(mat, n, uv)
            surf.tangent = tangent
            let bsdf = PrincipledBSDF(surf, params: surf.principled!, view: v, face: n, frontFace: true)
            return (bsdf.evaluate(lx).factor.x, bsdf.evaluate(ly).factor.x)
        }

        let (x0, y0) = eval(rot: 0, tangent: V3(1, 0, 0))
        let (x90, y90) = eval(rot: 0.25, tangent: V3(1, 0, 0))
        // ax > ay, so grazing highlight stretches along X at rot=0, and flips to Y at rot=0.25 turns (90 deg).
        XCTAssertGreaterThan(x0, y0 * 4, "rot=0 should stretch highlight along tangent X: x=\(x0) y=\(y0)")
        XCTAssertEqual(x90, y0, accuracy: 1e-4, "0.25-turn rotation should swap X/Y response")
        XCTAssertEqual(y90, x0, accuracy: 1e-4)

        // Degenerate zero tangent and parallel tangent produce valid orthonormal frames.
        for badT in [V3.zero, n, -n] {
            let f = PrincipledMath.tangentFrame(normal: n, tangent: badT, rotation: 0.1)
            XCTAssertTrue(f.x.x.isFinite && f.y.y.isFinite && f.z.z.isFinite)
            XCTAssertEqual(length(f.x), 1, accuracy: 1e-5)
            XCTAssertEqual(length(f.y), 1, accuracy: 1e-5)
            XCTAssertEqual(abs(dot(f.x, f.z)), 0, accuracy: 1e-5)
            XCTAssertEqual(abs(dot(f.x, f.y)), 0, accuracy: 1e-5)
        }

        // Render an anisotropic sphere with off-axis sun across CPU PT, Metal PT, Metal raster, Software.
        let mAniso = Material(color: V3(0.85, 0.85, 0.88), metallic: 1, roughness: 0.3, anisotropy: 0.9, anisotropyRotation: 0)
        let mRot = Material(color: V3(0.85, 0.85, 0.88), metallic: 1, roughness: 0.3, anisotropy: 0.9, anisotropyRotation: 0.25)
        let quad = Self.quadMesh(half: 0.9)
        var s0 = try Self.uniformScene([Draw(mesh: quad, material: mAniso, offset: .zero, scale: V3(repeating: 1))],
                                       sky: V3(0.02, 0.02, 0.02), eye: D3(0, 0, 2.5))
        s0.sunDirection = lx
        s0.sunColor = V3(8, 8, 8)
        var s1 = try Self.uniformScene([Draw(mesh: quad, material: mRot, offset: .zero, scale: V3(repeating: 1))],
                                       sky: V3(0.02, 0.02, 0.02), eye: D3(0, 0, 2.5))
        s1.sunDirection = lx
        s1.sunColor = V3(8, 8, 8)
        let settings = try RenderSettings(width: 24, height: 24)
        let sw = SoftwareRenderer()
        let sw0 = Self.rectMean(sw.render(s0, settings: settings), x0: 0.3, x1: 0.7, y0: 0.3, y1: 0.7).mean.x
        let sw1 = Self.rectMean(sw.render(s1, settings: settings), x0: 0.3, x1: 0.7, y0: 0.3, y1: 0.7).mean.x
        XCTAssertGreaterThan(sw0, sw1 * 2, "SW aniso rotation: \(sw0) vs \(sw1)")
        #if os(macOS)
        let mr = try MetalRenderer()
        let mr0 = Self.rectMean(try mr.render(s0, settings: settings), x0: 0.3, x1: 0.7, y0: 0.3, y1: 0.7).mean.x
        let mr1 = Self.rectMean(try mr.render(s1, settings: settings), x0: 0.3, x1: 0.7, y0: 0.3, y1: 0.7).mean.x
        XCTAssertGreaterThan(mr0, mr1 * 2, "Metal raster aniso rotation: \(mr0) vs \(mr1)")
        let gpu = try metalRay()
        let g0 = Self.rectMean(try gpu.render(s0, settings: settings, samples: 16, bounces: 2), x0: 0.3, x1: 0.7, y0: 0.3, y1: 0.7).mean.x
        let g1 = Self.rectMean(try gpu.render(s1, settings: settings, samples: 16, bounces: 2), x0: 0.3, x1: 0.7, y0: 0.3, y1: 0.7).mean.x
        XCTAssertGreaterThan(g0, g1 * 2, "Metal PT aniso rotation: \(g0) vs \(g1)")
        #endif
    }

    // MARK: 5. Four per-channel maps across all four renderers

    func testPerChannelMapsAcrossRenderers() throws {
        let split = try Self.splitMap()
        let quad = Self.quadMesh(half: 0.9)
        let backdrop = Draw(mesh: Self.quadMesh(half: 4),
                            material: Material(color: .zero, roughness: 1, emission: V3(1, 0.2, 0.1)),
                            offset: V3(0, 0, -1.5), scale: V3(repeating: 1))
        let settings = try RenderSettings(width: 40, height: 24)
        let cpu = RayRenderer()
        let sw = SoftwareRenderer()
        #if os(macOS)
        let gpu = try metalRay()
        let mr = try MetalRenderer()
        #endif

        // Helper: check right half (map == 1) differs clearly from left half (map == 0).
        func checkSplit(_ label: String, _ mat: Material, sun: V3 = normalized(V3(0, 0, 1)),
                        eye: D3 = D3(0, 0, 2.5), sky: V3 = V3(0.05, 0.05, 0.05),
                        withBackdrop: Bool = false, checkSW: Bool = true,
                        checkMetalRaster: Bool = true) throws {
            var draws = [Draw(mesh: quad, material: mat, offset: .zero, scale: V3(repeating: 1))]
            if withBackdrop { draws.insert(backdrop, at: 0) }
            var scene = try Self.uniformScene(draws, sky: sky, eye: eye, target: .zero)
            scene.sunDirection = sun
            scene.sunColor = V3(6, 6, 6)

            func assertDiff(_ backend: String, _ frame: HDRFrame) {
                let l = Self.rectMean(frame, x0: 0.2, x1: 0.42, y0: 0.25, y1: 0.75)
                let r = Self.rectMean(frame, x0: 0.58, x1: 0.8, y0: 0.25, y1: 0.75)
                XCTAssertFalse(l.anyBad || r.anyBad, "\(label) \(backend) NaN/Inf")
                let d = abs(r.mean - l.mean).max()
                XCTAssertGreaterThan(d, 0.05, "\(label) \(backend) left=\(l.mean) right=\(r.mean)")
            }

            assertDiff("CPU-PT", try cpu.render(scene, settings: settings, samples: 16, bounces: 4))
            if checkSW { assertDiff("SW", sw.render(scene, settings: settings)) }
            #if os(macOS)
            assertDiff("Metal-PT", try gpu.render(scene, settings: settings, samples: 16, bounces: 4))
            if checkMetalRaster { assertDiff("Metal-Raster", try mr.render(scene, settings: settings)) }
            #endif
        }

        // clearcoatMap: dark matte base with bright smooth clearcoat on right half.
        let coatMat = Material(color: V3(0.02, 0.02, 0.02), roughness: 0.9, specular: 0,
                               clearcoat: 1, clearcoatRoughness: 0.08, clearcoatMap: split)
        try checkSplit("clearcoatMap", coatMat, sun: normalized(V3(0.05, 0.05, 0.99)))

        // sheenMap: grazing view catches sheen on right half.
        let sheenMat = Material(color: V3(0.02, 0.02, 0.02), roughness: 0.9, specular: 0,
                                sheen: 1, sheenRoughness: 0.35, sheenTint: V3(0.95, 0.7, 1.0), sheenMap: split)
        try checkSplit("sheenMap", sheenMat, sun: normalized(V3(0.0, 0.65, 0.75)), eye: D3(0, 1.8, 1.8), sky: V3(0.4, 0.4, 0.4))

        // transmissionMap: right half transmits red backdrop (thin-walled so no total internal reflection).
        let transMat = Material(color: V3(0.95, 0.95, 0.95), roughness: 0.05, ior: 1.45,
                                transmission: 1, thinWalled: true, transmissionMap: split)
        try checkSplit("transmissionMap", transMat, sky: V3(0.1, 0.1, 0.1), withBackdrop: true, checkSW: false, checkMetalRaster: false)
        // Also verify shadow pass respects transmissionMap.
        let sp0 = PrincipledMath.shadowPass(material: transMat, cosTheta: 1, scale: V3(repeating: 1), uv: V2(0.1, 0.5))
        let sp1 = PrincipledMath.shadowPass(material: transMat, cosTheta: 1, scale: V3(repeating: 1), uv: V2(0.9, 0.5))
        XCTAssertLessThan(sp0.x, 0.05)
        XCTAssertGreaterThan(sp1.x, 0.8)

        // opacityMap: left half transparent (shows backdrop), right half opaque blue.
        let opacMat = Material(color: V3(0.05, 0.1, 0.8), roughness: 0.8, opacity: 1, opacityMap: split)
        try checkSplit("opacityMap", opacMat, sky: V3(0.1, 0.1, 0.1), withBackdrop: true)

        // opacityMap multiplies scalar opacity cleanly.
        let halfOpac = Material(color: V3(repeating: 0.5), roughness: 0.5, opacity: 0.5, opacityMap: split)
        let pLeft = PrincipledParams(halfOpac, ormRoughness: 1, uv: SoftwareUV(uv: V2(0.1, 0.5), dx: .zero, dy: .zero))
        let pRight = PrincipledParams(halfOpac, ormRoughness: 1, uv: SoftwareUV(uv: V2(0.9, 0.5), dx: .zero, dy: .zero))
        XCTAssertEqual(pLeft?.opacity ?? -1, 0, accuracy: 1e-5)
        XCTAssertEqual(pRight?.opacity ?? -1, 0.5, accuracy: 1e-5)
    }

    // MARK: 6. glTF import (KHR_materials_anisotropy + 4 map channels)

    func testGLTFImportAnisotropyAndMaps() throws {
        let coatPNG = HDRFrame.png(width: 2, height: 2, components: 4, bytes: [
            255, 0, 0, 255, 0, 0, 0, 255, 255, 0, 0, 255, 0, 0, 0, 255,
        ])
        let sheenPNG = HDRFrame.png(width: 2, height: 2, components: 4, bytes: [
            200, 100, 50, 255, 200, 100, 50, 255, 0, 0, 0, 255, 0, 0, 0, 255,
        ])
        let transPNG = HDRFrame.png(width: 2, height: 2, components: 4, bytes: [
            128, 0, 0, 255, 128, 0, 0, 255, 128, 0, 0, 255, 128, 0, 0, 255,
        ])
        let basePNG = HDRFrame.png(width: 2, height: 2, components: 4, bytes: [
            255, 255, 255, 255, 255, 255, 255, 64, 255, 255, 255, 255, 255, 255, 255, 64,
        ])

        var bin = Data()
        var views: [[String: Any]] = []
        func addView(_ d: Data) -> Int {
            while !bin.count.isMultiple(of: 4) { bin.append(0) }
            views.append(["buffer": 0, "byteOffset": bin.count, "byteLength": d.count])
            bin.append(d)
            return views.count - 1
        }
        let pos: [Float] = [0, 0, 0, 1, 0, 0, 0, 1, 0]
        let uv: [Float] = [0, 0, 1, 0, 0, 1]
        let posView = addView(pos.withUnsafeBytes { Data($0) })
        let uvView = addView(uv.withUnsafeBytes { Data($0) })
        let imgViews = [coatPNG, sheenPNG, transPNG, basePNG].map(addView)
        let rotRad = Double.pi * 0.5 // 0.25 turn
        let doc: [String: Any] = [
            "asset": ["version": "2.0"],
            "scene": 0,
            "scenes": [["nodes": [0]]],
            "nodes": [["name": "BrushedPanel", "mesh": 0]],
            "buffers": [["byteLength": bin.count, "uri": "data:application/octet-stream;base64," + bin.base64EncodedString()]],
            "bufferViews": views,
            "accessors": [
                ["bufferView": posView, "componentType": 5126, "count": 3, "type": "VEC3"],
                ["bufferView": uvView, "componentType": 5126, "count": 3, "type": "VEC2"],
            ],
            "images": imgViews.map { ["bufferView": $0, "mimeType": "image/png"] },
            "textures": (0..<4).map { ["source": $0] },
            "materials": [[
                "name": "Brushed",
                "alphaMode": "BLEND",
                "pbrMetallicRoughness": [
                    "baseColorTexture": ["index": 3],
                    "metallicFactor": 1.0,
                    "roughnessFactor": 0.3,
                ],
                "extensions": [
                    "KHR_materials_anisotropy": ["anisotropyStrength": 0.8, "anisotropyRotation": rotRad],
                    "KHR_materials_clearcoat": ["clearcoatFactor": 0.9, "clearcoatTexture": ["index": 0]],
                    "KHR_materials_sheen": ["sheenColorFactor": [1, 1, 1], "sheenColorTexture": ["index": 1]],
                    "KHR_materials_transmission": ["transmissionFactor": 0.5, "transmissionTexture": ["index": 2]],
                ],
            ]],
            "meshes": [["primitives": [["attributes": ["POSITION": 0, "TEXCOORD_0": 1], "material": 0]]]],
        ]
        let data = try JSONSerialization.data(withJSONObject: doc)
        let model = try Model(data: data, baseURL: FileManager.default.temporaryDirectory)
        let part = try XCTUnwrap(model.parts.first)
        XCTAssertEqual(part.nodeName, "BrushedPanel")
        let m = part.material
        XCTAssertEqual(m.anisotropy ?? -1, 0.8, accuracy: 1e-5)
        XCTAssertEqual(m.anisotropyRotation ?? -1, 0.25, accuracy: 1e-5)
        XCTAssertNotNil(m.clearcoatMap)
        XCTAssertNotNil(m.sheenMap)
        XCTAssertNotNil(m.transmissionMap)
        XCTAssertNotNil(m.opacityMap)
    }

    // MARK: 7. Fuzz NaN/Inf-freedom

    func testNewParametersNeverProduceNaNOrInf() throws {
        var state: UInt64 = 0xfeed_face_cafe_babe
        func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(state >> 40) * (1 / 16777216.0)
        }
        let split = try Self.splitMap(width: 8, height: 8)
        let cpu = RayRenderer()
        let sw = SoftwareRenderer()
        #if os(macOS)
        let gpu = try metalRay()
        let mr = try MetalRenderer()
        #endif
        let settings = try RenderSettings(width: 8, height: 8)
        for i in 0..<8 {
            let m = Material(
                color: V3(next(), next(), next()),
                metallic: next(),
                roughness: i == 0 ? 0 : next(),
                clearcoat: i == 1 ? 1 : next(),
                sheen: next(),
                transmission: next() > 0.6 ? next() : 0,
                opacity: i == 2 ? 0 : 0.2 + 0.8 * next(),
                anisotropy: i == 3 ? 1 : next(),
                anisotropyRotation: next(),
                energyCompensation: i % 2 == 0,
                clearcoatMap: next() > 0.5 ? split : nil,
                sheenMap: next() > 0.5 ? split : nil,
                transmissionMap: next() > 0.5 ? split : nil,
                opacityMap: next() > 0.5 ? split : nil
            )
            var scene = try Self.uniformScene([Draw(mesh: Self.sphere, material: m, offset: .zero, scale: V3(repeating: 0.6))],
                                              sky: V3(0.6, 0.7, 0.8))
            scene.sunDirection = normalized(V3(0.4, 0.8, 0.5))
            scene.sunColor = V3(3, 3, 3)
            XCTAssertFalse(Self.rectMean(try cpu.render(scene, settings: settings, samples: 4, bounces: 3), x0: 0, x1: 1, y0: 0, y1: 1).anyBad)
            XCTAssertFalse(Self.rectMean(sw.render(scene, settings: settings), x0: 0, x1: 1, y0: 0, y1: 1).anyBad)
            #if os(macOS)
            XCTAssertFalse(Self.rectMean(try gpu.render(scene, settings: settings, samples: 4, bounces: 3), x0: 0, x1: 1, y0: 0, y1: 1).anyBad)
            XCTAssertFalse(Self.rectMean(try mr.render(scene, settings: settings), x0: 0, x1: 1, y0: 0, y1: 1).anyBad)
            #endif
        }
    }

    // MARK: 8. Env-gated PNG showcase & release speed measurement

    func testRenderLane5ShowcaseAndMeasureSpeed() throws {
        guard let outPath = ProcessInfo.processInfo.environment["MERIDIAN_LANE5_PNG_DIR"], !outPath.isEmpty else {
            throw XCTSkip("Set MERIDIAN_LANE5_PNG_DIR to render visual verification PNGs")
        }
        let dir = URL(fileURLWithPath: outPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        func write(_ frame: HDRFrame, _ settings: RenderSettings, _ name: String) throws {
            let url = dir.appendingPathComponent(name)
            try frame.png(settings: settings).write(to: url)
            print("LANE5_PNG \(url.path)")
        }

        let wide = try RenderSettings(width: 640, height: 220)
        let floor = Draw(mesh: .cube(), material: Material(color: V3(0.22, 0.23, 0.25), roughness: 0.75),
                         offset: V3(0, -0.78, 0), scale: V3(14, 0.2, 10))
        let cpu = RayRenderer()
        #if os(macOS)
        let gpu = try? metalRay()
        #endif

        // 1. Anisotropic brushed-metal sweep (0.0 -> 1.0, plus rotated 0.25 turn).
        var anisoDraws = [floor]
        let anisoSpecs: [(Float, Float)] = [(0.0, 0), (0.35, 0), (0.7, 0), (0.95, 0), (0.95, 0.25)]
        for (i, spec) in anisoSpecs.enumerated() {
            let x = (Float(i) - 2) * 1.45
            let m = Material(color: V3(0.88, 0.84, 0.78), metallic: 1, roughness: 0.32,
                             anisotropy: spec.0, anisotropyRotation: spec.1, energyCompensation: true)
            anisoDraws.append(Draw(mesh: Self.sphere, material: m, offset: V3(x, 0, 0), scale: V3(repeating: 0.62)))
        }
        var anisoScene = try Self.uniformScene(anisoDraws, sky: V3(0.18, 0.2, 0.24),
                                               eye: D3(0, 1.3, 6.4), target: D3(0, -0.05, 0), fovY: 0.42)
        anisoScene.sunDirection = normalized(V3(0.35, 0.78, 0.52))
        anisoScene.sunColor = V3(5.5, 5.2, 4.8)
        let t0 = ContinuousClock.now
        let anisoFrame: HDRFrame
        #if os(macOS)
        if let gpu {
            anisoFrame = try gpu.render(anisoScene, settings: wide, samples: 64, bounces: 4)
        } else {
            anisoFrame = try cpu.render(anisoScene, settings: wide, samples: 32, bounces: 4)
        }
        #else
        anisoFrame = try cpu.render(anisoScene, settings: wide, samples: 32, bounces: 4)
        #endif
        let anisoMs = t0.duration(to: .now).components
        print("LANE5_SPEED aniso_640x220_64spp \(Double(anisoMs.seconds) * 1000 + Double(anisoMs.attoseconds) * 1e-15) ms")
        try write(anisoFrame, wide, "01-anisotropy-sweep.png")

        // 2. MS-GGX off (top row) vs on (bottom row) white-furnace roughness sweep (0.2, 0.45, 0.7, 0.95).
        let grid = try RenderSettings(width: 560, height: 300)
        var msDraws: [Draw] = []
        for (row, on) in [false, true].enumerated() {
            let y: Float = row == 0 ? 0.72 : -0.72
            for (col, r) in [Float(0.2), 0.45, 0.7, 0.95].enumerated() {
                let x = (Float(col) - 1.5) * 1.4
                let m = Material(color: V3(repeating: 0.92), metallic: 1, roughness: r, energyCompensation: on)
                msDraws.append(Draw(mesh: Self.sphere, material: m, offset: V3(x, y, 0), scale: V3(repeating: 0.56)))
            }
        }
        let msScene = try Self.uniformScene(msDraws, sky: V3(0.45, 0.45, 0.45),
                                            eye: D3(0, 0, 6.2), target: .zero, fovY: 0.5)
        let msFrame: HDRFrame
        #if os(macOS)
        msFrame = try (gpu?.render(msScene, settings: grid, samples: 64, bounces: 4))
            ?? cpu.render(msScene, settings: grid, samples: 32, bounces: 4)
        #else
        msFrame = try cpu.render(msScene, settings: grid, samples: 32, bounces: 4)
        #endif
        try write(msFrame, grid, "02-msggx-off-vs-on.png")

        // 3. 4-map test spheres (clearcoat, sheen, transmission, opacity) with stripe map.
        var stripes = [V4](repeating: V4(0, 0, 0, 1), count: 128 * 128)
        for y in 0..<128 {
            for x in 0..<128 {
                let v: Float = ((x / 16) + (y / 16)) % 2 == 0 ? 1 : 0
                stripes[y * 128 + x] = V4(v, v, v, 1)
            }
        }
        let checkerMap = try Texture2D(width: 128, height: 128, pixels: stripes)
        var mapDraws = [floor]
        let mapMats: [Material] = [
            Material(color: V3(0.08, 0.09, 0.14), roughness: 0.85, clearcoat: 1, clearcoatRoughness: 0.03, clearcoatMap: checkerMap),
            Material(color: V3(0.09, 0.04, 0.12), roughness: 0.88, sheen: 1, sheenRoughness: 0.3, sheenTint: V3(0.95, 0.72, 1.0), sheenMap: checkerMap),
            Material(color: V3(0.35, 0.9, 0.75), roughness: 0.05, ior: 1.5, transmission: 1, thinWalled: true, transmissionMap: checkerMap),
            Material(color: V3(0.85, 0.42, 0.18), roughness: 0.45, opacity: 1, opacityMap: checkerMap),
        ]
        for (i, m) in mapMats.enumerated() {
            let x = (Float(i) - 1.5) * 1.5
            mapDraws.append(Draw(mesh: Self.sphere, material: m, offset: V3(x, 0, 0), scale: V3(repeating: 0.6)))
        }
        var mapScene = try Self.uniformScene(mapDraws, sky: V3(0.45, 0.55, 0.72),
                                             eye: D3(0, 1.0, 5.6), target: D3(0, -0.05, 0), fovY: 0.44)
        mapScene.sunDirection = normalized(V3(0.5, 0.75, 0.45))
        mapScene.sunColor = V3(4.5, 4.3, 4.0)
        let mapFrame: HDRFrame
        #if os(macOS)
        mapFrame = try (gpu?.render(mapScene, settings: wide, samples: 64, bounces: 6))
            ?? cpu.render(mapScene, settings: wide, samples: 32, bounces: 6)
        #else
        mapFrame = try cpu.render(mapScene, settings: wide, samples: 32, bounces: 6)
        #endif
        try write(mapFrame, wide, "03-four-maps.png")

        // 4. Spun vase & extruded-along-path curved/twisted/tapered tube.
        let vasePts: [V3] = [
            V3(0.08, -0.6, 0), V3(0.34, -0.6, 0), V3(0.48, -0.25, 0),
            V3(0.22, 0.18, 0), V3(0.32, 0.55, 0), V3(0.26, 0.6, 0),
            V3(0.16, 0.18, 0), V3(0.4, -0.25, 0), V3(0.28, -0.52, 0), V3(0.08, -0.52, 0),
        ]
        var vaseFaces: [[Int]] = []
        vaseFaces.append(Array(0..<vasePts.count))
        let vaseProfile = try PolyMesh(positions: vasePts, faces: vaseFaces)
        var spinEdit = PolyEdit(kind: "spin")
        spinEdit.modifier.steps = 40
        spinEdit.angle = 2 * .pi
        spinEdit.modifier.autoMerge = true
        let ts0 = ContinuousClock.now
        let vase = try vaseProfile.applying(spinEdit)
        let ts = ts0.duration(to: .now).components
        print("LANE5_SPEED spin_40steps \(Double(ts.seconds) * 1000 + Double(ts.attoseconds) * 1e-15) ms faces=\(vase.faceCount)")

        let cap = try PolyMesh(positions: [
            V3(-0.18, 0, -0.18), V3(0.18, 0, -0.18), V3(0.18, 0, 0.18), V3(-0.18, 0, 0.18),
        ], faces: [[0, 1, 2, 3]])
        let curve = CurveShape(splines: [Spline(points: [
            SplinePoint(V3(0, -0.6, 0)), SplinePoint(V3(0.35, -0.15, 0.25)),
            SplinePoint(V3(-0.25, 0.3, 0.15)), SplinePoint(V3(0.15, 0.68, -0.2)),
        ])], bevel: CurveBevel(radius: 0.01))
        var pathEdit = PolyEdit(kind: "extrudeAlongPath")
        pathEdit.modifier.curve = "ribbon"
        pathEdit.modifier.steps = 36
        pathEdit.modifier.twist = .pi * 1.5
        pathEdit.modifier.taper = 0.45
        let te0 = ContinuousClock.now
        var pathInputs = PolyModifierInputs()
        pathInputs.curves = ["ribbon": curve]
        let tube = try cap.applying(pathEdit, inputs: pathInputs)
        let te = te0.duration(to: .now).components
        print("LANE5_SPEED extrudeAlongPath_36steps \(Double(te.seconds) * 1000 + Double(te.attoseconds) * 1e-15) ms faces=\(tube.faceCount)")

        let pair = try RenderSettings(width: 560, height: 320)
        let polyDraws = [
            floor,
            Draw(mesh: try vase.mesh(), material: Material(color: V3(0.55, 0.24, 0.14), roughness: 0.36, clearcoat: 0.55),
                 offset: V3(-0.95, -0.06, 0), scale: V3(repeating: 1)),
            Draw(mesh: try tube.mesh(), material: Material(color: V3(0.18, 0.42, 0.68), metallic: 0.35, roughness: 0.32),
                 offset: V3(0.95, -0.58, 0), scale: V3(repeating: 1)),
        ]
        var polyScene = try Self.uniformScene(polyDraws, sky: V3(0.24, 0.28, 0.34),
                                              eye: D3(0, 0.75, 4.1), target: D3(0, 0.02, 0), fovY: 0.48)
        polyScene.sunDirection = normalized(V3(0.7, 0.55, 0.45))
        polyScene.sunColor = V3(2.2, 2.1, 2.0)
        let polyFrame: HDRFrame
        #if os(macOS)
        polyFrame = try (gpu?.render(polyScene, settings: pair, samples: 48, bounces: 4))
            ?? cpu.render(polyScene, settings: pair, samples: 24, bounces: 4)
        #else
        polyFrame = try cpu.render(polyScene, settings: pair, samples: 24, bounces: 4)
        #endif
        try write(polyFrame, pair, "04-spin-vase-and-extrude-tube.png")

        // 5. Sculpt flattenFacets (noisy vs faceted) & cloth brush (clean vs draped).
        var noisy = try Sculpt(SculptFixtures.ball(28, radius: 0.62))
        try noisy.apply(SculptFilter(.noise, distance: 0.055, size: 0.24, octaves: 2, seed: 11))
        var faceted = noisy
        let tf0 = ContinuousClock.now
        try faceted.apply(SculptFilter(.flattenFacets, strength: 1, count: 10))
        let tf = tf0.duration(to: .now).components
        print("LANE5_SPEED flattenFacets_10passes_\(noisy.vertexCount)v \(Double(tf.seconds) * 1000 + Double(tf.attoseconds) * 1e-15) ms")
        try faceted.apply(SculptFilter(.flattenFacets, strength: 1, count: 12))

        var cloth = try Sculpt(SculptFixtures.ball(28, radius: 0.62))
        let dragSamples = SculptFixtures.arc(V3(0, 0.25, 0.96), V3(0, -0.96, 0.25), from: -0.28, to: 0.55, radius: 0.62, count: 10)
        var clothStroke = SculptStroke(.cloth, BrushStroke(samples: dragSamples, radius: 0.34, strength: 0.9))
        clothStroke.pinch = 0.65
        let tc0 = ContinuousClock.now
        try cloth.apply(clothStroke)
        let tc = tc0.duration(to: .now).components
        print("LANE5_SPEED clothBrush_10samples_\(cloth.vertexCount)v \(Double(tc.seconds) * 1000 + Double(tc.attoseconds) * 1e-15) ms")
        let drag2 = SculptFixtures.arc(V3(0.45, 0.2, 0.87), V3(-0.3, -0.85, 0.42), from: -0.15, to: 0.45, radius: 0.62, count: 8)
        var clothStroke2 = SculptStroke(.cloth, BrushStroke(samples: drag2, radius: 0.28, strength: 0.85))
        clothStroke2.pinch = 0.6
        try cloth.apply(clothStroke2)

        let clay = Material(color: V3(0.36, 0.28, 0.24), roughness: 0.62)
        let sculptDraws = [
            floor,
            Draw(mesh: noisy.mesh(), material: clay, offset: V3(-1.55, 0, 0), scale: V3(repeating: 1)),
            Draw(mesh: faceted.mesh(), material: clay, offset: V3(0, 0, 0), scale: V3(repeating: 1)),
            Draw(mesh: cloth.mesh(), material: Material(color: V3(0.28, 0.22, 0.36), roughness: 0.72, sheen: 0.5),
                 offset: V3(1.55, 0, 0), scale: V3(repeating: 1)),
        ]
        var sculptScene = try Self.uniformScene(sculptDraws, sky: V3(0.18, 0.20, 0.24),
                                                eye: D3(0, 0.55, 4.9), target: D3(0, -0.05, 0), fovY: 0.45)
        sculptScene.sunDirection = normalized(V3(0.85, 0.35, 0.35))
        sculptScene.sunColor = V3(2.1, 2.0, 1.9)
        let sculptFrame: HDRFrame
        #if os(macOS)
        sculptFrame = try (gpu?.render(sculptScene, settings: wide, samples: 48, bounces: 3))
            ?? cpu.render(sculptScene, settings: wide, samples: 24, bounces: 3)
        #else
        sculptFrame = try cpu.render(sculptScene, settings: wide, samples: 24, bounces: 3)
        #endif
        try write(sculptFrame, wide, "05-sculpt-flatten-and-cloth.png")
    }
}
