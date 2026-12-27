import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

package protocol TemporalSampleSource: AnyObject {
    var recordSampleCounts: Bool { get set }
    var lastSampleCounts: [UInt32]? { get }
}

extension RayRenderer: TemporalSampleSource {}
#if os(macOS)
extension MetalRayRenderer: TemporalSampleSource {}
#endif

/// Counts only pixels in delivered frames. Warmups are extra poses, never writes.
public struct TemporalDenoiseReport: Codable, Sendable {
    public internal(set) var warmupFrames = 0, resets = 0
    public internal(set) var reusedPixels = 0, rejectedPixels = 0, clippedPixels = 0
    public internal(set) var historyBytes = 0
}

/// One **unblended** frame. This bounds both the lifetime of a bad sample and
/// the cost of seeking. Half conversion is shared with EXR on all platforms.
private struct HistoryPixel: Sendable {
    var red: UInt16 = 0, green: UInt16 = 0, blue: UInt16 = 0, samples: UInt16 = 0
    var depth: Float = 0
    var draw: Int32 = -1
    var normal = SIMD4<Int8>.zero

    init() {}

    init(_ rgb: V3, samples: Int, depth: Float, hit: RayHit) {
        guard samples > 0, depth > 0, depth.isFinite, abs(rgb.x) <= 65504, abs(rgb.y) <= 65504, abs(rgb.z) <= 65504 else { return }
        red = HalfFloat.bits(rgb.x)
        green = HalfFloat.bits(rgb.y)
        blue = HalfFloat.bits(rgb.z)
        self.samples = UInt16(clamping: samples)
        self.depth = depth
        draw = Int32(hit.draw)
        let n = normalized(hit.normal) * 127
        normal = SIMD4(Int8(n.x.rounded()), Int8(n.y.rounded()), Int8(n.z.rounded()), 0)
    }

    var rgb: V3 { V3(HalfFloat.value(red), HalfFloat.value(green), HalfFloat.value(blue)) }
    var direction: V3 { V3(Float(normal.x), Float(normal.y), Float(normal.z)) / 127 }
}

/// One job and one stream. Never attach history to the renderer, which can
/// also capture stills and unrelated shots, or to a document or viewport.
final class TemporalDenoiser {
    static let maximumPixels = 4096 * 2160
    private struct History: Sendable {
        let index: Int
        let scene: RenderScene
        let width, height: Int
        let pixels: [HistoryPixel]
    }

    private let cache: RayCache
    private let strength: Float
    private var history: History?
    private(set) var report = TemporalDenoiseReport()
    var lastIndex: Int? { history?.index }

    init(strength: Float, cache: RayCache = RayCache()) {
        self.strength = strength
        self.cache = cache
    }

    private static func continuous(_ a: RenderScene, _ b: RenderScene) -> Bool {
        let old = a.camera, now = b.camera
        guard old.isOrthographic == now.isOrthographic, old.lens == now.lens,
              old.near == now.near, old.far == now.far,
              dot(old.forward, now.forward) > 0.94, dot(old.up, now.up) > 0.94,
              (0.85...1.18).contains(now.verticalExtent / old.verticalExtent),
              length(V3(now.position - old.position)) <= 3,
              a.flash == b.flash, abs(a.fogDensity - b.fogDensity) <= max(0.0001, 0.25 * a.fogDensity),
              length(a.sunColor - b.sunColor) <= 0.25 * max(0.01, length(a.sunColor)),
              length(a.sunDirection - b.sunDirection) < 0.3 else { return false }
        return true
    }

    /// Temporal guides follow the primary-visibility pass, even when beauty
    /// already went through Metal's spatial wavelet filter. A deterministic
    /// pixel-center ray never consumes a path sample or modifies an exported AOV.
    func resolve(_ image: HDRFrame, scene: RenderScene, index: Int, cut: Bool = false,
                 samples: Int, counts: [UInt32]? = nil, warmup: Bool = false) -> HDRFrame {
        let w = image.width, h = image.height, count = w * h
        precondition(count <= Self.maximumPixels && (counts == nil || counts?.count == count))
        let old: History? = history.flatMap { past in
            !warmup && !cut && past.index + 1 == index && past.width == w && past.height == h
                && Self.continuous(past.scene, scene) ? past : nil
        }
        if old == nil { history = nil }
        let world = cache.world(scene.allDraws)
        let trace = PassTrace(scene, previous: old?.scene, world: world, width: w, height: h)
        let filter = TemporalFilter(trace: trace, world: world, width: w, height: h,
                                    current: image.pixels, history: old?.pixels ?? [], strength: strength)
        var result = old == nil ? [] : [V3](repeating: .zero, count: count)
        var rows = [SIMD2<Int>](repeating: .zero, count: h)
        var next = [HistoryPixel](repeating: HistoryPixel(), count: count)
        result.withUnsafeMutableBufferPointer { result in
        next.withUnsafeMutableBufferPointer { next in
        rows.withUnsafeMutableBufferPointer { rows in
            // Each row owns disjoint output ranges. All history reads are
            // immutable and the workers join before the next pose starts.
            nonisolated(unsafe) let output = (result, next, rows)
            let row: @Sendable (Int) -> Void = { y in
                var totals = SIMD2<Int>.zero
                for x in 0..<w {
                    let i = y * w + x, rgb = image.pixels[i]
                    let n = Int(counts?[i] ?? UInt32(samples))
                    let center = V2(Float(x) + 0.5, Float(y) + 0.5)
                    let ray = trace.ray(center)
                    if let hit = world.hit(origin: ray.origin, direction: ray.direction, minimum: ray.minimum, maximum: ray.maximum),
                       filter.eligible[hit.draw] {
                        let z = dot(ray.origin + ray.direction * hit.distance, trace.forward)
                        let covered = !filter.hasCutouts || filter.fullCoverage(center, hit: hit)
                        let guide = HistoryPixel(rgb, samples: covered ? n : 0, depth: z, hit: hit)
                        output.1[i] = guide
                        if guide.samples > 0, let tap = filter.lookup(center, ray: ray, hit: hit),
                           let mixed = filter.blend(rgb, at: i, samples: n, tap: tap) {
                            output.0[i] = mixed.rgb
                            totals.x += 1
                            if mixed.clipped { totals.y += 1 }
                            continue
                        }
                    }
                    if !output.0.isEmpty { output.0[i] = rgb }
                }
                output.2[y] = totals
            }
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: h, execute: row)
            #else
            for y in 0..<h { row(y) }
            #endif
        }}}
        history = History(index: index, scene: scene, width: w, height: h, pixels: next)
        report.historyBytes = count * MemoryLayout<HistoryPixel>.stride
        if warmup { report.warmupFrames += 1 }
        else if old == nil { report.resets += 1 }
        else {
            let totals = rows.reduce(SIMD2<Int>.zero, &+)
            report.reusedPixels += totals.x
            report.rejectedPixels += count - totals.x
            report.clippedPixels += totals.y
        }
        return old == nil ? image : HDRFrame(width: w, height: h, pixels: result)
    }
}

private struct TemporalFilter: Sendable {
    let trace: PassTrace
    let world: RayWorld
    let width, height: Int
    let current: [V3]
    let history: [HistoryPixel]
    let strength: Float
    let eligible: [Bool]
    let hasCutouts: Bool
    let matches: [Int?]

    init(trace: PassTrace, world: RayWorld, width: Int, height: Int, current: [V3], history: [HistoryPixel], strength: Float) {
        self.trace = trace
        self.world = world
        self.width = width
        self.height = height
        self.current = current
        self.history = history
        self.strength = strength
        // A single primary point cannot describe multiple layers, a cutout
        // edge, a refracted background, or the light behind a pane.
        hasCutouts = world.draws.contains {
            ($0.material.alphaCutoff > 0 && $0.material.albedo != nil) || $0.material.hasTransparentShadow
        }
        eligible = world.draws.map { draw in
            let m = draw.material
            return !m.hasTransparentShadow && m.kind.castsShadow && m.emission == .zero
        }
        matches = world.draws.enumerated().map { i, draw -> Int? in
            guard let prior = trace.previous else { return nil }
            let j: Int
            if let before = prior.match[i] { j = before }
            else {
                // Unnamed static geometry has camera motion only. A new draw
                // in the same slot is not evidence that a surface persisted.
                guard draw.object == 0, i < prior.draws.count else { return nil }
                let other = prior.draws[i]
                guard other.object == 0, draw.mesh === other.mesh, draw.scale == other.scale, draw.yaw == other.yaw,
                      length(draw.offset + prior.shift - other.offset) < 0.0001 else { return nil }
                j = i
            }
            let before = prior.draws[j], m = draw.material, b = before.material
            guard m.kind == b.kind, m.color == b.color, m.roughness == b.roughness, m.metallic == b.metallic,
                  m.albedo === b.albedo, m.normalMap === b.normalMap, m.orm === b.orm, m.alphaCutoff == b.alphaCutoff,
                  draw.mesh === before.mesh || draw.mesh.indices == before.mesh.indices else { return nil }
            return j
        }
    }

    /// A four-point coverage check sees holes even if the pixel center hit
    /// the wall behind a moving alpha-tested foreground.
    func fullCoverage(_ center: V2, hit: RayHit) -> Bool {
        for y: Float in [-0.3, 0.3] {
            for x: Float in [-0.3, 0.3] {
                let r = trace.ray(center + V2(x, y))
                if world.hit(origin: r.origin, direction: r.direction, minimum: r.minimum, maximum: r.maximum)?.draw != hit.draw {
                    return false
                }
            }
        }
        return true
    }

    struct Tap {
        let rgb: V3
        let samples, confidence: Float
    }

    func lookup(_ center: V2, ray: (origin: V3, direction: V3, minimum: Float, maximum: Float), hit: RayHit) -> Tap? {
        guard let old = matches[hit.draw],
              let back = trace.reprojection(center, origin: ray.origin, ray: ray.direction, hit: hit, world: world)
        else { return nil }
        // The motion pass is y-up. Array indices and pixel centers are y-down.
        let p = center - V2(back.motion.x, -back.motion.y)
        guard p.x >= 0.5, p.x <= Float(width) - 0.5, p.y >= 0.5, p.y <= Float(height) - 0.5 else { return nil }
        let x = Int(p.x), y = Int(p.y), i = y * width + x
        let tap = history[i]
        guard tap.draw == Int32(old), tap.samples > 0 else { return nil }
        let alignment = dot(hit.normal, tap.direction)
        guard alignment > 0.94 else { return nil }
        let dz = abs(tap.depth - back.depth) / max(0.0001, back.depth)
        guard dz < 0.012 else { return nil }
        // Reserve one pixel either side of silhouettes and cutouts. A center
        // hit alone does not guarantee that the old beauty covered this surface.
        for j in max(0, y - 1)...min(height - 1, y + 1) {
            for k in max(0, x - 1)...min(width - 1, x + 1) {
                let neighbor = history[j * width + k]
                if neighbor.draw != tap.draw || neighbor.samples == 0 || abs(neighbor.depth - tap.depth) > 0.04 * tap.depth { return nil }
            }
        }
        let offset = p - V2(Float(x) + 0.5, Float(y) + 0.5)
        let spatial = 1 - 0.65 * (offset.x * offset.x + offset.y * offset.y)
        let motion = 1 / (1 + 0.015 * abs(back.motion.x) + 0.015 * abs(back.motion.y))
        let confidence = spatial * motion * saturate((alignment - 0.94) / 0.05) * (1 - dz / 0.012)
        if offset == .zero { return Tap(rgb: tap.rgb, samples: Float(tap.samples), confidence: confidence) }
        // The silhouette test above covers every bilinear contributor. Check
        // the new normal and predicted depth at each contributing tap too.
        let fx = abs(offset.x), fy = abs(offset.y)
        var rgb = V3.zero, weight: Float = 0, inverse: Float = 0
        for j in 0...1 {
            for k in 0...1 {
                let factor = (k == 0 ? 1 - fx : fx) * (j == 0 ? 1 - fy : fy)
                if factor == 0 { continue }
                let u = x + (offset.x < 0 ? -k : k), v = y + (offset.y < 0 ? -j : j)
                guard (0..<width).contains(u), (0..<height).contains(v) else { continue }
                let q = history[v * width + u]
                guard dot(hit.normal, q.direction) > 0.94, abs(q.depth - back.depth) < 0.012 * back.depth else { continue }
                rgb += q.rgb * factor
                inverse += factor * factor / Float(q.samples)
                weight += factor
            }
        }
        guard weight > 0.75 else { return nil }
        return Tap(rgb: rgb / weight, samples: weight * weight / inverse, confidence: confidence * weight)
    }

    /// A high-sample estimate gets more weight. Limit both stale highlights
    /// and changing shadows to this frame's local scene-linear support.
    func blend(_ rgb: V3, at i: Int, samples: Int, tap: Tap) -> (rgb: V3, clipped: Bool)? {
        let x = i % width, y = i / width
        var lower = rgb, upper = rgb
        for j in max(0, y - 1)...min(height - 1, y + 1) {
            for k in max(0, x - 1)...min(width - 1, x + 1) {
                let c = current[j * width + k]
                lower = lower.replacing(with: c, where: c .< lower)
                upper = upper.replacing(with: c, where: c .> upper)
            }
        }
        let previous = tap.rgb
        let delta = rgb - previous
        let difference = dot(delta, delta)
        let scale = dot(rgb, rgb) + dot(previous, previous) + 0.0001
        guard difference < 0.30 * scale else { return nil }
        let consistency = 1 - difference / (0.30 * scale)
        let weight = min(0.65, tap.samples / (tap.samples + Float(samples)))
        let fraction = weight * strength * tap.confidence * consistency
        let padding = (V3(abs(rgb.x), abs(rgb.y), abs(rgb.z)) * 0.08 + V3(repeating: 0.001)) / Float(samples).squareRoot()
        let clipped = previous.clamped(lowerBound: lower - padding, upperBound: upper + padding)
        return (mix(rgb, clipped, fraction), clipped != previous)
    }
}
