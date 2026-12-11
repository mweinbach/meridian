import Foundation

/// Two directional bands of capillary-gravity waves. Evolve in frequency
/// space at the simulation time so a seek, a camera cut, and a second view
/// of the same tick all see the same water. The long swells and hydrostatics
/// stay in WaveField. This field supplies the shorter optical slopes.
enum WindSea {
    static let side = 128
    private struct Mode: Sendable {
        let positive, negative: Int
        let axis, phase, signedNumber, amplitude: V2
    }
    private static let roots: [V2] = (0..<(side / 2)).map { k in
        let angle = 2 * Float.pi * Float(k) / Float(side)
        return V2(cosf(angle), sinf(angle))
    }

    private static let spectrum: [Mode] = {
        // One half plane suffices. Fill both conjugates at bit-reversed
        // addresses, avoiding a permutation pass for either FFT axis.
        let reversed = (0..<side).map { k in
            var v = k, r = 0
            for _ in 0..<side.trailingZeroBitCount { r = (r << 1) | (v & 1); v >>= 1 }
            return r
        }
        func index(_ i: Int, _ j: Int) -> Int {
            reversed[j & (side - 1)] * side + reversed[i & (side - 1)]
        }
        var seed: UInt32 = 0x8e172b51
        func random() -> Float {
            seed &+= 0x9e3779b9
            var a = seed
            a = (a ^ (a >> 16)) &* 0x21f0aaad
            a = (a ^ (a >> 15)) &* 0x735a2d97
            return (Float((a ^ (a >> 15)) >> 9) + 0.5) / 8388608
        }
        var modes = [Mode](), power = V2.zero
        let half = side / 2
        for j in (1 - half)..<half {
            for i in 0..<half where i > 0 || j > 0 {
                let r = Float(i*i + j*j).squareRoot()
                // Equal slope energy per octave, with overlap between
                // the 16 m and 2 m domains and a soft Nyquist cutoff.
                let taper = softwareSmooth(3, 7.5, r) * (1 - softwareSmooth(39, 59, r)) / r
                guard taper > 0 else { continue }
                let d = V2(Float(i), Float(j)) / r
                let spread = 0.10 + 0.90 * d.x * d.x
                let a = sqrtf(-logf(random())) * spread * taper
                let b = sqrtf(-logf(random())) * sqrtf(spread) * taper
                let energy = V2(a, b)
                let k = 2 * Float.pi * r / 16
                // Store the signed spatial frequency only. Both worlds
                // share one random spectrum even when their gravity differs.
                let numbers = V2(random() < 0.07 ? -k : k, random() < 0.16 ? -8*k : 8*k)
                let phase = V2(random(), random()) * (2 * .pi)
                modes.append(Mode(positive: index(i, j), negative: index(-i, -j),
                                  axis: d, phase: phase, signedNumber: numbers, amplitude: energy))
                power += energy * energy
            }
        }
        // Each conjugate pair contributes 2*A² to the mean-square
        // gradient. Encode a unit RMS in a quarter of the texture range.
        let gain = 0.25 / (2 * power).squareRoot()
        return modes.map { Mode(positive: $0.positive, negative: $0.negative, axis: $0.axis,
                                 phase: $0.phase, signedNumber: $0.signedNumber, amplitude: $0.amplitude * gain) }
    }()

    /// An unscaled, radix-2 inverse transform. Each complex lane holds the
    /// X derivative in its real part and Z derivative in its imaginary part.
    private static func transform(_ a: UnsafeMutableBufferPointer<V4>, stride: Int, pitch: Int) {
        var span = 1
        while span < side {
            let step = side / (2 * span)
            for k in 0..<span {
                let w = roots[k * step]
                var column = k * stride
                while column < side * stride {
                    let end = column + side * pitch
                    var i = column
                    while i < end {
                        let j = i + span * stride
                        let u = a[i], v = a[j]
                        let t = v * w.x + V4(-v.y, v.x, -v.w, v.z) * w.y
                        a[i] = u + t
                        a[j] = u - t
                        i += pitch
                    }
                    column += 2 * span * stride
                }
            }
            span *= 2
        }
    }

    static func slopes(seconds: Double, gravity: Float = Float(WorldPhysics.standardGravity),
                       waterDensity: Float = 1000, surfaceTension: Double = WorldPhysics.standardTension,
                       kinematicViscosity: Float = 0) -> Texture2D {
        // ω² = g k + σ k³ / ρ. Water's surface tension (0.073 N/m)
        // still propagates short ripples in the absence of gravity.
        let tension = Float(surfaceTension / Double(waterDensity))
        var pixels = [V4](repeating: .zero, count: side * side)
        pixels.withUnsafeMutableBufferPointer { a in
            for m in spectrum {
                let k = pointwiseMax(m.signedNumber, -m.signedNumber)
                let magnitude = (k * (gravity + tension * k * k)).squareRoot()
                let rate = V2(copysignf(magnitude.x,m.signedNumber.x),copysignf(magnitude.y,m.signedNumber.y))
                let phase = SIMD2<Double>(m.phase) - SIMD2<Double>(rate) * seconds
                let x = phase.x, y = phase.y
                var strength = m.amplitude
                if kinematicViscosity > 0 {
                    strength.x *= WorldPhysics.rippleTransfer(k: k.x, omega: magnitude.x, viscosity: kinematicViscosity)
                    strength.y *= WorldPhysics.rippleTransfer(k: k.y, omega: magnitude.y, viscosity: kinematicViscosity)
                }
                let re = V2(Float(cos(x)), Float(cos(y))) * strength
                let im = V2(Float(sin(x)), Float(sin(y))) * strength
                let dx = -im * m.axis.x, dz = -im * m.axis.y
                let rx = re * m.axis.x, rz = re * m.axis.y
                a[m.positive] = V4(dx.x - rz.x, dz.x + rx.x, dx.y - rz.y, dz.y + rx.y)
                a[m.negative] = V4(dx.x + rz.x, dz.x - rx.x, dx.y + rz.y, dz.y - rx.y)
            }
            transform(a, stride: 1, pitch: side)
            transform(a, stride: side, pitch: 1)
            for i in a.indices { a[i] = 0.5 - a[i] }
        }
        return Texture2D(base: Texture2D.Level(validatedWidth: side, height: side, pixels: pixels))
    }

    /// Integrate the two slope spectra to obtain a periodic displacement
    /// tile. Conjugate symmetry gives two independent real height fields
    /// in one transform. They are normalized to unit RMS for material baking.
    static let rippleHeights: [V2] = {
        var values = [V4](repeating: .zero, count: side * side)
        var energy = V2.zero
        for m in spectrum {
            let amplitude = m.amplitude / pointwiseMax(m.signedNumber, -m.signedNumber)
            let h = V4(cosf(m.phase.x), sinf(m.phase.x), cosf(m.phase.y), sinf(m.phase.y))
                * V4(amplitude.x, amplitude.x, amplitude.y, amplitude.y)
            values[m.positive] = h
            values[m.negative] = V4(h.x, -h.y, h.z, -h.w)
            energy += 2 * amplitude * amplitude
        }
        values.withUnsafeMutableBufferPointer { a in
            transform(a, stride: 1, pitch: side)
            transform(a, stride: side, pitch: 1)
        }
        let amplitude = energy.squareRoot()
        return values.map { V2($0.x, $0.z) / amplitude }
    }()

    /// Raster and ray shading use the same two bands. Only the pixel's
    /// projected footprint changes between a primary and a secondary ray.
    static func sample(_ map: Texture2D, at point: V2, axis: V2, speed: Float, normal: V3,
                       pixel: Float, footprint: Float, gust: Float, crest: Float)
        -> (slope: V2, bias: Float, fine: V2, variance: Float) {
        let across = V2(-axis.y, axis.x)
        let p = point + V2(normal.x, normal.z) * 0.14
        let uv = V2((p * axis).sum(), (p * across).sum()) / 16
        let width = max(0.0001, pixel)
        let size = sqrtf(width * min(5 * width, max(width, footprint)))
        let mip = log2f(size * 8)
        let a = map.sample(uv, lod: mip)
        let gravity = V2(a.x, a.y) * 4 - 2
        let blend = (axis * 0.895 + across * 0.446) * 256 + 0.5
        let side = V2(floorf(blend.x), floorf(blend.y)) / 256
        let tangent = V2(-side.y, side.x)
        let other = V2((p * side).sum(), (p * tangent).sum()) / 16
        let c = map.sample(other + V2(0.49, 0.62), lod: mip)
        let secondary = V2(c.x, c.y) * 4 - 2
        let b = map.sample(uv * 8 + gravity * 0.006, lod: mip + 3)
        let fine = V2(b.z, b.w) * 4 - 2
        let variance = (0.003 + 0.00512 * speed) * softwareSmooth(0, 0.7, speed)
        let amplitude = sqrtf(variance) * (0.77 + 0.46 * gust + 0.19 * crest)
        let tilt = (gravity * 0.68 + fine * 0.63) * amplitude
        let crossWave = (side * secondary.x + tangent * secondary.y) * (0.385 * amplitude)
        let bias = variance * (0.35 + 1.47 * softwareSmooth(0.027, 0.50, size))
        return (axis * tilt.x + across * tilt.y + crossWave, bias, fine, variance)
    }

    /// A repeating film of air pockets. Store fine and coarse coverage
    /// separately from their cell walls so the shader can erode a patch
    /// into filaments. Average coverage in the mip chain, not distance.
    static let foam: Texture2D = {
        let n = 384
        func cells(_ count: Int, _ seed: UInt32) -> [V2] {
            var state = seed
            func sample() -> Float {
                state = state &* 1664525 &+ 1013904223
                return Float(state >> 8) * (1 / 16777216.0)
            }
            let sites = (0..<(count*count)).map { _ in V2(sample(), sample()) * 0.92 + 0.04 }
            var out = [V2]()
            out.reserveCapacity(n*n)
            for y in 0..<n {
                for x in 0..<n {
                    let p = (V2(Float(x), Float(y)) + 0.5) * (Float(count) / Float(n))
                    let ix = Int(p.x), iy = Int(p.y)
                    var a: Float = 9, b: Float = 9
                    for j in (iy-1)...(iy+1) {
                        for i in (ix-1)...(ix+1) {
                            let site = sites[((j + count) % count)*count + ((i + count) % count)]
                            let d = p - site - V2(Float(i), Float(j))
                            let r = (d*d).sum()
                            b = min(b, max(a, r))
                            a = min(a, r)
                        }
                    }
                    let gap = b.squareRoot() - a.squareRoot()
                    let film = 1 - softwareSmooth(0.017, 0.107, gap)
                    let bubble = 1 - softwareSmooth(0.032, 0.114, abs(a.squareRoot() - 0.185))
                    out.append(V2(film, bubble))
                }
            }
            return out
        }
        let large = cells(16, 0xbcaa7ae8), small = cells(53, 0x6e540be1)
        let pixels = large.indices.map { i in V4(large[i].x, large[i].y, small[i].x, small[i].y) }
        return Texture2D(base: Texture2D.Level(validatedWidth: n, height: n, pixels: pixels))
    }()
}
