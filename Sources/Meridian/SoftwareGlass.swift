import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// A parallel-sided 6 mm pane. Both interfaces contribute to the reflection.
/// Transmission displaces the ray without changing its direction or medium.
struct ThinGlass {
    static let index: Float = 1.52
    static let frontReflectance = ((index - 1) / (index + 1)) * ((index - 1) / (index + 1))
    let reflection: Float
    let tint, displacement: V3
    let spread: Float

    private static func internalCosine(_ c: Float) -> Float {
        sqrtf(1 - (1 - c * c) / (index * index))
    }

    static func reflectance(_ cosine: Float) -> Float {
        let c = saturate(cosine), t = internalCosine(c)
        let s = (c - index * t) / (c + index * t)
        let p = (index * c - t) / (index * c + t)
        let f = 0.5 * (s * s + p * p)
        return 2 * f / (1 + f)
    }

    static func validNormal(_ n: V3, geometric: V3, view: V3) -> Bool {
        let nv = dot(n, view)
        return nv > 0 && 2 * nv * dot(n, geometric) > dot(geometric, view)
    }

    static func displacement(normal: V3, view: V3) -> V3 {
        let c = saturate(dot(view, normal)), t = Self.internalCosine(c)
        let inside = normal * (c / Self.index - t) - view / Self.index
        return inside * (0.006 / t)
    }

    init(_ surface: SoftwareSurface, view: V3) {
        let c = saturate(dot(view, surface.normal)), t = Self.internalCosine(c)
        reflection = Self.reflectance(c)
        displacement = Self.displacement(normal: surface.normal, view: view)
        let base = surface.base
        tint = V3(powf(saturate(base.x), 1 / t), powf(saturate(base.y), 1 / t), powf(saturate(base.z), 1 / t))
        spread = 0.105 * surface.roughness * surface.roughness
    }
}

struct SoftwareGlass {
    let front, transmission: V3
    let pane: ThinGlass

    init(_ surface: SoftwareSurface, emission: V3, lighting: SoftwareLighting, position: V3, view: V3) {
        let n = surface.normal, cosine = saturate(dot(view, n))
        pane = ThinGlass(surface, view: view)
        let reflected = n * (2 * cosine) - view
        let env = lighting.imageLighting?.reflection(reflected, roughness: surface.roughness) ?? lighting.sky(reflected)
        let direct = lighting.direct(normal: n, view: view, position: position, diffuse: .zero,
                                     f0: V3(repeating: ThinGlass.frontReflectance), roughness: surface.roughness,
                                     visible: lighting.visibility(position, surface.geometric))
        front = env * pane.reflection + direct + emission
        transmission = pane.tint * (1 - pane.reflection)
    }
}

/// Keep the medium's own light in front of a submerged pane. Light from the
/// pane travels only to the water surface, while light from the bed still
/// travels the full depth and receives the pane's tint.
struct SubmergedGlass {
    let sheet: SoftwareGlass
    let distance: Float

    func composite(_ light: V3, medium: V3, extinction: V3, path: Float) -> V3 {
        let a = extinction * -min(distance, path)
        let pass = V3(expf(a.x), expf(a.y), expf(a.z))
        let near = medium * (1 - pass)
        return near + pass * sheet.front + (light - near) * sheet.transmission
    }
}

/// Only visible glass tiles retain the transmitted contribution. Each tile has one
/// writer. All render workers join before anyone reads their neighbors.
final class SoftwareFrost: @unchecked Sendable {
    private struct Sample {
        var light = V4.zero
        var transmission = V3.zero
        var color: V3 { V3(light.x, light.y, light.z) }
        var radius: Float { light.w }
    }

    private final class Tile {
        var samples: [Sample] = []
        var projections: [V4] = []
    }
    private let tiles: [Tile]
    private let width, height, side, columns: Int

    init?(width: Int, height: Int, side: Int, draws: [Draw]) {
        guard draws.contains(where: { $0.material.kind == .glass }) else { return nil }
        self.width = width
        self.height = height
        self.side = side
        columns = (width + side - 1) / side
        tiles = (0..<(columns * ((height + side - 1) / side))).map { _ in Tile() }
    }

    func store(_ sample: V4, transmission: V3, x: Int, y: Int, projection: V4 = .zero) {
        let displaced = max(abs(projection.x), abs(projection.y)) * projection.w >= 0.5
        guard displaced || sample.w >= 0.5 else { return }
        let tile = tiles[(y / side) * columns + x / side]
        if tile.samples.isEmpty { tile.samples = Array(repeating: Sample(), count: side * side) }
        let index = (y % side) * side + x % side
        tile.samples[index] = Sample(light: sample, transmission: transmission)
        if displaced {
            if tile.projections.isEmpty { tile.projections = Array(repeating: .zero, count: side * side) }
            tile.projections[index] = projection
        }
    }

    func resolve(into pixels: UnsafeMutablePointer<V3>) {
        #if canImport(Dispatch)
        nonisolated(unsafe) let output = pixels
        DispatchQueue.concurrentPerform(iterations: tiles.count) { i in self.resolve(i, into: output) }
        #else
        for i in tiles.indices { resolve(i, into: pixels) }
        #endif
    }

    private func sample(_ x: Int, _ y: Int) -> Sample {
        guard x >= 0, x < width, y >= 0, y < height else { return Sample() }
        let block = tiles[(y / side) * columns + x / side]
        guard !block.samples.isEmpty else { return Sample() }
        return block.samples[(y % side) * side + x % side]
    }

    /// Stop each filter spoke at the first opaque frame or cutout. Reflection,
    /// emissive detailing, rain in front of the pane and foreground objects
    /// never enter the transmission filter.
    private func resolve(_ tile: Int, into pixels: UnsafeMutablePointer<V3>) {
        let samples = tiles[tile].samples
        guard !samples.isEmpty else { return }
        let projections = tiles[tile].projections
        let left = (tile % columns) * side, top = (tile / columns) * side
        for y in top..<min(top + side, height) {
            for x in left..<min(left + side, width) {
                let index = (y - top) * side + x - left
                let center = samples[index]
                guard center.radius > 0 else { continue }
                let projection = projections.isEmpty ? .zero : projections[index]
                var color = center.color, weight = center.transmission
                var u = x, v = y
                if projection.w > 0 {
                    // Search the short displacement from infinity toward the
                    // pane. A nearby target can sit in front of an empty sky
                    // pixel, so test each candidate's own reciprocal depth.
                    let span = max(abs(projection.x), abs(projection.y))
                    let axis = V2(projection.x, projection.y) / span
                    let steps = min(max(width, height), Int((span * projection.w).rounded()))
                    for step in 1...steps {
                        let d = axis * Float(step)
                        let i = x + Int(d.x.rounded()), j = y + Int(d.y.rounded())
                        let tap = sample(i, j)
                        guard tap.radius > 0 else { break }
                        let candidate = tiles[(j / side) * columns + i / side].projections
                        guard !candidate.isEmpty else { continue }
                        let depth = candidate[(j % side) * side + i % side].z
                        if depth < projection.w, (depth * span).rounded() == Float(step) {
                            u = i; v = j; color = tap.color; weight = tap.transmission
                        }
                    }
                }
                if center.radius >= 0.5 {
                    let limit = Int(ceilf(min(11, center.radius)))
                    for dy in -1...1 {
                        for dx in -1...1 where dx != 0 || dy != 0 {
                            for step in 1...limit {
                                let tap = sample(u + step * dx, v + step * dy)
                                guard tap.radius > 0 else { break }
                                let w = min(1, center.radius + 1 - Float(step)) / Float(step)
                                color += tap.color * w
                                weight += tap.transmission * w
                            }
                        }
                    }
                }
                // Normalize by each channel's transmission, then apply the
                // center pigment. Only the scene behind the pane goes soft.
                for c in 0..<3 {
                    color[c] = weight[c] > 0 ? (color[c] / weight[c]) * center.transmission[c] : center.color[c]
                }
                pixels[y * width + x] += color - center.color
            }
        }
    }
}
