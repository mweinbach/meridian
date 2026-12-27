import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

extension RayRenderer {
    /// Path trace every direction from the camera's position into a 2:1
    /// equirectangular image in world axes: the centre column looks along -Z
    /// and the top row straight up, the layout environment.skyLight reads.
    /// Each pixel traces its own direction, so the image wraps seamlessly at
    /// its left and right edges and has no pinch at the poles.
    public func renderPanorama(_ scene: RenderScene, width: Int, samples: Int, bounces: Int,
                               seed: UInt32 = 0) throws -> HDRFrame {
        guard Self.sampleRange.contains(samples) else { throw RayRenderError.invalidSamples }
        guard Self.bounceRange.contains(bounces) else { throw RayRenderError.invalidBounces }
        guard scene.camera.isValid else { throw RayRenderError.invalidCamera }
        guard (8...16384).contains(width), width.isMultiple(of: 2) else {
            throw ModelingError("A panorama needs an even width in 8...16384")
        }
        let height = width / 2
        let world = cache.world(scene.allDraws)
        let pass = RayPass(scene, world: world, width: width, height: height, samples: samples, bounces: bounces,
                           seed: seed, transport: transport)
        let side = 16, columns = (width + side - 1) / side
        let tiles = columns * ((height + side - 1) / side)
        let pixels = [V3](unsafeUninitializedCapacity: width * height) { buffer, count in
            // Tiles are disjoint; concurrentPerform joins every worker before returning.
            nonisolated(unsafe) let output = buffer.baseAddress!
            let trace: @Sendable (Int) -> Void = { tile in
                let left = (tile % columns) * side, top = (tile / columns) * side
                for y in top..<min(height, top + side) {
                    for x in left..<min(width, left + side) {
                        output.advanced(by: y * width + x).initialize(to: pass.panoramaPixel(x, y, width: width, height: height))
                    }
                }
            }
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: tiles, execute: trace)
            #else
            for tile in 0..<tiles { trace(tile) }
            #endif
            count = width * height
        }
        return HDRFrame(width: width, height: height, pixels: pixels)
    }
}

extension RayPass {
    func panoramaPixel(_ x: Int, _ y: Int, width: Int, height: Int) -> V3 {
        let index = y * width + x
        let cone = 2 * Float.pi / Float(width) / Float(samples).squareRoot()
        var color = V3.zero
        for s in 0..<samples {
            var rng = RaySampler(pixel: index, sample: s, seed: seed)
            let jitter = RaySampler.offset(pixel: index, sample: s, samples: samples, seed: seed)
            let direction = EnvironmentColor.panorama(u: (Float(x) + jitter.x) / Float(width),
                                                      v: (Float(y) + jitter.y) / Float(height))
            var pane = PrimaryPane()
            color += path(direction, aperture: .zero, minimum: near, maximum: far, cone: cone, rng: &rng, pane: &pane)
        }
        return color / Float(samples)
    }
}
