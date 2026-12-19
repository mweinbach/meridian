import Foundation
import XCTest
@testable import Meridian

final class CompositorTests: XCTestCase {
    private func makeFrame(width: Int, height: Int, _ pixel: (Int, Int) -> V3) -> HDRFrame {
        var pixels = [V3](repeating: .zero, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                pixels[y * width + x] = pixel(x, y)
            }
        }
        return HDRFrame(width: width, height: height, pixels: pixels)
    }

    private func bitEqual(_ a: HDRFrame, _ b: HDRFrame) -> Bool {
        guard a.width == b.width && a.height == b.height && a.pixels.count == b.pixels.count else { return false }
        for (p, q) in zip(a.pixels, b.pixels) {
            if p.x.bitPattern != q.x.bitPattern || p.y.bitPattern != q.y.bitPattern || p.z.bitPattern != q.z.bitPattern {
                return false
            }
        }
        return true
    }

    // MARK: - AgX View Transform

    func testAgXNeutralityMonotonicityAndHighlightDesaturation() throws {
        for transform in [DisplayTransform.agx, .agxPunchy] {
            var prevLuma: Float = -1
            for i in 0...500 {
                let v: Float = i == 0 ? 0 : powf(2, -12 + Float(i) * (20.0 / 500.0))
                let enc = transform.encode(V3(repeating: v))
                XCTAssertTrue(enc.x.isFinite && enc.y.isFinite && enc.z.isFinite)
                XCTAssertGreaterThanOrEqual(enc.x, 0)
                XCTAssertLessThanOrEqual(enc.x, 1)
                XCTAssertLessThan(abs(enc.x - enc.y), 1e-4, "\(transform) neutral R-G drift at \(v)")
                XCTAssertLessThan(abs(enc.y - enc.z), 1e-4, "\(transform) neutral G-B drift at \(v)")
                let luma = 0.2126 * enc.x + 0.7152 * enc.y + 0.0722 * enc.z
                XCTAssertGreaterThanOrEqual(luma, prevLuma - 1e-5, "\(transform) monotonicity at \(v)")
                prevLuma = luma
            }
            // Black and NaN/negative map cleanly to 0.
            let bad = transform.encode(V3(.nan, -5, 0))
            XCTAssertEqual(bad, .zero)
            // Infinity clamps cleanly <= 1 without NaN.
            let inf = transform.encode(V3(repeating: .infinity))
            XCTAssertTrue(inf.x.isFinite && inf.x > 0.99 && inf.x <= 1)
            // Middle gray 0.18 lands in expected sRGB range without double gamma.
            let mid = transform.encode(V3(repeating: 0.18))
            if transform == .agx {
                XCTAssertEqual(mid.x, 0.50, accuracy: 0.02)
            } else {
                XCTAssertEqual(mid.x, 0.39, accuracy: 0.03)
                XCTAssertLessThan(mid.x, DisplayTransform.agx.encode(V3(repeating: 0.18)).x)
            }
        }

        // Bright saturated primaries desaturate smoothly toward white under AgX, unlike filmic.
        let intensities: [Float] = [0.5, 2, 8, 32, 128]
        for primary in [V3(1, 0, 0), V3(0, 1, 0), V3(0, 0, 1)] {
            var prevSat: Float = 2
            for e in intensities {
                let agx = DisplayTransform.agx.encode(primary * e)
                let hi = max(agx.x, max(agx.y, agx.z))
                let lo = min(agx.x, min(agx.y, agx.z))
                let sat = hi > 0 ? (hi - lo) / hi : 0
                XCTAssertLessThan(sat, prevSat, "AgX saturation should decrease for \(primary) at \(e)")
                prevSat = sat
            }
            XCTAssertLessThan(prevSat, 0.1, "AgX primary at 128 should approach white")
            let film = DisplayTransform.filmic.encode(primary * 128)
            XCTAssertEqual(min(film.x, min(film.y, film.z)), 0, "Filmic keeps zero channels at 0")
        }
    }

    // MARK: - Identity & Determinism

    func testIdentityDisabledAndNilGradeAreBitIdentical() throws {
        let frame = makeFrame(width: 24, height: 16) { x, y in
            V3(Float(x) * 0.13 + 0.01, Float(y) * 0.21, Float(x + y) * 0.07)
        }
        let empty = CompositeStack()
        XCTAssertTrue(bitEqual(try Compositor.apply(empty, to: frame), frame))

        let disabled = CompositeStack(
            enabled: false,
            transform: .agxPunchy,
            exposure: 3.5,
            layers: [
                CompositeLayer(kind: .exposure(ExposureGrade(stops: 5))),
                CompositeLayer(kind: .mist(MistGrade(intensity: 1))), // Would fail for missing depth if enabled
                CompositeLayer(kind: .lut3d(LUT3DGrade(path: "missing.cube")))
            ]
        )
        XCTAssertTrue(bitEqual(try Compositor.apply(disabled, to: frame), frame))

        let identityStack = CompositeStack(layers: [
            CompositeLayer(kind: .exposure(ExposureGrade(stops: 0, temperature: 0, tint: 0))),
            CompositeLayer(kind: .cdl(CDLGrade(slope: V3(1, 1, 1), offset: .zero, power: V3(1, 1, 1), saturation: 1))),
            CompositeLayer(kind: .contrast(ContrastGrade(contrast: 1, pivot: 0.18))),
            CompositeLayer(kind: .hueSaturation(HueSaturationGrade(hue: 0, saturation: 1, value: 1))),
            CompositeLayer(kind: .curves(CurvesGrade(master: [[0, 0], [1, 1]]))),
            CompositeLayer(kind: .glare(GlareGrade(mix: 0))),
            CompositeLayer(kind: .lens(LensGrade())),
            CompositeLayer(enabled: false, kind: .exposure(ExposureGrade(stops: 4))),
            CompositeLayer(opacity: 0, kind: .exposure(ExposureGrade(stops: 4)))
        ])
        XCTAssertTrue(bitEqual(try Compositor.apply(identityStack, to: frame), frame))

        // Nil grade keeps RenderSequence PNG output bit-identical.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "box", position: D3(0, 0, -4)))
        let settings = try RenderSettings(width: 64, height: 36)
        let rendered = SoftwareRenderer().render(game.frameScene(indirect: true, aspect: settings.renderAspect), settings: settings)
        let expectedPNG = HDRFrame.png(width: 64, height: 36, rgb: DisplayTransform.filmic.rgb8(rendered, settings: settings), compress: true)
        var item = RenderJobItem(output: "out.####.png")
        item.renderer = .software; item.width = 64; item.height = 36; item.ticks = 2; item.fps = 30
        _ = try RenderSequence.run(try item.plan(), game: game, ticks: 2, base: root, renderer: try FrameRenderer.portable(.software, samples: 1, bounces: 1))
        let actualPNG = try Data(contentsOf: root.appendingPathComponent("out.0001.png"))
        XCTAssertEqual(actualPNG, expectedPNG)
    }

    func testDeterminismAcrossRunsThreadsAndFrameIndex() throws {
        let frame = makeFrame(width: 96, height: 64) { x, y in
            let bright: Float = (x == 48 && y == 32) ? 18 : 0
            return V3(Float(x) / 95 + bright, Float(y) / 63 + bright * 0.5, 0.25)
        }
        let stack = CompositeStack(exposure: 0.2, layers: [
            CompositeLayer(kind: .exposure(ExposureGrade(stops: 0.1, temperature: 0.15, tint: -0.05))),
            CompositeLayer(kind: .cdl(CDLGrade(slope: V3(1.1, 1.0, 0.9), power: V3(1.05, 1.05, 1.05), saturation: 1.15))),
            CompositeLayer(kind: .curves(CurvesGrade(master: [[0, 0], [0.5, 0.56], [1, 1]]))),
            CompositeLayer(kind: .glare(GlareGrade(mode: .bloom, threshold: 1, softKnee: 0.4, mix: 0.3, radius: 14))),
            CompositeLayer(kind: .lens(LensGrade(vignette: 0.3, chromaticAberration: 2, sharpen: 0.4, grain: 0.2, grainSize: 1.5, grainSeed: 99)))
        ])
        let run1t = try Compositor.apply(stack, to: frame, frameIndex: 10, threads: 1)
        let run4t = try Compositor.apply(stack, to: frame, frameIndex: 10, threads: 4)
        let runDefault = try Compositor.apply(stack, to: frame, frameIndex: 10, threads: nil)
        XCTAssertTrue(bitEqual(run1t, run4t), "1 thread vs 4 threads must be bit-identical")
        XCTAssertTrue(bitEqual(run1t, runDefault), "1 thread vs default threads must be bit-identical")

        let nextFrame = try Compositor.apply(stack, to: frame, frameIndex: 11, threads: 1)
        XCTAssertFalse(bitEqual(run1t, nextFrame), "Grain must differ across frameIndex")
    }

    // MARK: - Nine Layer Operations

    func testExposureCDLContrastAndHueSaturationNumerically() throws {
        let frame = HDRFrame(width: 2, height: 1, pixels: [V3(0.25, 0.5, 1.0), V3(0.18, 0.18, 0.18)])

        // 1. Exposure: +1 EV doubles, temperature warms R > B preserving luminance.
        let expOut = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .exposure(ExposureGrade(stops: 1)))
        ]), to: frame)
        XCTAssertEqual(expOut.pixels[0].x, 0.5, accuracy: 1e-6)
        XCTAssertEqual(expOut.pixels[0].y, 1.0, accuracy: 1e-6)
        XCTAssertEqual(expOut.pixels[0].z, 2.0, accuracy: 1e-6)

        let warmOut = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .exposure(ExposureGrade(temperature: 0.6)))
        ]), to: frame)
        XCTAssertGreaterThan(warmOut.pixels[1].x, warmOut.pixels[1].z)
        let warmLuma = 0.2126 * warmOut.pixels[1].x + 0.7152 * warmOut.pixels[1].y + 0.0722 * warmOut.pixels[1].z
        XCTAssertEqual(warmLuma, 0.18, accuracy: 1e-5)

        // 2. CDL exact formula: (c * s + o)^p.
        let cdlOut = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .cdl(CDLGrade(slope: V3(2, 1, 0.5), offset: V3(0.1, -0.1, 0.2), power: V3(2, 1, 0.5), saturation: 1)))
        ]), to: frame)
        XCTAssertEqual(cdlOut.pixels[0].x, powf(0.25 * 2 + 0.1, 2), accuracy: 1e-6)
        XCTAssertEqual(cdlOut.pixels[0].y, 0.5 * 1 - 0.1, accuracy: 1e-6)
        XCTAssertEqual(cdlOut.pixels[0].z, powf(1.0 * 0.5 + 0.2, 0.5), accuracy: 1e-6)

        // 3. Contrast pivot invariance at 0.18.
        let conOut = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .contrast(ContrastGrade(contrast: 2.5, pivot: 0.18)))
        ]), to: frame)
        XCTAssertEqual(conOut.pixels[1].x, 0.18, accuracy: 1e-6)
        XCTAssertGreaterThan(conOut.pixels[0].z, 1.0, "Values above pivot increase")

        // 4. Hue/Saturation: +120 deg rotates red -> green, value doubles.
        let red = HDRFrame(width: 1, height: 1, pixels: [V3(2, 0, 0)])
        let rot = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .hueSaturation(HueSaturationGrade(hue: 120, saturation: 1, value: 1.5)))
        ]), to: red)
        XCTAssertEqual(rot.pixels[0].x, 0, accuracy: 1e-5)
        XCTAssertEqual(rot.pixels[0].y, 3, accuracy: 1e-5)
        XCTAssertEqual(rot.pixels[0].z, 0, accuracy: 1e-5)
    }

    func testCurvesMonotonicityAndDomain() throws {
        // Flat step plateau must not overshoot under Fritsch-Carlson.
        let curve = try MonotoneCurve(points: [[0, 0], [0.3, 0.5], [0.7, 0.5], [1, 1]])
        var prev: Float = -1
        for i in 0...200 {
            let x = Float(i) / 200
            let y = curve.evaluate(x)
            XCTAssertGreaterThanOrEqual(y, prev - 1e-6)
            if x >= 0.3 && x <= 0.7 { XCTAssertEqual(y, 0.5, accuracy: 1e-6) }
            prev = y
        }
        // Lifting midpoint lifts midgray (0.18) while keeping 0 at 0.
        let f = HDRFrame(width: 2, height: 1, pixels: [.zero, V3(repeating: 0.18)])
        let out = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .curves(CurvesGrade(master: [[0, 0], [0.5, 0.65], [1, 1]])))
        ]), to: f)
        XCTAssertEqual(out.pixels[0], .zero)
        XCTAssertGreaterThan(out.pixels[1].x, 0.18)
    }

    func testCubeLUTParsingTetrahedralAndErrors() throws {
        // Identity 2x2x2 LUT.
        let identityText = """
        # Comment line
        TITLE "Identity 2"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0 0 0
        DOMAIN_MAX 1 1 1
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """
        let idLUT = try CubeLUT(text: identityText)
        XCTAssertEqual(idLUT.title, "Identity 2")
        XCTAssertEqual(idLUT.size, 2)
        let probe = V3(0.23, 0.61, 0.87)
        let mapped = idLUT.sample(probe)
        XCTAssertEqual(mapped.x, probe.x, accuracy: 1e-5)
        XCTAssertEqual(mapped.y, probe.y, accuracy: 1e-5)
        XCTAssertEqual(mapped.z, probe.z, accuracy: 1e-5)

        // Non-trivial tetrahedral check vs trilinear: put 1.0 only at c100 = (1,0,0).
        // For (fx, fy, fz) = (0.5, 0.5, 0.5), fy >= fx and fy >= fz, so tetrahedron uses c000, c010, c110, c111 -> 0!
        // For (fx, fy, fz) = (0.8, 0.2, 0.1), fx > fy > fz, contribution is fx - fy = 0.6!
        let tetText = """
        LUT_3D_SIZE 2
        0 0 0
        1 0 0
        0 0 0
        0 0 0
        0 0 0
        0 0 0
        0 0 0
        0 0 0
        """
        let tetLUT = try CubeLUT(text: tetText)
        XCTAssertEqual(tetLUT.sample(V3(0.5, 0.5, 0.5)).x, 0, accuracy: 1e-6)
        XCTAssertEqual(tetLUT.sample(V3(0.8, 0.2, 0.1)).x, 0.6, accuracy: 1e-6)

        // Apply via Compositor with intensity 0.5 and custom domain.
        let swapText = """
        LUT_3D_SIZE 2
        DOMAIN_MIN 0 0 0
        DOMAIN_MAX 2 2 2
        0 0 0
        0 0 2
        0 2 0
        0 2 2
        2 0 0
        2 0 2
        2 2 0
        2 2 2
        """
        let swapLUT = try CubeLUT(text: swapText)
        let f = HDRFrame(width: 1, height: 1, pixels: [V3(2, 0, 0)])
        let half = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .lut3d(LUT3DGrade(path: "swap.cube", intensity: 0.5)))
        ]), to: f, resolveLUT: { _ in swapLUT })
        XCTAssertEqual(half.pixels[0].x, 1, accuracy: 1e-5)
        XCTAssertEqual(half.pixels[0].z, 1, accuracy: 1e-5)

        // Malformed files report line numbers.
        func assertErrorContains(_ text: String, _ needle: String) {
            XCTAssertThrowsError(try CubeLUT(text: text)) { error in
                XCTAssertTrue(error.localizedDescription.contains(needle), "Expected '\(needle)' in '\(error.localizedDescription)'")
            }
        }
        assertErrorContains("LUT_1D_SIZE 16\n0 0 0", "line 1")
        assertErrorContains("LUT_3D_SIZE 2\n0 0 0\n0 0 0", "truncated")
        assertErrorContains("LUT_3D_SIZE 2\n0 0 0\nbad line here", "line 3")
        assertErrorContains("LUT_3D_SIZE 99", "line 1")
        assertErrorContains("0 0 0", "line 1")
        assertErrorContains("LUT_3D_SIZE 2\nDOMAIN_MIN 1 1 1\nDOMAIN_MAX 1 1 1\n" + String(repeating: "0 0 0\n", count: 8), "DOMAIN")
    }

    func testGlareMistAndLens() throws {
        // Glare: below threshold does nothing (softKnee 0); above threshold spreads to neighbors.
        let dim = makeFrame(width: 16, height: 16) { _, _ in V3(repeating: 0.5) }
        let dimOut = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .glare(GlareGrade(mode: .bloom, threshold: 1.0, softKnee: 0, mix: 0.5, radius: 4)))
        ]), to: dim)
        XCTAssertTrue(bitEqual(dim, dimOut))

        let hot = makeFrame(width: 32, height: 32) { x, y in (x == 16 && y == 16) ? V3(20, 4, 0) : .zero }
        for mode in GlareMode.allCases {
            let out = try Compositor.apply(CompositeStack(layers: [
                CompositeLayer(kind: .glare(GlareGrade(mode: mode, threshold: 1.0, softKnee: 0, mix: 0.5, radius: 6, streaks: 4, angle: 0)))
            ]), to: hot)
            XCTAssertGreaterThan(out.pixels[16 * 32 + 18].x, 0, "\(mode) should spread energy to neighbor")
        }

        // Mist ramps with Z.
        let mistFrame = HDRFrame(width: 3, height: 1, pixels: [.zero, .zero, .zero])
        var passes = PassFrame(width: 3, height: 1)
        passes.depth = [5, 15, PassFrame.background]
        let mistOut = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .mist(MistGrade(start: 5, depth: 20, falloff: .linear, color: V3(0, 1, 0), intensity: 1)))
        ]), to: mistFrame, passes: passes)
        XCTAssertEqual(mistOut.pixels[0].y, 0, accuracy: 1e-6)
        XCTAssertEqual(mistOut.pixels[1].y, 0.5, accuracy: 1e-6)
        XCTAssertEqual(mistOut.pixels[2].y, 1.0, accuracy: 1e-6)

        // Lens: vignette darkens corner, preserves center.
        let white = makeFrame(width: 31, height: 31) { _, _ in V3(repeating: 1) }
        let vig = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .lens(LensGrade(vignette: 0.8)))
        ]), to: white)
        XCTAssertEqual(vig.pixels[15 * 31 + 15].x, 1, accuracy: 1e-5)
        XCTAssertLessThan(vig.pixels[0].x, 0.3)

        // Chromatic aberration shifts red and blue oppositely near edges, leaving center unchanged.
        let edge = makeFrame(width: 31, height: 11) { x, _ in x < 5 ? V3(repeating: 1) : .zero }
        let ca = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .lens(LensGrade(chromaticAberration: 4)))
        ]), to: edge)
        let boundary = ca.pixels[5 * 31 + 5]
        XCTAssertNotEqual(boundary.x, boundary.z, "CA should separate R and B channels near edge")

        // Sharpen boosts local contrast at an impulse and leaves flat frame untouched.
        let flat = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .lens(LensGrade(sharpen: 1)))
        ]), to: white)
        XCTAssertEqual(flat.pixels[15 * 31 + 15].x, 1, accuracy: 1e-6)
        let spike = makeFrame(width: 9, height: 9) { x, y in (x == 4 && y == 4) ? V3(repeating: 0.8) : V3(repeating: 0.2) }
        let sharp = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .lens(LensGrade(sharpen: 1)))
        ]), to: spike)
        XCTAssertGreaterThan(sharp.pixels[4 * 9 + 4].x, 0.8)
    }

    // MARK: - Masks & Pass Validation

    func testCryptomatteDepthInvertAndFeatherMasks() throws {
        let w = 16, h = 1
        let frame = makeFrame(width: w, height: h) { _, _ in V3(0.4, 0.4, 0.4) }
        var passes = PassFrame(width: w, height: h)
        let heroID = ObjectMatte.id("hero")
        let propID = ObjectMatte.id("prop")
        passes.matte = [(UInt32, Float)](repeating: (0, 0), count: w * h * PassFrame.matteRanks)
        passes.depth = [Float](repeating: 10, count: w * h)
        for x in 0..<4 { passes.matte[x * PassFrame.matteRanks] = (heroID, 1.0); passes.depth[x] = 2 }
        for x in 4..<8 { passes.matte[x * PassFrame.matteRanks] = (propID, 1.0); passes.depth[x] = 20 }
        for x in 8..<w { passes.depth[x] = PassFrame.background }

        // Unfeathered object mask: strictly 0 pixels changed outside "hero".
        let masked = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(mask: CompositeMask(objects: ["hero"]), kind: .exposure(ExposureGrade(stops: 2)))
        ]), to: frame, passes: passes)
        for x in 0..<4 { XCTAssertEqual(masked.pixels[x].x, 1.6, accuracy: 1e-5) }
        for x in 4..<w { XCTAssertEqual(masked.pixels[x].x.bitPattern, frame.pixels[x].x.bitPattern) }

        // Exclude mask: everything except "hero".
        let excluded = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(mask: CompositeMask(exclude: ["hero"]), kind: .exposure(ExposureGrade(stops: 1)))
        ]), to: frame, passes: passes)
        for x in 0..<4 { XCTAssertEqual(excluded.pixels[x].x.bitPattern, frame.pixels[x].x.bitPattern) }
        for x in 4..<w { XCTAssertEqual(excluded.pixels[x].x, 0.8, accuracy: 1e-5) }

        // Depth mask + invert.
        let depthOnly = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(mask: CompositeMask(depth: CompositeDepthMask(near: 5, far: 15)), kind: .exposure(ExposureGrade(stops: 1)))
        ]), to: frame, passes: passes)
        XCTAssertEqual(depthOnly.pixels[0].x.bitPattern, frame.pixels[0].x.bitPattern)
        XCTAssertEqual(depthOnly.pixels[5].x, 0.8, accuracy: 1e-5)
        XCTAssertEqual(depthOnly.pixels[12].x, 0.8, accuracy: 1e-5)

        let depthInverted = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(mask: CompositeMask(depth: CompositeDepthMask(near: 5, far: 15), invert: true), kind: .exposure(ExposureGrade(stops: 1)))
        ]), to: frame, passes: passes)
        XCTAssertEqual(depthInverted.pixels[0].x, 0.8, accuracy: 1e-5)
        XCTAssertEqual(depthInverted.pixels[5].x.bitPattern, frame.pixels[5].x.bitPattern)

        // Feather blurs mask boundary past pixel 3 into pixel 4.
        let feathered = try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(mask: CompositeMask(objects: ["hero"], feather: 3), kind: .exposure(ExposureGrade(stops: 2)))
        ]), to: frame, passes: passes)
        XCTAssertGreaterThan(feathered.pixels[4].x, frame.pixels[4].x)
        XCTAssertLessThan(feathered.pixels[4].x, 1.6)

        // Missing passes produce clear errors.
        XCTAssertThrowsError(try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(mask: CompositeMask(objects: ["hero"]), kind: .exposure(ExposureGrade(stops: 1)))
        ]), to: frame, passes: nil)) { error in
            XCTAssertTrue(error.localizedDescription.contains("object"))
        }
        XCTAssertThrowsError(try Compositor.apply(CompositeStack(layers: [
            CompositeLayer(kind: .mist(MistGrade()))
        ]), to: frame, passes: nil)) { error in
            XCTAssertTrue(error.localizedDescription.contains("depth"))
        }
    }

    // MARK: - Validation, Codable & Precedence

    func testValidationRejectsInvalidFieldsAndCodableOmitsNil() throws {
        let invalid: [(CompositeStack, String)] = [
            (CompositeStack(exposure: 25), "exposure"),
            (CompositeStack(exposure: .nan), "exposure"),
            (CompositeStack(layers: Array(repeating: CompositeLayer(kind: .exposure(ExposureGrade())), count: 65)), "layers"),
            (CompositeStack(layers: [CompositeLayer(opacity: -0.1, kind: .exposure(ExposureGrade()))]), "opacity"),
            (CompositeStack(layers: [CompositeLayer(kind: .exposure(ExposureGrade(stops: 17)))]), "stops"),
            (CompositeStack(layers: [CompositeLayer(kind: .cdl(CDLGrade(slope: V3(-1, 1, 1))))]), "slope"),
            (CompositeStack(layers: [CompositeLayer(kind: .cdl(CDLGrade(power: V3(0, 1, 1))))]), "power"),
            (CompositeStack(layers: [CompositeLayer(kind: .contrast(ContrastGrade(pivot: 0)))]), "pivot"),
            (CompositeStack(layers: [CompositeLayer(kind: .hueSaturation(HueSaturationGrade(hue: 200)))]), "hue"),
            (CompositeStack(layers: [CompositeLayer(kind: .curves(CurvesGrade(master: [[0, 0]])))]), "master"),
            (CompositeStack(layers: [CompositeLayer(kind: .curves(CurvesGrade(master: [[0.5, 0], [0.5, 1]])))]), "master"),
            (CompositeStack(layers: [CompositeLayer(kind: .lut3d(LUT3DGrade(path: "bad.png")))]), "path"),
            (CompositeStack(layers: [CompositeLayer(kind: .glare(GlareGrade(streaks: 1)))]), "streaks"),
            (CompositeStack(layers: [CompositeLayer(kind: .mist(MistGrade(depth: 0)))]), "depth"),
            (CompositeStack(layers: [CompositeLayer(kind: .lens(LensGrade(chromaticAberration: 20)))]), "chromaticAberration"),
            (CompositeStack(layers: [CompositeLayer(mask: CompositeMask(depth: CompositeDepthMask(near: 10, far: 5)), kind: .exposure(ExposureGrade()))]), "depth"),
            (CompositeStack(layers: [CompositeLayer(mask: CompositeMask(feather: 65), kind: .exposure(ExposureGrade()))]), "feather")
        ]
        for (stack, field) in invalid {
            XCTAssertThrowsError(try stack.validate()) { error in
                XCTAssertTrue(error.localizedDescription.contains(field), "Expected '\(field)' in '\(error.localizedDescription)'")
            }
        }

        // Unknown JSON field rejected.
        XCTAssertThrowsError(try JSONDecoder().decode(CompositeStack.self, from: Data(#"{"bogus":1}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(CompositeStack.self, from: Data(#"{"layers":[{"kind":"exposure","typo":1}]}"#.utf8)))

        // Round-trip omits nil fields.
        let minimal = CompositeStack(layers: [CompositeLayer(kind: .exposure(ExposureGrade(stops: 0.5)))])
        let data = try JSONEncoder().encode(minimal)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("null"))
        XCTAssertFalse(text.contains("temperature"))
        XCTAssertFalse(text.contains("mask"))
        XCTAssertEqual(try JSONDecoder().decode(CompositeStack.self, from: data), minimal)

        // Precedence: job > shot > scene, and disabled higher grade suppresses lower.
        let sceneG = CompositeStack(transform: .agx, layers: [])
        let shotG = CompositeStack(transform: .agxPunchy, layers: [])
        let jobDisabled = CompositeStack(enabled: false)
        var env = SceneEnvironment()
        env.grade = sceneG
        var shot = Shot(name: "A", start: 0, end: 60)
        shot.grade = shotG
        var item = RenderJobItem(output: "a.####.png")
        XCTAssertEqual(try item.plan().transform(for: nil, environment: env), .agx)
        XCTAssertEqual(try item.plan().transform(for: shot, environment: env), .agxPunchy)
        shot.transform = .filmicRec709
        XCTAssertEqual(try item.plan().transform(for: shot, environment: env), .filmicRec709)
        item.grade = jobDisabled
        XCTAssertNil(try item.plan().grade(for: shot, environment: env))
        shot.transform = nil
        XCTAssertEqual(try item.plan().transform(for: shot, environment: env), .filmic)
        item.transform = .agx
        XCTAssertEqual(try item.plan().transform(for: shot, environment: env), .agx)
    }

    func testBlendModesAreHDRSafe() throws {
        let f = HDRFrame(width: 1, height: 1, pixels: [V3(2.0, 0.25, 0.8)])
        for mode in CompositeBlend.allCases {
            let out = try Compositor.apply(CompositeStack(layers: [
                CompositeLayer(opacity: 0.75, blend: mode, kind: .exposure(ExposureGrade(stops: 0.5)))
            ]), to: f)
            let p = out.pixels[0]
            XCTAssertTrue(p.x >= 0 && p.y >= 0 && p.z >= 0 && p.x.isFinite && p.y.isFinite && p.z.isFinite, "\(mode)")
        }
    }

    // MARK: - 1080p Benchmark

    func testComposite1080pSpeed() throws {
        let w = 1920, h = 1080
        let pixels = [V3](unsafeUninitializedCapacity: w * h) { buf, count in
            for i in 0..<(w * h) {
                let x = Float(i % w) / Float(w)
                let y = Float(i / w) / Float(h)
                let hot: Float = (i == (h / 2) * w + (w / 2)) ? 12 : 0
                buf[i] = V3(x * 0.8 + hot, y * 0.6 + hot * 0.5, 0.2)
            }
            count = w * h
        }
        let frame = HDRFrame(width: w, height: h, pixels: pixels)
        let stack = CompositeStack(layers: [
            CompositeLayer(kind: .exposure(ExposureGrade(stops: 0.25, temperature: 0.1))),
            CompositeLayer(kind: .cdl(CDLGrade(slope: V3(1.05, 1.0, 0.96), power: V3(1.04, 1.02, 1.0), saturation: 1.1))),
            CompositeLayer(kind: .curves(CurvesGrade(master: [[0, 0], [0.5, 0.55], [1, 1]]))),
            CompositeLayer(kind: .glare(GlareGrade(mode: .bloom, threshold: 1.0, softKnee: 0.5, mix: 0.25, radius: 16))),
            CompositeLayer(kind: .lens(LensGrade(vignette: 0.25, grain: 0.05, grainSeed: 7)))
        ])
        let settings = try RenderSettings(width: w, height: h)
        // Warmup
        _ = try Compositor.apply(stack, to: frame, frameIndex: 0)
        let clock = ContinuousClock()
        let runs = 5
        var compTotal = 0.0, agxTotal = 0.0
        for r in 0..<runs {
            let t0 = clock.now
            let graded = try Compositor.apply(stack, to: frame, frameIndex: r)
            let t1 = clock.now
            _ = DisplayTransform.agx.rgb8(graded, settings: settings)
            let t2 = clock.now
            compTotal += (t1 - t0).seconds
            agxTotal += (t2 - t1).seconds
        }
        let compMs = (compTotal / Double(runs)) * 1000
        let agxMs = (agxTotal / Double(runs)) * 1000
        print(String(format: "COMPOSITOR_1080P_BENCH: stack=%.2f ms agx8=%.2f ms total=%.2f ms", compMs, agxMs, compMs + agxMs))
        XCTAssertGreaterThan(compMs, 0)
    }
}
