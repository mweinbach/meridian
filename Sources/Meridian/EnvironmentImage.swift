import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// What a renderer needs to sanity-check an environment, measured on the
/// pixels written. Radiance is solid-angle weighted; directions are world.
public struct EnvironmentReport: Codable, Sendable, Equatable {
    public let width, height: Int
    public let meanRadiance: V3
    /// Brightest pixel's luminance and the direction through it.
    public let peakRadiance: Float
    public let peakDirection: V3
    /// Irradiance on an upward-facing surface: π times the mean radiance of a uniform sky.
    public let upwardIrradiance: V3
    /// The luminance-weighted mean direction of arriving light, or zero for an even sky.
    public let dominantDirection: V3
    /// How strongly light favours `dominantDirection`, 0 (even) ... 1 (a single point).
    public let directionality: Float
    public let sun: EnvironmentDiscReport?
    public let moon: EnvironmentDiscReport?

    /// Measure any equirectangular image, generated or captured.
    public init(_ image: HDRFrame, sun: EnvironmentDiscReport? = nil, moon: EnvironmentDiscReport? = nil) {
        width = image.width
        height = image.height
        var rows = [(total: SIMD3<Double>, up: SIMD3<Double>, vector: SIMD3<Double>, energy: Double, peak: Float, at: Int)](
            repeating: (.zero, .zero, .zero, 0, -1, 0), count: image.height)
        rows.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer.baseAddress!
            let w = image.width, h = image.height
            DispatchQueue.concurrentPerform(iterations: h) { row in
                let omega = EnvironmentColor.pixelSolidAngle(row: row, width: w, height: h)
                var total = SIMD3<Double>.zero, vector = SIMD3<Double>.zero, energy = 0.0
                var peak: Float = -1, at = row * w
                for column in 0..<w {
                    let c = image.pixels[row * w + column]
                    let value = SIMD3<Double>(c) * omega
                    total += value
                    let d = EnvironmentColor.panorama(u: (Float(column) + 0.5) / Float(w), v: (Float(row) + 0.5) / Float(h))
                    let y = Double(EnvironmentColor.luminance(c)) * omega
                    vector += SIMD3<Double>(d) * y
                    energy += y
                    let l = EnvironmentColor.luminance(c)
                    if l > peak { peak = l; at = row * w + column }
                }
                let up = max(0.0, Double(sin((0.5 - (Double(row) + 0.5) / Double(h)) * .pi)))
                out[row] = (total, total * up, vector, energy, peak, at)
            }
        }
        var total = SIMD3<Double>.zero, up = SIMD3<Double>.zero, vector = SIMD3<Double>.zero, energy = 0.0
        var peak: Float = -1, at = 0
        for row in rows {
            total += row.total
            up += row.up
            vector += row.vector
            energy += row.energy
            if row.peak > peak { peak = row.peak; at = row.at }
        }
        meanRadiance = V3(total / (4 * .pi))
        upwardIrradiance = V3(up)
        peakRadiance = max(0, peak)
        peakDirection = EnvironmentColor.panorama(u: (Float(at % width) + 0.5) / Float(width),
                                                   v: (Float(at / width) + 0.5) / Float(height))
        let strength = (vector * vector).sum().squareRoot()
        directionality = energy > 0 ? Float(strength / energy) : 0
        dominantDirection = strength > 1e-12 && directionality > 0.01 ? V3(vector / strength) : .zero
        self.sun = sun
        self.moon = moon
    }
}

/// A generated panorama and its measurements.
public struct GeneratedEnvironment: Sendable {
    public let image: HDRFrame
    public let report: EnvironmentReport
}

extension EnvironmentRecipe {
    /// Draw the recipe. The same recipe gives the same pixels on every run
    /// and for any number of threads: each pixel depends only on its own
    /// direction, and every sum runs in a fixed order.
    public func generate() throws -> GeneratedEnvironment {
        try validate()
        let w = width, h = height
        let sunLayer = sun.map { EnvironmentDisc($0, moon: false, fallback: nil) }
        let background = EnvironmentBackground(self, sunLight: sunLayer?.irradiance)
        var sunDisc = sun.map { EnvironmentDisc($0, moon: false, fallback: background.transmittedSun) }
        var moonDisc = moon.map { EnvironmentDisc($0, moon: true, fallback: nil) }
        let lights = (self.lights ?? []).map(StudioEmitter.init)
        let grounded = ground != nil || background.hasImplicitGround
        let pixel = Float.pi / Float(h)

        // Sky light for the clouds, measured on a coarse grid of the background.
        var skyIrradiance = SIMD3<Double>.zero
        for j in 0..<16 {
            for i in 0..<64 {
                let v = (Float(j) + 0.5) / 32, d = EnvironmentColor.panorama(u: (Float(i) + 0.5) / 64, v: v)
                skyIrradiance += SIMD3<Double>(background.radiance(d)) * Double(d.y)
                    * EnvironmentColor.pixelSolidAngle(row: j, width: 64, height: 32)
            }
        }
        let cloudSun = sunDisc.map { $0.irradiance * softwareSmooth(-0.03, 0.05, $0.direction.y) } ?? .zero
        let clouds = self.clouds.map {
            EnvironmentClouds($0, seed: seed($0.seed, salt: 1), sun: sunDisc?.direction ?? sunDirection ?? V3(0, 1, 0),
                              sunlight: cloudSun, ambient: V3(skyIrradiance / .pi))
        }

        var pixels = [V3](repeating: .zero, count: w * h)
        var cover = [Float](repeating: 1, count: clouds == nil ? 0 : w * h / 2)
        pixels.withUnsafeMutableBufferPointer { image in
            cover.withUnsafeMutableBufferPointer { kept in
                nonisolated(unsafe) let out = image.baseAddress!, through = kept.baseAddress
                DispatchQueue.concurrentPerform(iterations: h) { row in
                    let upper = row < h / 2
                    let v = (Float(row) + 0.5) / Float(h)
                    let elevation = (0.5 - v) * .pi
                    for column in 0..<w {
                        let u = (Float(column) + 0.5) / Float(w)
                        let d = EnvironmentColor.panorama(u: u, v: v)
                        var value = V3.zero
                        if upper || !grounded {
                            value = background.radiance(d)
                            if upper, let clouds {
                                let (composite, kept) = clouds.over(value, d, pixel: pixel)
                                value = composite
                                through![row * w + column] = kept
                            }
                        }
                        if !lights.isEmpty {
                            let du = V3(cosf(u * 2 * .pi - .pi), 0, sinf(u * 2 * .pi - .pi)) * (2 * .pi / Float(w) * cosf(elevation))
                            let dv = normalized(cross(du == .zero ? V3(1, 0, 0) : du, d)) * pixel
                            for light in lights { value += light.sample(d, du: du, dv: dv, margin: 2 * pixel) }
                        }
                        out[row * w + column] = value
                    }
                }
            }
        }

        // Stars and discs sit behind the clouds and, when there is ground, above the horizon.
        func deposit(_ index: Int, _ light: V3) {
            if grounded && index >= w * h / 2 { return }
            let kept = clouds == nil || index >= w * h / 2 ? 1 : cover[index]
            pixels[index] += light * kept
        }
        if let stars = self.stars {
            let field = EnvironmentStars(stars, seed: seed(stars.seed, salt: 2))
            for star in field.stars() {
                let (azimuth, elevation) = EnvironmentColor.angles(star.direction)
                let x = (0.5 + azimuth / 360) * Float(w) - 0.5, y = (0.5 - elevation / 180) * Float(h) - 0.5
                let x0 = Int(x.rounded(.down)), y0 = Int(y.rounded(.down))
                let fx = x - Float(x0), fy = y - Float(y0)
                for (dx, dy, weight) in [(0, 0, (1 - fx) * (1 - fy)), (1, 0, fx * (1 - fy)), (0, 1, (1 - fx) * fy), (1, 1, fx * fy)] {
                    let row = min(h - 1, max(0, y0 + dy)), column = (((x0 + dx) % w) + w) % w
                    let omega = Float(EnvironmentColor.pixelSolidAngle(row: row, width: w, height: h))
                    deposit(row * w + column, star.light * (weight / omega))
                }
            }
        }
        var requested: (sun: Float?, moon: Float?) = (nil, nil)
        for moon in [true, false] {
            guard var disc = moon ? moonDisc : sunDisc else { continue }
            let original = disc.radius * 360 / .pi
            var cells = disc.footprint(width: w, height: h)
            // Widen a disc whose face would pass the half-float limit; its
            // irradiance, and so its light on the scene, stays the same.
            let cap = Self.peakRadiance * 0.9
            for _ in 0..<12 {
                let peak = (cells.map(\.weight).max() ?? 0) * disc.irradiance.max()
                guard peak > cap else { break }
                disc.radius *= min(4, (peak / cap).squareRoot() * 1.03)
                cells = disc.footprint(width: w, height: h)
            }
            if disc.inImage { for cell in cells { deposit(cell.index, disc.irradiance * cell.weight) } }
            if moon { moonDisc = disc; requested.moon = original } else { sunDisc = disc; requested.sun = original }
        }

        if grounded { applyGround(&pixels, background: background) }
        let image = HDRFrame(width: w, height: h, pixels: pixels)
        return GeneratedEnvironment(image: image, report: EnvironmentReport(
            image, sun: sunDisc?.report(requested: requested.sun), moon: moonDisc?.report(requested: requested.moon)))
    }

    /// Fill the lower hemisphere with ground lit by the finished upper one,
    /// blended into the sky at the horizon and mirrored when polished.
    private func applyGround(_ pixels: inout [V3], background: EnvironmentBackground) {
        let w = width, h = height
        var irradiance = SIMD3<Double>.zero
        for row in 0..<(h / 2) {
            let omega = EnvironmentColor.pixelSolidAngle(row: row, width: w, height: h)
            let up = sin((0.5 - (Double(row) + 0.5) / Double(h)) * .pi)
            var line = SIMD3<Double>.zero
            for column in 0..<w { line += SIMD3<Double>(pixels[row * w + column]) }
            irradiance += line * omega * up
        }
        let albedo = ground?.color ?? V3(repeating: sky?.groundAlbedo ?? 0.3)
        let mirror = ground?.mirror ?? 0
        let haze = (ground?.haze ?? 3) * .pi / 180
        let lit = albedo * V3(irradiance / .pi) * (1 - mirror)
        pixels.withUnsafeMutableBufferPointer { image in
            nonisolated(unsafe) let out = image.baseAddress!
            DispatchQueue.concurrentPerform(iterations: h / 2) { k in
                let row = h / 2 + k, mirrored = h / 2 - 1 - k
                let v = (Float(row) + 0.5) / Float(h)
                let depression = (v - 0.5) * .pi
                let blend = haze > 0 ? expf(-depression / haze) : 0
                for column in 0..<w {
                    let d = EnvironmentColor.panorama(u: (Float(column) + 0.5) / Float(w), v: v)
                    let horizon = background.radiance(normalized(V3(d.x, 0, d.z)))
                    let floor = lit + out[mirrored * w + column] * mirror
                    // Lights below the horizon were drawn in the first pass and stay in front.
                    out[row * w + column] += mix(floor, horizon, blend)
                }
            }
        }
    }
}
