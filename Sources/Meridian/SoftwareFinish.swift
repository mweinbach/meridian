import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

extension SceneEffects {
    /// Match the Metal camera pass before the depth-of-field gather. Use the
    /// closer gradient at a silhouette to avoid treating the sky as a surface.
    static func finish(_ pixels: [V3], depth: UnsafeBufferPointer<Float>, width: Int, height: Int, params: V4) -> [V3] {
        let extent = V2(Float(width), Float(height))
        return [V3](unsafeUninitializedCapacity: pixels.count) { buffer, count in
            nonisolated(unsafe) let destination = buffer.baseAddress!
            nonisolated(unsafe) let zBuffer = depth.baseAddress!
            let row: @Sendable (Int) -> Void = { y in
                for x in 0..<width {
                    let i = y * width + x
                    let point = V2(Float(x), Float(y)) + 0.5 - extent * 0.5
                    let z = abs(zBuffer[i])
                    var color = pixels[i]
                    if params.y > 0, z < 60, z > 0.0001 {
                        func delta(_ dx: Int, _ dy: Int) -> V3 {
                            let u = max(0, min(width - 1, x + dx)), v = max(0, min(height - 1, y + dy))
                            let w = abs(zBuffer[v * width + u]), diff = w - z
                            let xy = (point * diff + V2(Float(u - x), Float(v - y)) * w) / params.x
                            return V3(xy.x, xy.y, diff)
                        }
                        func tangent(_ a: V3, _ b: V3) -> V3 {
                            if abs(a.z + b.z) < 0.0022 * z { return b - a }
                            return abs(a.z) < abs(b.z) ? -a : b
                        }
                        let span = max(1, min(12, Int((params.x / 480).rounded(.toNearestOrEven))))
                        let h = tangent(delta(-span, 0), delta(span, 0))
                        let v = tangent(delta(0, -span), delta(0, span))
                        let n = normalized(cross(v, h))
                        let radius = max(3, min(144, 0.156 * params.x / z))
                        var occlusion: Float = 0
                        for tap in LensFilter.disk {
                            let offset = tap * (2.8 + radius * (tap * tap).sum())
                            let d = delta(Int(offset.x.rounded()), Int(offset.y.rounded()))
                            let d2 = dot(d, d)
                            let facing = saturate(dot(n, d) / max(1e-9, d2).squareRoot() - 0.105)
                            occlusion += facing * saturate(1 - 34 * d2)
                        }
                        let weight: Float = zBuffer[i] < 0 ? 0.56 : 1
                        color *= exp2f(-params.y * 0.161 * occlusion * weight * (1 - softwareSmooth(22, 60, z)))
                    }
                    let uv = point * 2 / extent
                    let edge = max(0, (uv * uv).sum() - 0.085)
                    color *= exp2f(-params.z * edge * edge)
                    let luma = dot(color, V3(0.2126, 0.7152, 0.0722))
                    color = mix(V3(repeating: luma), color, params.w)
                    destination.advanced(by: i).initialize(to: V3(max(0, color.x), max(0, color.y), max(0, color.z)))
                }
            }
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: height, execute: row)
            #else
            for y in 0..<height { row(y) }
            #endif
            count = pixels.count
        }
    }
}
