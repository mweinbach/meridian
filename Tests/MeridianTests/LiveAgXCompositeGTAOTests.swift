#if canImport(MetalKit)
import Foundation
import MetalKit
import XCTest
@testable import Meridian

final class LiveAgXCompositeGTAOTests: XCTestCase {
    private func makeSharedTexture(device: any MTLDevice, format: MTLPixelFormat, width: Int, height: Int,
                                   usage: MTLTextureUsage = [.renderTarget, .shaderRead]) throws -> any MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = usage
        return try XCTUnwrap(device.makeTexture(descriptor: desc))
    }

    private func readRGBA8(_ texture: any MTLTexture) -> [UInt8] {
        let w = texture.width, h = texture.height
        var out = [UInt8](repeating: 0, count: w * h * 4)
        texture.getBytes(&out, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, height(texture)), mipmapLevel: 0)
        return out
    }

    private func height(_ t: any MTLTexture) -> Int { t.height }

    private func readBGRA8AsRGB(_ texture: any MTLTexture) -> [UInt8] {
        let bgra = readRGBA8(texture)
        let count = texture.width * texture.height
        var rgb = [UInt8](repeating: 0, count: count * 3)
        for i in 0..<count {
            rgb[i * 3] = bgra[i * 4 + 2]
            rgb[i * 3 + 1] = bgra[i * 4 + 1]
            rgb[i * 3 + 2] = bgra[i * 4]
        }
        return rgb
    }

    private func readRGBA32F(_ texture: any MTLTexture) -> [V3] {
        let w = texture.width, h = texture.height
        var buf = [SIMD4<Float>](repeating: .zero, count: w * h)
        texture.getBytes(&buf, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return buf.map { V3($0.x, $0.y, $0.z) }
    }

    private func srgb(_ v: Float) -> Float {
        let c = max(0, min(1, v))
        return c <= 0.0031308 ? 12.92 * c : 1.055 * powf(c, 1 / 2.4) - 0.055
    }

    private func makeTestCubeLUT(in dir: URL, name: String = "warm.cube", size: Int = 5) throws -> String {
        var lines = ["TITLE \"WarmShift\"", "LUT_3D_SIZE \(size)", "DOMAIN_MIN 0.0 0.0 0.0", "DOMAIN_MAX 2.0 2.0 2.0"]
        let denom = Float(size - 1)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let rf = Float(r) / denom * 2.0
                    let gf = Float(g) / denom * 2.0
                    let bf = Float(b) / denom * 2.0
                    lines.append(String(format: "%.6f %.6f %.6f", rf * 1.15 + 0.02, gf * 0.96, bf * 0.78))
                }
            }
        }
        let url = dir.appendingPathComponent(name)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return name
    }

    private func makeLookScene(bloom: Bool = false) throws -> RenderScene {
        let game = Game(terrain: false)
        game.environment.sunDirection = normalized(V3(0.4, 0.8, 0.5))
        game.environment.sunColor = V3(3.2, 2.9, 2.5)
        game.environment.fogDensity = 0
        game.environment.effects = SceneEffects(occlusion: 0, vignette: 0, saturation: 1, bloom: bloom)
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, -2), scale: V3(14, 1, 14), color: V3(0.32, 0.32, 0.34), roughness: 0.8))
        try game.upsert(Entity(id: "hero", mesh: "sphere", position: D3(-1.3, 0.6, -2.0), scale: V3(1.2, 1.2, 1.2), color: V3(0.85, 0.18, 0.14), roughness: 0.35))
        try game.upsert(Entity(id: "mid", mesh: "sphere", position: D3(0.0, 0.6, -3.5), scale: V3(1.2, 1.2, 1.2), color: V3(0.65, 0.65, 0.65), roughness: 0.45))
        try game.upsert(Entity(id: "beacon", mesh: "sphere", position: D3(1.3, 0.6, -2.2), scale: V3(1.2, 1.2, 1.2), color: V3(0.2, 0.5, 1.0), emission: V3(6.0, 1.2, 0.3), roughness: 0.3))
        game.camera.position = D3(0, 1.3, 3.2)
        game.camera.pitch = -0.18
        game.camera.fovY = 0.85
        return game.scene(aspect: 16.0 / 9.0, forRender: true)
    }

    private func makeCornerScene(effects: SceneEffects) throws -> RenderScene {
        let game = Game(terrain: false)
        game.environment.sunDirection = normalized(V3(0.2, 0.7, 0.65))
        game.environment.sunColor = V3(2.8, 2.8, 2.8)
        game.environment.fogDensity = 0
        game.environment.effects = effects
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0), scale: V3(12, 1, 12), color: V3(0.75, 0.75, 0.75), roughness: 0.85))
        try game.upsert(Entity(id: "wall", mesh: "cube", position: D3(0, 1.5, -2.0), scale: V3(12, 4, 0.5), color: V3(0.75, 0.75, 0.75), roughness: 0.85))
        try game.upsert(Entity(id: "side", mesh: "cube", position: D3(-2.0, 1.5, 0), scale: V3(0.5, 4, 8), color: V3(0.75, 0.75, 0.75), roughness: 0.85))
        try game.upsert(Entity(id: "box", mesh: "cube", position: D3(-0.3, 0.5, -1.2), scale: V3(1.1, 1.0, 1.1), color: V3(0.72, 0.72, 0.72), roughness: 0.85))
        game.camera.position = D3(1.2, 1.5, 3.0)
        game.camera.yaw = 0.25
        game.camera.pitch = -0.22
        game.camera.fovY = 0.85
        return game.scene(aspect: 16.0 / 9.0, forRender: true)
    }

    @MainActor func testGPUDisplayTransformsMatchCPUWithinTolerance() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let lib = try device.makeLibrary(source: meridianMetalSource, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = lib.makeFunction(name: "fullscreen")
        desc.fragmentFunction = lib.makeFunction(name: "displayTransformed")
        desc.colorAttachments[0].pixelFormat = .rgba32Float
        let pso = try device.makeRenderPipelineState(descriptor: desc)

        // Neutral ramp + saturated HDR colors.
        var samples = [V3]()
        for i in 0..<16 {
            let v: Float = i == 0 ? 0 : powf(2, -8 + Float(i))
            samples.append(V3(v, v, v))
        }
        samples.append(contentsOf: [
            V3(1, 0, 0), V3(0, 1, 0), V3(0, 0, 1),
            V3(8, 0.5, 0.1), V3(0.1, 12, 0.4), V3(0.2, 0.3, 15),
            V3(2, 1.5, 0.05), V3(0.18, 0.04, 0.32), V3(4.5, 0.2, 3.8),
        ])
        let w = samples.count
        let src = try makeSharedTexture(device: device, format: .rgba32Float, width: w, height: 1, usage: .shaderRead)
        var packed = samples.map { SIMD4<Float>($0.x, $0.y, $0.z, 1) }
        src.replace(region: MTLRegionMake2D(0, 0, w, 1), mipmapLevel: 0, withBytes: &packed, bytesPerRow: w * 16)
        let dst = try makeSharedTexture(device: device, format: .rgba32Float, width: w, height: 1)

        for transform in [DisplayTransform.agx, .agxPunchy, .filmicRec709, .pq, .hlg, .linear] {
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = dst
            rp.colorAttachments[0].loadAction = .dontCare
            rp.colorAttachments[0].storeAction = .store
            let enc = try XCTUnwrap(cmd.makeRenderCommandEncoder(descriptor: rp))
            enc.setRenderPipelineState(pso)
            enc.setFragmentTexture(src, index: 0)
            var u = MetalPost.Uniforms(params: V4(1, 1, 1, 0), inverseDepth: .zero, mode: transform.gpuMode, pad: 0)
            enc.setFragmentBytes(&u, length: MemoryLayout<MetalPost.Uniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            XCTAssertNil(cmd.error)
            let gpu = readRGBA32F(dst)
            for (i, input) in samples.enumerated() {
                let cpu = transform.encode(input)
                let g = transform == .linear ? gpu[i] : V3(srgb(gpu[i].x), srgb(gpu[i].y), srgb(gpu[i].z))
                let tol: Float = 1e-3
                XCTAssertEqual(g.x, cpu.x, accuracy: tol, "\(transform) idx \(i) R input=\(input)")
                XCTAssertEqual(g.y, cpu.y, accuracy: tol, "\(transform) idx \(i) G input=\(input)")
                XCTAssertEqual(g.z, cpu.z, accuracy: tol, "\(transform) idx \(i) B input=\(input)")
            }
        }

        // Verify EDR headroom extends AgX highlights smoothly above 1.0 and keeps headroom==1 matching SDR.
        let cmd = try XCTUnwrap(queue.makeCommandBuffer())
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = dst
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        let enc = try XCTUnwrap(cmd.makeRenderCommandEncoder(descriptor: rp))
        enc.setRenderPipelineState(pso)
        enc.setFragmentTexture(src, index: 0)
        var u = MetalPost.Uniforms(params: V4(1, 1, 1, 4.0), inverseDepth: .zero, mode: DisplayTransform.agx.gpuMode, pad: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<MetalPost.Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        let edrOut = readRGBA32F(dst)
        XCTAssertGreaterThan(edrOut[15].x, 1.0, "Bright HDR white should extend past 1.0 under EDR headroom 4")
        XCTAssertLessThanOrEqual(edrOut[15].x, 4.01)
    }

    @MainActor func testMetalRendererFastPathZeroAllocAndTransforms() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let renderer = try MetalRenderer()
        let settings = try RenderSettings(width: 96, height: 54)
        let scene = try makeLookScene(bloom: false)
        let targetA = try makeSharedTexture(device: renderer.device, format: .bgra8Unorm_srgb, width: 96, height: 54)
        let targetB = try makeSharedTexture(device: renderer.device, format: .bgra8Unorm_srgb, width: 96, height: 54)

        try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(targetA)))()
        XCTAssertEqual(renderer.debugCompositeTextureCount, 0)
        XCTAssertEqual(renderer.debugAOTextureCount, 0)
        XCTAssertFalse(renderer.debugHasObjectIDTexture)
        let bytesA = readRGBA8(targetA)

        let disabled = CompositeStack(enabled: false, transform: .agx, layers: [
            CompositeLayer(mask: CompositeMask(objects: ["hero"]), kind: .exposure(ExposureGrade(stops: 4)))
        ])
        try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(targetB), transform: .filmic, grade: disabled))()
        XCTAssertEqual(renderer.debugCompositeTextureCount, 0)
        XCTAssertFalse(renderer.debugHasObjectIDTexture)
        XCTAssertEqual(bytesA, readRGBA8(targetB), "Disabled stack must stay bit-identical")

        // Compare MetalRenderer presentation against CPU OutputColor.rgb8 on rendered HDR frame.
        let hdr = try renderer.render(scene, settings: settings)
        for transform in [DisplayTransform.agx, .agxPunchy] {
            try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(targetA), transform: transform))()
            XCTAssertEqual(renderer.debugCompositeTextureCount, 0, "Transform-only must allocate zero composite textures")
            let gpuRGB = readBGRA8AsRGB(targetA)
            let cpuRGB = transform.rgb8(hdr, settings: settings)
            var maxDiff = 0
            for (g, c) in zip(gpuRGB, cpuRGB) {
                maxDiff = max(maxDiff, abs(Int(g) - Int(c)))
            }
            XCTAssertLessThanOrEqual(maxDiff, 1, "MetalRenderer \(transform) should match CPU within 1 LSB")
        }
    }

    @MainActor func testLiveCompositeAllOpsBlendsMasksCacheAndErrors() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let renderer = try MetalRenderer()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let lutPath = try makeTestCubeLUT(in: dir)

        let w = 96, h = 54
        let settings = try RenderSettings(width: w, height: h)
        let scene = try makeLookScene(bloom: false)
        let hdr = try renderer.render(scene, settings: settings)
        let target = try makeSharedTexture(device: renderer.device, format: .bgra8Unorm_srgb, width: w, height: h)

        // Compare individual ops (no depth/object needed) against CPU Compositor.apply.
        let stacks: [(String, CompositeStack, Int)] = [
            ("ACEScg", CompositeStack(layers: [
                CompositeLayer(kind: .cdl(CDLGrade(slope: V3(1.2, 0.92, 0.81), saturation: 0.45)))
            ], workingSpace: .acescg), 4),
            ("exposure", CompositeStack(exposure: 0.25, layers: [
                CompositeLayer(kind: .exposure(ExposureGrade(stops: 0.5, temperature: 0.3, tint: -0.2)))
            ]), 2),
            ("cdl", CompositeStack(layers: [
                CompositeLayer(kind: .cdl(CDLGrade(slope: V3(1.2, 0.95, 0.8), offset: V3(0.01, -0.005, 0.02), power: V3(1.1, 1.0, 0.92), saturation: 1.25)))
            ]), 2),
            ("contrast", CompositeStack(layers: [
                CompositeLayer(kind: .contrast(ContrastGrade(contrast: 1.35, pivot: 0.18, highlights: -0.3, shadows: 0.4, whites: 0.2, blacks: -0.15)))
            ]), 2),
            ("hueSat", CompositeStack(layers: [
                CompositeLayer(kind: .hueSaturation(HueSaturationGrade(hue: 45, saturation: 1.3, value: 0.9)))
            ]), 2),
            ("curves", CompositeStack(layers: [
                CompositeLayer(kind: .curves(CurvesGrade(master: [[0, 0.02], [0.4, 0.52], [1, 0.98]], red: [[0, 0], [0.5, 0.62], [1, 1]])))
            ]), 3),
            ("lut3d", CompositeStack(layers: [
                CompositeLayer(kind: .lut3d(LUT3DGrade(path: lutPath, intensity: 0.85)))
            ]), 2),
            ("glareBloom", CompositeStack(layers: [
                CompositeLayer(kind: .glare(GlareGrade(mode: .bloom, threshold: 0.8, softKnee: 0.5, mix: 0.5, radius: 14)))
            ]), 4),
            ("glareFog", CompositeStack(layers: [
                CompositeLayer(kind: .glare(GlareGrade(mode: .fogGlow, threshold: 0.8, softKnee: 0.5, mix: 0.4, radius: 8)))
            ]), 5),
            ("glareStreaks", CompositeStack(layers: [
                CompositeLayer(kind: .glare(GlareGrade(mode: .streaks, threshold: 1.0, softKnee: 0.4, mix: 0.4, radius: 12, streaks: 4, angle: 15)))
            ]), 5),
            ("lens", CompositeStack(layers: [
                CompositeLayer(kind: .lens(LensGrade(vignette: 0.35, vignetteRoundness: 1.2, chromaticAberration: 3.0, sharpen: 0.4, grain: 0.06, grainSize: 1.5, grainSeed: 99)))
            ]), 4),
        ]
        for (name, stack, maxLSB) in stacks {
            try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(target),
                                          transform: .agx, grade: stack, frameIndex: 7, assetRoot: dir))()
            XCTAssertNil(renderer.lastCompositeError, name)
            XCTAssertFalse(renderer.debugHasObjectIDTexture, "\(name) should not allocate object-ID texture")
            let gpuRGB = readBGRA8AsRGB(target)
            let cpuGraded = try Compositor.apply(stack, to: hdr, frameIndex: 7, assetRoot: dir)
            let cpuRGB = DisplayTransform.agx.rgb8(cpuGraded, settings: settings)
            var maxDiff = 0
            for (g, c) in zip(gpuRGB, cpuRGB) { maxDiff = max(maxDiff, abs(Int(g) - Int(c))) }
            XCTAssertLessThanOrEqual(maxDiff, maxLSB, "Op \(name) diverged from CPU by \(maxDiff) LSB")
        }

        // All 5 blend modes with partial opacity.
        for blend in CompositeBlend.allCases {
            let stack = CompositeStack(layers: [
                CompositeLayer(opacity: 0.65, blend: blend, kind: .cdl(CDLGrade(slope: V3(1.4, 0.7, 0.5))))
            ])
            try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(target),
                                          transform: .agx, grade: stack, assetRoot: dir))()
            let gpuRGB = readBGRA8AsRGB(target)
            let cpuRGB = DisplayTransform.agx.rgb8(try Compositor.apply(stack, to: hdr, assetRoot: dir), settings: settings)
            var maxDiff = 0
            for (g, c) in zip(gpuRGB, cpuRGB) { maxDiff = max(maxDiff, abs(Int(g) - Int(c))) }
            XCTAssertLessThanOrEqual(maxDiff, 2, "Blend \(blend) diverged by \(maxDiff) LSB")
        }

        // Depth mask + mist + invert + feather + Cryptomatte objects/exclude mask.
        let masked = CompositeStack(layers: [
            CompositeLayer(mask: CompositeMask(objects: ["hero"], exclude: ["mid"], feather: 3),
                           kind: .cdl(CDLGrade(slope: V3(0.1, 3.0, 0.1)))),
            CompositeLayer(mask: CompositeMask(depth: CompositeDepthMask(near: 2.0, far: 12.0), invert: true),
                           kind: .exposure(ExposureGrade(stops: 0.2))),
            CompositeLayer(kind: .mist(MistGrade(start: 3.0, depth: 20.0, falloff: .quadratic, color: V3(0.6, 0.7, 0.85), intensity: 0.4))),
        ])
        try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(target),
                                      transform: .agx, grade: masked, assetRoot: dir))()
        XCTAssertTrue(renderer.debugHasObjectIDTexture)
        let maskedRGB = readBGRA8AsRGB(target)
        let unmaskedRGB = DisplayTransform.agx.rgb8(hdr, settings: settings)
        XCTAssertNotEqual(maskedRGB, unmaskedRGB)

        // Steady-state caching: curves + LUT3D should upload once across multiple frames.
        let cachedStack = CompositeStack(layers: [
            CompositeLayer(kind: .curves(CurvesGrade(master: [[0, 0], [0.5, 0.7], [1, 1]]))),
            CompositeLayer(kind: .lut3d(LUT3DGrade(path: lutPath, intensity: 1))),
        ])
        // Reset composite engine first so counts start fresh.
        try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(target), transform: .filmic, grade: nil))()
        XCTAssertEqual(renderer.debugCompositeTextureCount, 0)
        try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(target), transform: .agx, grade: cachedStack, assetRoot: dir))()
        XCTAssertEqual(renderer.debugCurveUploads, 1)
        XCTAssertEqual(renderer.debugLUTUploads, 1)
        try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(target), transform: .agx, grade: cachedStack, assetRoot: dir))()
        XCTAssertEqual(renderer.debugCurveUploads, 1, "Curve texture should hit cache on steady-state frame")
        XCTAssertEqual(renderer.debugLUTUploads, 1, "3D LUT texture should hit cache on steady-state frame")

        // Missing LUT does not crash or blank viewport, and surfaces error clearly.
        try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(target), transform: .agx, grade: nil))()
        let unmaskedGPU = readBGRA8AsRGB(target)
        let missing = CompositeStack(layers: [
            CompositeLayer(kind: .lut3d(LUT3DGrade(path: "does_not_exist.cube")))
        ])
        try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(target), transform: .agx, grade: missing, assetRoot: dir))()
        XCTAssertNotNil(renderer.lastCompositeError)
        XCTAssertEqual(readBGRA8AsRGB(target), unmaskedGPU, "Failed LUT layer should be skipped without blanking")
    }

    @MainActor func testMetalGTAOAndDirectMetalRenderer() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let renderer = try MetalRenderer()
        let settings = try RenderSettings(width: 96, height: 54)

        let offScene = try makeCornerScene(effects: SceneEffects(occlusion: 0.8, vignette: 0, saturation: 1, bloom: false, ambientOcclusion: nil))
        let disScene = try makeCornerScene(effects: SceneEffects(occlusion: 0.8, vignette: 0, saturation: 1, bloom: false, ambientOcclusion: AmbientOcclusionSettings(enabled: false)))
        let offHDR = try renderer.render(offScene, settings: settings)
        let disHDR = try renderer.render(disScene, settings: settings)
        XCTAssertEqual(renderer.debugAOTextureCount, 0)
        XCTAssertEqual(offHDR.pixels, disHDR.pixels, "Metal disabled GTAO must be bit-identical to nil")

        let ao = AmbientOcclusionSettings(enabled: true, radius: 1.4, strength: 1.8, bias: 0.04, directions: 4, steps: 6, falloff: 2.0, bilateral: true)
        let onScene0 = try makeCornerScene(effects: SceneEffects(occlusion: 0.0, vignette: 0, saturation: 1, bloom: false, ambientOcclusion: ao))
        let onScene2 = try makeCornerScene(effects: SceneEffects(occlusion: 2.0, vignette: 0, saturation: 1, bloom: false, ambientOcclusion: ao))
        let onHDR0 = try renderer.render(onScene0, settings: settings)
        let onHDR2 = try renderer.render(onScene2, settings: settings)
        XCTAssertGreaterThan(renderer.debugAOTextureCount, 0)
        XCTAssertEqual(onHDR0.pixels, onHDR2.pixels, "Metal legacy occlusion must be suppressed when GTAO is enabled")
        XCTAssertNotEqual(offHDR.pixels, onHDR0.pixels)

        // Compare mean luminance drop vs zero-AO baseline: GTAO should darken the corner scene.
        let noAO = try renderer.render(try makeCornerScene(effects: SceneEffects(occlusion: 0, vignette: 0, saturation: 1, bloom: false)), settings: settings)
        let meanNo = noAO.pixels.reduce(0.0) { $0 + Double($1.x + $1.y + $1.z) } / Double(noAO.pixels.count)
        let meanOn = onHDR0.pixels.reduce(0.0) { $0 + Double($1.x + $1.y + $1.z) } / Double(onHDR0.pixels.count)
        XCTAssertLessThan(meanOn, meanNo * 0.96, "GTAO should darken occluded corners")

        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let direct = try DirectMetalRenderer()
            let targetM4 = try makeSharedTexture(device: direct.device, format: .bgra8Unorm_srgb, width: 96, height: 54)
            let targetM3 = try makeSharedTexture(device: renderer.device, format: .bgra8Unorm_srgb, width: 96, height: 54)
            let stack = CompositeStack(layers: [
                CompositeLayer(kind: .exposure(ExposureGrade(stops: 0.2, temperature: 0.15))),
                CompositeLayer(mask: CompositeMask(objects: ["box"], feather: 2), kind: .cdl(CDLGrade(slope: V3(0.4, 1.5, 0.5)))),
            ])
            try XCTUnwrap(direct.submit(onScene0, settings: settings, to: .offscreen(targetM4), metalFX: false, transform: .agxPunchy, grade: stack))()
            try XCTUnwrap(renderer.submit(onScene0, settings: settings, to: .offscreen(targetM3), transform: .agxPunchy, grade: stack))()
            XCTAssertTrue(direct.debugHasObjectIDTexture)
            let m4 = readBGRA8AsRGB(targetM4)
            let m3 = readBGRA8AsRGB(targetM3)
            var maxDiff = 0
            for (a, b) in zip(m4, m3) { maxDiff = max(maxDiff, abs(Int(a) - Int(b))) }
            XCTAssertLessThanOrEqual(maxDiff, 2, "Metal 4 should match Metal 3 within 2 LSB")

            // Switching back to filmic + nil frees composite/ID textures.
            try XCTUnwrap(direct.submit(offScene, settings: settings, to: .offscreen(targetM4), metalFX: false, transform: .filmic, grade: nil))()
            XCTAssertEqual(direct.debugCompositeTextureCount, 0)
            XCTAssertEqual(direct.debugAOTextureCount, 0)
            XCTAssertFalse(direct.debugHasObjectIDTexture)
        }
        #endif
    }

    #if os(macOS)
    @MainActor func testMetalRayRendererAgXAndLiveGrade() throws {
        guard MetalRayRenderer.isSupported else { throw XCTSkip("Metal ray tracing unavailable") }
        let tracer = try MetalRayRenderer()
        let w = 64, h = 36
        let settings = try RenderSettings(width: w, height: h)
        let scene = try makeLookScene(bloom: false)
        let target = try makeSharedTexture(device: tracer.device, format: .bgra8Unorm_srgb, width: w, height: h)

        try tracer.presentOffscreen(scene, settings: settings, samples: 4, bounces: 2, to: target, denoise: false, transform: .filmic)
        XCTAssertEqual(tracer.debugCompositeTextureCount, 0)
        XCTAssertEqual(tracer.accumulatedSamples, 1)

        // Changing transform and adding a live grade must NOT discard accumulated samples.
        let grade = CompositeStack(layers: [
            CompositeLayer(mask: CompositeMask(objects: ["hero"], feather: 1), kind: .cdl(CDLGrade(slope: V3(0.2, 2.5, 0.2)))),
            CompositeLayer(mask: CompositeMask(depth: CompositeDepthMask(near: 1, far: 20)), kind: .exposure(ExposureGrade(stops: 0.3))),
        ])
        try tracer.presentOffscreen(scene, settings: settings, samples: 4, bounces: 2, to: target, denoise: false, transform: .agx, grade: grade)
        XCTAssertEqual(tracer.accumulatedSamples, 2, "Changing transform/grade must preserve path accumulation")
        let gradedRGB = readBGRA8AsRGB(target)

        // Re-present at same sample budget with AgX vs CPU render (denoise: false, samples: 1).
        tracer.reset()
        try tracer.presentOffscreen(scene, settings: settings, samples: 1, bounces: 2, to: target, denoise: false, transform: .agxPunchy)
        let gpuRGB = readBGRA8AsRGB(target)
        let rawHDR = try tracer.render(scene, settings: settings, samples: 1, bounces: 2, denoise: false)
        let cpuRGB = DisplayTransform.agxPunchy.rgb8(rawHDR, settings: settings)
        var maxDiff = 0
        for (g, c) in zip(gpuRGB, cpuRGB) { maxDiff = max(maxDiff, abs(Int(g) - Int(c))) }
        XCTAssertLessThanOrEqual(maxDiff, 1, "MetalRayRenderer AgX Punchy should match CPU within 1 LSB")
        XCTAssertNotEqual(gradedRGB, gpuRGB)
    }
    #endif

    @MainActor func testOptionalVisualDumpAndTimings() throws {
        guard let dumpPath = ProcessInfo.processInfo.environment["MERIDIAN_DUMP_LANE2_DIR"], !dumpPath.isEmpty else {
            return
        }
        let dir = URL(fileURLWithPath: dumpPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lutPath = try makeTestCubeLUT(in: dir)
        let renderer = try MetalRenderer()
        let w = 480, h = 270
        let settings = try RenderSettings(width: w, height: h)
        let scene = try makeLookScene(bloom: false)
        let hdr = try renderer.render(scene, settings: settings)
        let target = try makeSharedTexture(device: renderer.device, format: .bgra8Unorm_srgb, width: w, height: h)

        func sideBySide(_ left: [UInt8], _ right: [UInt8], w: Int, h: Int) -> Data {
            let outW = w * 2 + 4
            var rgb = [UInt8](repeating: 24, count: outW * h * 3)
            for y in 0..<h {
                for x in 0..<w {
                    let s = (y * w + x) * 3
                    let dl = (y * outW + x) * 3
                    let dr = (y * outW + w + 4 + x) * 3
                    rgb[dl] = left[s]; rgb[dl + 1] = left[s + 1]; rgb[dl + 2] = left[s + 2]
                    rgb[dr] = right[s]; rgb[dr + 1] = right[s + 1]; rgb[dr + 2] = right[s + 2]
                }
            }
            return HDRFrame.png(width: outW, height: h, rgb: rgb)
        }

        // 1. Filmic vs AgX vs AgX Punchy (GPU left, CPU right)
        for t in [DisplayTransform.filmic, .agx, .agxPunchy] {
            try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(target), transform: t))()
            let gpu = readBGRA8AsRGB(target)
            let cpu = t.rgb8(hdr, settings: settings)
            try sideBySide(gpu, cpu, w: w, h: h).write(to: dir.appendingPathComponent("transform_\(t.rawValue)_gpu_vs_cpu.png"))
        }

        // 2. Live GPU CompositeStack (curves + glare + lut3d + depth mask + Cryptomatte) vs CPU Compositor.apply
        let complex = CompositeStack(layers: [
            CompositeLayer(kind: .curves(CurvesGrade(master: [[0, 0.02], [0.45, 0.56], [1, 0.98]]))),
            CompositeLayer(kind: .glare(GlareGrade(mode: .bloom, threshold: 1.0, softKnee: 0.5, mix: 0.45, radius: 18))),
            CompositeLayer(mask: CompositeMask(depth: CompositeDepthMask(near: 1.5, far: 14.0)),
                           kind: .lut3d(LUT3DGrade(path: lutPath, intensity: 0.8))),
            CompositeLayer(mask: CompositeMask(objects: ["hero"], feather: 3),
                           kind: .cdl(CDLGrade(slope: V3(0.3, 1.8, 0.4)))),
        ])
        try XCTUnwrap(renderer.submit(scene, settings: settings, to: .offscreen(target),
                                      transform: .agx, grade: complex, assetRoot: dir))()
        let gpuComp = readBGRA8AsRGB(target)
        let passes = PassTracer().render(scene, previous: nil, width: w, height: h, passes: [.object, .depth], matteSamples: 4, names: ["hero", "mid", "beacon", "floor"])
        let cpuComp = DisplayTransform.agx.rgb8(try Compositor.apply(complex, to: hdr, passes: passes, assetRoot: dir), settings: settings)
        try sideBySide(gpuComp, cpuComp, w: w, h: h).write(to: dir.appendingPathComponent("composite_gpu_vs_cpu.png"))

        // 3. GTAO off vs on (Metal and Software)
        let ao = AmbientOcclusionSettings(enabled: true, radius: 1.4, strength: 1.8, bias: 0.04, directions: 4, steps: 6, falloff: 2.0, bilateral: true)
        let cornerOff = try makeCornerScene(effects: SceneEffects(occlusion: 0, vignette: 0, saturation: 1, bloom: false))
        let cornerOn = try makeCornerScene(effects: SceneEffects(occlusion: 0, vignette: 0, saturation: 1, bloom: false, ambientOcclusion: ao))
        try XCTUnwrap(renderer.submit(cornerOff, settings: settings, to: .offscreen(target), transform: .agx))()
        let mOff = readBGRA8AsRGB(target)
        try XCTUnwrap(renderer.submit(cornerOn, settings: settings, to: .offscreen(target), transform: .agx))()
        let mOn = readBGRA8AsRGB(target)
        try sideBySide(mOff, mOn, w: w, h: h).write(to: dir.appendingPathComponent("gtao_metal_off_vs_on.png"))

        let sw = SoftwareRenderer()
        let swOff = DisplayTransform.agx.rgb8(sw.render(cornerOff, settings: settings), settings: settings)
        let swOn = DisplayTransform.agx.rgb8(sw.render(cornerOn, settings: settings), settings: settings)
        try sideBySide(swOff, swOn, w: w, h: h).write(to: dir.appendingPathComponent("gtao_software_off_vs_on.png"))

        // 4. Release 1920x1080 timings (warmup + 5 runs)
        let hd = try RenderSettings(width: 1920, height: 1080)
        let hdTarget = try makeSharedTexture(device: renderer.device, format: .bgra8Unorm_srgb, width: 1920, height: 1080)
        func measure(_ label: String, runs: Int = 5, _ body: () throws -> Void) throws {
            try body() // warmup
            var total = 0.0
            let clock = ContinuousClock()
            for _ in 0..<runs {
                let t0 = clock.now
                try body()
                let dt = clock.now - t0
                total += Double(dt.components.seconds) * 1000.0 + Double(dt.components.attoseconds) * 1e-15
            }
            print(String(format: "LANE2_BENCH %@: %.2f ms", label, total / Double(runs)))
        }
        try measure("Metal_1080p_Filmic") {
            try XCTUnwrap(renderer.submit(scene, settings: hd, to: .offscreen(hdTarget), transform: .filmic))()
        }
        try measure("Metal_1080p_AgX") {
            try XCTUnwrap(renderer.submit(scene, settings: hd, to: .offscreen(hdTarget), transform: .agx))()
        }
        try measure("Metal_1080p_AgX_ComplexGrade_ObjMask") {
            try XCTUnwrap(renderer.submit(scene, settings: hd, to: .offscreen(hdTarget), transform: .agx, grade: complex, assetRoot: dir))()
        }
        try measure("Metal_1080p_GTAO_Off") {
            try XCTUnwrap(renderer.submit(cornerOff, settings: hd, to: .offscreen(hdTarget), transform: .agx))()
        }
        try measure("Metal_1080p_GTAO_On") {
            try XCTUnwrap(renderer.submit(cornerOn, settings: hd, to: .offscreen(hdTarget), transform: .agx))()
        }
        let swOffDepth = [Float](repeating: 4.0, count: 1920 * 1080)
        let swPixels = [V3](repeating: V3(repeating: 0.5), count: 1920 * 1080)
        try measure("CPU_1080p_GTAO_On", runs: 3) {
            _ = swOffDepth.withUnsafeBufferPointer {
                SceneEffects.applyGTAO(swPixels, depth: $0, width: 1920, height: 1080, fovY: 0.85, settings: ao)
            }
        }
    }
}
#endif
