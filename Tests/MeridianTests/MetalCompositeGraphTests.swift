#if canImport(MetalKit)
import Foundation
import MetalKit
import XCTest
@testable import Meridian

final class MetalCompositeGraphTests: XCTestCase {
    private func hardware() throws -> (MetalRenderer, MetalComposite) {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal device required") }
        let renderer = try MetalRenderer()
        return (renderer, try MetalComposite.make(device: renderer.device))
    }

    /// Use the production pass encoder, then read only the graph output, before the
    /// view transform. An offscreen command failure must fail the test.
    private func compare(_ stack: CompositeStack, beauty: HDRFrame, renderer: MetalRenderer,
                         engine: MetalComposite, passes: PassFrame? = nil, root: URL? = nil,
                         file: StaticString = #filePath, line: UInt = #line) throws {
        let w = beauty.width, h = beauty.height, device = renderer.device
        let src = try metalGraphUpload(beauty.pixels, width: w, height: h, device: device)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        var depth: MetalCompositeDepth?, matte: (any MTLTexture)?
        var inputs = [RenderPass: any MTLTexture]()
        if let passes {
            func upload<T>(_ values: [T], _ format: MTLPixelFormat, _ scale: Int) throws -> any MTLTexture {
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w * scale,
                                                                    height: h * scale, mipmapped: false)
                desc.storageMode = .shared
                desc.usage = .shaderRead
                let texture = try XCTUnwrap(device.makeTexture(descriptor: desc))
                values.withUnsafeBytes {
                    texture.replace(region: MTLRegionMake2D(0, 0, w * scale, h * scale), mipmapLevel: 0,
                                    withBytes: $0.baseAddress!, bytesPerRow: w * scale * MemoryLayout<T>.stride)
                }
                return texture
            }
            if !passes.depth.isEmpty { depth = .linear(try upload(passes.depth, .r32Float, 1)) }
            if !passes.matte.isEmpty { matte = try upload(passes.matte, .rg32Uint, 2) }
            for pass in stack.requiredPasses.subtracting([.depth, .object]) {
                inputs[pass] = try metalGraphUpload(try XCTUnwrap(passes.compositePixels(pass)), width: w, height: h,
                                                    device: device)
            }
        }
        var encoded = 0
        let dst = try engine.apply(stack, to: src, depth: depth, objectID: matte, maskGrid: 0,
                                   frameIndex: 9, assetRoot: root, passes: inputs) { pass in
            encoded += 1
            for (texture, _) in pass.textures { XCTAssertFalse(texture === pass.target, file: file, line: line) }
            try renderer.runComposite(pass, into: command)
        }
        XCTAssertLessThanOrEqual(encoded, MetalComposite.uniformBudget(for: stack), file: file, line: line)
        XCTAssertNil(engine.lastError, file: file, line: line)
        XCTAssertEqual(dst.width, w, file: file, line: line)
        XCTAssertEqual(dst.height, h, file: file, line: line)
        XCTAssertEqual(dst.pixelFormat, .rgba16Float, file: file, line: line)
        let output = try MetalReadback(device: device, width: w, height: h, filtered: false)
        let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
        for band in output.bands {
            blit.copy(from: dst, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: band.y, z: 0),
                      sourceSize: MTLSize(width: w, height: band.height, depth: 1), to: band.buffer,
                      destinationOffset: 0, destinationBytesPerRow: band.rowBytes, destinationBytesPerImage: band.buffer.length)
        }
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        let gpu = try output.image()
        let cpu = try Compositor.apply(stack, to: beauty, passes: passes, frameIndex: 9,
                                       assetRoot: root ?? URL(fileURLWithPath: "/"))
        for (i, pair) in zip(gpu.pixels, cpu.pixels).enumerated() {
            for c in 0..<3 {
                let expected = pair.1[c]
                XCTAssertEqual(pair.0[c], expected, accuracy: 0.004 * max(1, abs(expected)),
                               "Pixel \(i), channel \(c)", file: file, line: line)
            }
        }
    }

    private func pattern(_ w: Int, _ h: Int) -> HDRFrame {
        let pixels = (0..<(w * h)).map { i -> V3 in
            let k = Float(i % 11) / 8
            return V3(k, 0.25 + k / 8, 1.5 - k)
        }
        return HDRFrame(width: w, height: h, pixels: pixels)
    }

    func testHDRFanOutBypassResizeAndLastUse() throws {
        let (renderer, engine) = try hardware()
        let graph = CompositeGraph(nodes: [
            .init(id: "out", kind: .blend, input: "shared", foreground: "soft", factor: "shared",
                  blend: .screen, opacity: 0.625),
            .init(id: "soft", kind: .blur, input: "mix", radius: 1.75),
            .init(id: "mix", kind: .blend, input: "alias", foreground: "moved", blend: .add, opacity: 0.375),
            .init(id: "alias", kind: .blur, input: "shared", radius: 0),
            .init(id: "shared", kind: .layer, input: "base", layer: .init(kind: .exposure(.init(stops: 1)))),
            .init(id: "base", kind: .beauty),
            .init(id: "moved", kind: .transform, input: "stack", x: 0.5, y: -0.25, scale: 0.85, angle: 17),
            .init(id: "stack", kind: .stack)
        ], output: "out")
        let grade = CompositeStack(exposure: -1, layers: [.init(kind: .exposure(.init(stops: 0.25)))], graph: graph)
        for (w, h) in [(7, 3), (3, 9), (1, 1), (15, 5), (7, 3)] {
            try compare(grade, beauty: pattern(w, h), renderer: renderer, engine: engine)
            XCTAssertLessThanOrEqual(engine.graphTargets.count, 4)
            XCTAssertTrue(engine.graphTargets.images.isEmpty)
        }
        var input = "raw", nodes = [CompositeNode(id: "raw", kind: .beauty)]
        for i in 1...36 {
            let id = "offset\(i)"
            nodes.append(.init(id: id, kind: .transform, input: input, x: i.isMultiple(of: 2) ? -1 : 1))
            input = id
        }
        try compare(.init(graph: .init(nodes: nodes, output: input)), beauty: pattern(11, 7), renderer: renderer, engine: engine)
        XCTAssertEqual(engine.graphTargets.count, 2, "A linear chain needs two alternating targets")
        try compare(.init(exposure: 1), beauty: pattern(11, 7), renderer: renderer, engine: engine)
        XCTAssertEqual(engine.graphTargets.count, 0, "Switching to legacy layers must evict graph scratch")
    }

    func testFractionalAlphaDepthMaskAndRankedCoverageOnGraphAndLayer() throws {
        let (renderer, engine) = try hardware()
        let frame = pattern(5, 3)
        let hero = ObjectMatte.id("hero"), window = ObjectMatte.id("window")
        var passes = PassFrame(width: 5, height: 3)
        for i in frame.pixels.indices {
            let alpha = Float(i % 5) / 4
            passes.matte.append((hero, alpha))
            passes.matte.append((window, 1 - alpha))
            passes.matte.append((0, 0))
            passes.matte.append((0, 0))
            passes.depth.append([1, 2, 3, PassFrame.background, 4][i % 5])
            passes.albedo.append(V3(0.6, 0.4, 0.2))
        }
        let mask = CompositeMask(objects: ["hero", "window"], exclude: ["window"],
                                 depth: .init(near: 1, far: 3), invert: true, feather: 1)
        let layer = CompositeLayer(mask: CompositeMask(objects: ["hero"]), kind: .exposure(.init(stops: 1)))
        let graph = CompositeGraph(nodes: [
            .init(id: "soft", kind: .mask, mask: mask),
            .init(id: "hero", kind: .mask, mask: .init(objects: ["hero"])),
            .init(id: "raw", kind: .beauty),
            .init(id: "pass", kind: .pass, pass: .albedo),
            .init(id: "lift", kind: .layer, input: "raw", layer: layer),
            .init(id: "a", kind: .blend, input: "raw", foreground: "pass", factor: "hero", opacity: 0.75),
            .init(id: "out", kind: .blend, input: "a", foreground: "lift", factor: "soft", blend: .multiply)
        ], output: "out")
        var grade = CompositeStack(graph: graph)
        try compare(grade, beauty: frame, renderer: renderer, engine: engine, passes: passes)
        grade.graph?.output = "hero"
        try compare(grade, beauty: frame, renderer: renderer, engine: engine, passes: passes)
        XCTAssertEqual(try Compositor.apply(grade, to: frame, passes: passes).pixels.prefix(5).map(\.x),
                       [0, 0.25, 0.5, 0.75, 1])
    }

    func testEXRPlateLUTAndOpacityBypass() throws {
        let (renderer, engine) = try hardware()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var image = ImageLayers(width: 3, height: 2)
        image.set(rgb: nil, pattern(3, 2).pixels)
        try image.writeEXR(to: root.appendingPathComponent("plate.exr"))
        let cube = """
        LUT_3D_SIZE 2
        0 0 0
        0 1 0
        1 0 0
        1 1 0
        0 0 1
        0 1 1
        1 0 1
        1 1 1
        """
        try cube.write(to: root.appendingPathComponent("swap.cube"), atomically: true, encoding: .utf8)
        let stack = CompositeStack(graph: .init(nodes: [
            .init(id: "plate", kind: .image, path: "plate.exr"),
            .init(id: "skip", kind: .image, path: "absent.exr"),
            .init(id: "pass", kind: .blend, input: "plate", foreground: "skip", opacity: 0),
            .init(id: "lut", kind: .layer, input: "pass", layer: .init(kind: .lut3d(.init(path: "swap.cube"))))
        ], output: "lut"))
        for w in [5, 5, 9] {
            try compare(stack, beauty: pattern(w, 4), renderer: renderer, engine: engine, root: root)
        }
        XCTAssertEqual(engine.lutUploadCount, 1)
    }

    #if os(macOS)
    @MainActor func testAuxiliaryUploadAndAnalyticCoverageInPane() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory,
              device.supports32BitFloatFiltering else { throw XCTSkip("Full-precision shared Metal textures required") }
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "hero", mesh: "sphere", position: D3(0, 0, -2),
                               scale: V3(2, 2, 2), color: V3(0.75, 0.25, 0.125)))
        game.camera.position = D3(0, 0, 3)
        game.camera.pitch = 0
        let scene = game.scene(aspect: 1.5, forRender: true)
        let grade = CompositeStack(passSamples: 8, graph: .init(nodes: [
            .init(id: "plate", kind: .pass, pass: .albedo),
            .init(id: "hero", kind: .mask, mask: .init(objects: ["hero"])),
            .init(id: "out", kind: .blend, input: "plate", foreground: "hero", blend: .multiply)
        ], output: "out"))
        let s = try RenderSettings(width: 48, height: 32)
        let renderer = try AppleRenderer()
        let rgba = try renderer.graphPane(scene, settings: s, transform: .filmic, grade: grade, frameIndex: 0, assetRoot: nil)
        let cpu = try CompositeGraphPreview.portableFrame(stack: grade, beauty: pattern(48, 32), scene: scene,
                                                          settings: s, frameIndex: 0, assetRoot: URL(fileURLWithPath: "/"))
        let expected = cpu.rgba8(settings: s)
        XCTAssertGreaterThan(cpu.pixels.map(\.x).max() ?? 0, 0.2)
        XCTAssertEqual(rgba.count, expected.count)
        let error = zip(rgba, expected).map { abs(Int($0.0) - Int($0.1)) }.max() ?? 0
        XCTAssertLessThanOrEqual(error, 3)
    }

    @MainActor func testRasterQuadAndPathSwitchingKeepsProgressiveBeauty() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else {
            throw XCTSkip("Quad View needs unified Metal memory")
        }
        let renderer = try AppleRenderer()
        let scene = Game(terrain: false).scene(indirect: false, aspect: 1.5, forRender: true)
        let graph = CompositeGraph(nodes: [
            .init(id: "beauty", kind: .beauty),
            .init(id: "black", kind: .transform, input: "beauty", x: 256, y: 256)
        ], output: "black")
        let enabled = CompositeStack(graph: graph)
        var muted = enabled
        muted.enabled = false
        let sizes = [(48, 32), (23, 15), (19, 17), (13, 9), (23, 15), (48, 32)]
        for (w, h) in sizes {
            let s = try RenderSettings(width: w, height: h, scale: 0.75)
            func pane(_ grade: CompositeStack) throws -> [UInt8] {
                try renderer.graphPane(scene, settings: s, transform: .filmic, grade: grade, frameIndex: 7, assetRoot: nil)
            }
            let before = try pane(muted)
            let black = try pane(enabled)
            XCTAssertEqual(black.count, w * h * 4)
            XCTAssertTrue(black.enumerated().allSatisfy { $0.element == ($0.offset % 4 == 3 ? 255 : 0) })
            XCTAssertEqual(try pane(muted), before)
            XCTAssertNotEqual(before, black)
        }
        guard MetalRayRenderer.isSupported else { return }
        let tracer = try MetalRayRenderer()
        let settings = try RenderSettings(width: 48, height: 32)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb,
                                                            width: 48, height: 32, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        let target = try XCTUnwrap(tracer.device.makeTexture(descriptor: desc))
        for (step, grade) in [muted, enabled, muted].enumerated() {
            try tracer.presentOffscreen(scene, settings: settings, samples: 4, bounces: 2, to: target,
                                        denoise: false, grade: grade)
            XCTAssertEqual(tracer.accumulatedSamples, step + 1)
            var bgra = [UInt8](repeating: 0, count: 48 * 32 * 4)
            target.getBytes(&bgra, bytesPerRow: 48 * 4, from: MTLRegionMake2D(0, 0, 48, 32), mipmapLevel: 0)
            XCTAssertEqual(bgra.enumerated().allSatisfy { $0.element == ($0.offset % 4 == 3 ? 255 : 0) }, step == 1)
        }
    }
    #endif
}
#endif
