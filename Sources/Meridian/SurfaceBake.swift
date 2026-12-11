import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// A smooth, UV-local weight for a surface control map. Spread is one
/// standard deviation in each chart direction.
public struct SurfaceZone: Codable, Equatable, Sendable {
    public var center, spread: V2
    public var weight: Float

    public init(center: V2, spread: V2, weight: Float) {
        self.center = center
        self.spread = spread
        self.weight = weight
    }

    func sample(_ uv: V2) -> Float {
        let d = (uv - center) / spread
        return weight * expf(-0.5 * (d*d).sum())
    }

    var isValid: Bool {
        (0...1).contains(center.x) && (0...1).contains(center.y)
            && (1e-5...2).contains(spread.x) && (1e-5...2).contains(spread.y) && (-1...1).contains(weight)
    }
}

public extension Mesh {
    /// Trace a cosine-weighted hemisphere at every vertex and rasterize the
    /// resulting visibility into a non-overlapping UV atlas. A linear roughness
    /// source, if present, uses its red channel in the same UV space.
    func bakeORM(size: Int = 512, rays: Int = 64, distance: Float = 0.15, occlusion: Float = 1,
                 roughness: Float = 0.7, floorRoughness: Float = 0, metallic: Float = 0,
                 roughnessMap: Texture2D? = nil, oilBase: Float = 0, oilZones: [SurfaceZone] = []) throws -> Data {
        guard (64...8192).contains(size), (1...512).contains(rays), (1e-5...1e6).contains(distance),
              [occlusion, metallic, roughness, floorRoughness].allSatisfy({ (0...1).contains($0) }),
              floorRoughness <= roughness, (0...1).contains(oilBase), oilZones.count <= 64, oilZones.allSatisfy(\.isValid),
              metallic == 0 || (oilBase == 0 && oilZones.isEmpty) else {
            throw ModelingError("Check atlas size, ray count, distance and finish range")
        }
        guard vertices.allSatisfy({ (-0.001...1.001).contains($0.uv.x) && (-0.001...1.001).contains($0.uv.y) }) else {
            throw ModelingError("Use an unwrapped, non-overlapping UV atlas in 0...1")
        }
        let count = size * size
        var visibility = [Float](repeating: -1, count: count)
        let ao = vertexVisibility(rays: rays, distance: distance, amount: occlusion)
        var covered = 0
        func det(_ a: V2, _ b: V2) -> Float { a.x * b.y - a.y * b.x }
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            let p = vertices[a].uv * Float(size) - 0.5
            let q = vertices[b].uv * Float(size) - 0.5
            let r = vertices[c].uv * Float(size) - 0.5
            let u = q - p, v = r - p, area = det(u, v)
            guard abs(area) > 1e-9 else { continue }
            let x0 = max(0, Int(ceilf(min(p.x, q.x, r.x)))), x1 = min(size - 1, Int(floorf(max(p.x, q.x, r.x))))
            let y0 = max(0, Int(ceilf(min(p.y, q.y, r.y)))), y1 = min(size - 1, Int(floorf(max(p.y, q.y, r.y))))
            guard x1 >= x0 && y1 >= y0 else { continue }
            for y in y0...y1 {
                for x in x0...x1 {
                    let d = V2(Float(x), Float(y)) - p
                    let s = det(d, v) / area, t = det(u, d) / area
                    guard s >= -1e-5, t >= -1e-5, s + t <= 1.00001 else { continue }
                    let index = y * size + x
                    let f = ao[a] + (ao[b] - ao[a]) * s + (ao[c] - ao[a]) * t
                    if visibility[index] < 0 { covered += 1; visibility[index] = f }
                    else { visibility[index] = min(visibility[index], f) }
                }
            }
        }
        guard covered > 0 else { throw ModelingError("No UV charts cover the requested atlas") }
        // Read the previous generation while updating in place. Only the
        // preceding row and the texel on the left have already been visited.
        for _ in 0..<4 where covered < count {
            var above = [Float](repeating: -1, count: size)
            for y in 0..<size {
                var left: Float = -1
                for x in 0..<size {
                    let i = y * size + x, old = visibility[i]
                    if old < 0 {
                        var sum: Float = 0, n: Float = 0
                        if above[x] >= 0 { sum += above[x]; n += 1 }
                        if i + size < count && visibility[i + size] >= 0 { sum += visibility[i + size]; n += 1 }
                        if left >= 0 { sum += left; n += 1 }
                        if x + 1 < size && visibility[i + 1] >= 0 { sum += visibility[i + 1]; n += 1 }
                        if n > 0 { visibility[i] = sum / n; covered += 1 }
                    }
                    above[x] = old
                    left = old
                }
            }
        }
        let output = PNGScanlines(width: size, height: size, format: .rgb, compress: count > Texture2D.Level.packingThreshold)
        var rgb = [UInt8](repeating: pngByte(metallic), count: size * 3)
        let lod: Float = roughnessMap.map {
            let base = $0.levels[0]
            return log2f(Float(max(base.width, base.height)) / Float(size))
        } ?? 0
        for y in 0..<size {
            for x in 0..<size {
                let uv = (V2(Float(x), Float(y)) + 0.5) / Float(size)
                let value = roughnessMap?.sample(uv, lod: lod).x ?? 1
                let f = visibility[y * size + x]
                rgb[x * 3] = pngByte(f < 0 ? 1 : f)
                rgb[x * 3 + 1] = pngByte(floorRoughness + value * (roughness - floorRoughness))
                if oilBase > 0 || !oilZones.isEmpty {
                    let oil = oilZones.reduce(oilBase) { $0 + $1.sample(uv) }
                    rgb[x * 3 + 2] = pngByte(oil)
                }
            }
            output.append(rgb)
        }
        return output.finish()
    }

    private func vertexVisibility(rays: Int, distance: Float, amount: Float) -> [Float] {
        guard amount > 0 else { return [Float](repeating: 1, count: vertices.count) }
        let world = RayCache().world([Draw(mesh: self, material: Material(), offset: .zero)])
        let epsilon = max(distance * 0.0005, radius.ulp * 4)
        let samples = (0..<rays).map { index -> V3 in
            let s = (Float(index) + 0.5) / Float(rays), a = Float(index) * 2.39996323
            return V3(cosf(a) * sqrtf(s), sinf(a) * sqrtf(s), sqrtf(1 - s))
        }
        @Sendable func visibility(_ v: Vertex) -> Float {
            let n = normalized(v.normal)
            let u = normalized(cross(abs(n.x) < 0.8 ? V3(1, 0, 0) : V3(0, 1, 0), n))
            let w = cross(n, u)
            let start = v.position + n * epsilon
            var hits = 0
            for p in samples {
                let d = p.x * u + p.y * w + p.z * n
                if world.occluded(origin: start, direction: d, minimum: epsilon, maximum: distance) { hits += 1 }
            }
            return 1 - amount * Float(hits) / Float(rays)
        }
        #if canImport(Dispatch)
        // Every ray test reads the same immutable BVH. Assign disjoint ranges
        // of the output once and keep the ray summation order per vertex.
        let workers = min(4, ProcessInfo.processInfo.activeProcessorCount / 2, vertices.count * rays / 32_768)
        if workers > 1 {
            return [Float](unsafeUninitializedCapacity: vertices.count) { buffer, initialized in
                nonisolated(unsafe) let result = buffer.baseAddress!
                DispatchQueue.concurrentPerform(iterations: workers) { index in
                    let first = index * vertices.count / workers
                    let end = (index + 1) * vertices.count / workers
                    for i in first..<end {
                        result.advanced(by: i).initialize(to: visibility(vertices[i]))
                    }
                }
                initialized = vertices.count
            }
        }
        #endif
        return vertices.map(visibility)
    }
}
