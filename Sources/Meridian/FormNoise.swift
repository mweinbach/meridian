import Foundation

/// Seeded 3D noise in -1...1 for displacing a form. The same seed and point
/// give the same value on every machine: the lattice hash is integer only.
struct FormNoise: Sendable, Equatable {
    enum Kind: String, Sendable, CaseIterable { case fbm, ridged, cellular }

    var kind: Kind = .fbm
    var seed: UInt32 = 1
    /// Features per metre of the first octave.
    var frequency: Float = 1
    var octaves = 4
    var lacunarity: Float = 2
    var gain: Float = 0.5

    @inline(__always) private static func hash(_ x: Int32, _ y: Int32, _ z: Int32, _ seed: UInt32) -> UInt32 {
        var h = UInt32(bitPattern: x) &* 0x8da6_b343 ^ UInt32(bitPattern: y) &* 0xd816_3841
            ^ UInt32(bitPattern: z) &* 0xcb1a_b31f ^ seed &* 0x9e37_79b9
        h ^= h >> 16
        h &*= 0x85eb_ca6b
        h ^= h >> 13
        h &*= 0xc2b2_ae35
        h ^= h >> 16
        return h
    }

    @inline(__always) private static func unit(_ h: UInt32) -> Float { Float(h >> 8) * 0x1p-24 }

    /// A lattice coordinate that wraps rather than traps far from the origin.
    @inline(__always) private static func lattice(_ v: Float) -> Int32 {
        v.isFinite ? Int32(truncatingIfNeeded: Int64(max(-9e18, min(9e18, v)))) : 0
    }

    /// Lattice values in -1...1 joined by a quintic fade, so normals stay smooth.
    private static func value(_ p: V3, _ seed: UInt32) -> Float {
        let cell = p.rounded(.down), t = p - cell
        let x = lattice(cell.x), y = lattice(cell.y), z = lattice(cell.z)
        let f = t * t * t * (t * (t * 6 - 15) + 10)
        func corner(_ i: Int32, _ j: Int32, _ k: Int32) -> Float { unit(hash(x &+ i, y &+ j, z &+ k, seed)) * 2 - 1 }
        func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
        let x00 = lerp(corner(0, 0, 0), corner(1, 0, 0), f.x), x10 = lerp(corner(0, 1, 0), corner(1, 1, 0), f.x)
        let x01 = lerp(corner(0, 0, 1), corner(1, 0, 1), f.x), x11 = lerp(corner(0, 1, 1), corner(1, 1, 1), f.x)
        return lerp(lerp(x00, x10, f.y), lerp(x01, x11, f.y), f.z)
    }

    /// Distance to the nearest of one scattered point per unit cell, as -1...1.
    private static func cells(_ p: V3, _ seed: UInt32) -> Float {
        let cell = p.rounded(.down)
        let x = lattice(cell.x), y = lattice(cell.y), z = lattice(cell.z)
        var best = Float.infinity
        for k in Int32(-1)...1 { for j in Int32(-1)...1 { for i in Int32(-1)...1 {
            let h = hash(x &+ i, y &+ j, z &+ k, seed)
            let site = cell + V3(Float(i), Float(j), Float(k))
                + V3(unit(h), unit(h &* 0x9e37_79b9 ^ 0x68bc_21eb), unit(h &* 0x85eb_ca6b ^ 0x02e5_be93))
            let d = p - site
            best = min(best, dot(d, d))
        } } }
        return min(1, best.squareRoot() * 1.6 - 1)
    }

    /// Sum of the octave weights, for bringing the total back to -1...1.
    private var weight: Float { (0..<octaves).reduce(Float(0)) { $0 + powf(gain, Float($1)) } }

    func value(_ point: V3) -> Float {
        var p = point * frequency, amplitude: Float = 1, total: Float = 0
        for octave in 0..<octaves {
            let s = seed &+ UInt32(octave) &* 0x632b_e5ab
            switch kind {
            case .fbm: total += amplitude * FormNoise.value(p, s)
            case .ridged: total += amplitude * (1 - 2 * Swift.abs(FormNoise.value(p, s)))
            case .cellular: total += amplitude * FormNoise.cells(p, s)
            }
            p *= lacunarity
            amplitude *= gain
        }
        return total / weight
    }

    /// Ceiling on how fast `value` changes per metre.
    var slope: Float {
        // Value noise: the fade's steepest slope 1.875 times a lattice step of 2, on each of three axes.
        let one: Float = kind == .cellular ? 1.6 : (kind == .ridged ? 2 : 1) * 1.875 * 2 * Float(3).squareRoot()
        var total: Float = 0, f = frequency, a: Float = 1
        for _ in 0..<octaves { total += a * f * one; f *= lacunarity; a *= gain }
        return total / weight
    }
}

/// Push a surface in and out along its own distance by a pattern in -1...1
/// times an amplitude. Positive values push outward.
class FormDisplace: FormWrapper, @unchecked Sendable {
    let amplitude: Float

    init(child: FormField, amplitude: Float) {
        self.amplitude = Swift.abs(amplitude)
        super.init(child: child, bounds: child.bounds.expanded(by: Swift.abs(amplitude)),
                   guardBox: child.guardBox?.expanded(by: Swift.abs(amplitude)))
    }

    /// The offset in metres at a point, within ±amplitude.
    func offset(_ p: V3) -> Float { 0 }
    /// Ceiling on how fast the offset changes per metre.
    var steepness: Float { 0 }

    override func distance(_ p: V3) -> Float { child.distance(p) - offset(p) }

    override func range(_ p: V3, _ r: Float) -> (low: Float, high: Float) {
        let v = child.range(p, r), swing = steepness * r
        // A small ball sees the pattern move little; a large one sees all of it.
        if swing >= 2 * amplitude { return (v.low - amplitude, v.high + amplitude) }
        let t = offset(p)
        return (v.low - min(amplitude, t + swing), v.high - max(-amplitude, t - swing))
    }

    override func childRegion(_ box: FormBounds, _ window: Float) -> (FormBounds, Float)? { (box, window + amplitude) }
}

final class FormNoiseDisplace: FormDisplace, @unchecked Sendable {
    let noise: FormNoise
    let scale: Float

    init(child: FormField, noise: FormNoise, amplitude: Float) {
        self.noise = noise
        scale = amplitude
        super.init(child: child, amplitude: amplitude)
    }
    override func offset(_ p: V3) -> Float { noise.value(p) * scale }
    override var steepness: Float { noise.slope * Swift.abs(scale) }
    override func rebuilt(around child: FormField) -> FormField? {
        FormNoiseDisplace(child: child, noise: noise, amplitude: scale)
    }
}

/// Displace by a height map laid over the form by a projection.
final class FormMapDisplace: FormDisplace, @unchecked Sendable {
    enum Projection: String, Sendable, CaseIterable { case planar, cylindrical, spherical }

    let map: Texture2D
    let projection: Projection
    let axis, channel: Int
    /// Metres per repeat (planar and along a cylinder), the map level read, and the value that leaves the surface in place.
    let size: V2
    let level, midpoint, scale, rate: Float

    init(child: FormField, map: Texture2D, projection: Projection, axis: Int, channel: Int, size: V2,
         amplitude: Float, midpoint: Float, detail: Float) {
        self.map = map
        self.projection = projection
        self.axis = axis
        self.channel = channel
        self.size = size
        self.midpoint = midpoint
        scale = amplitude
        // Read the level whose texels are no finer than the mesh, so the map cannot alias.
        let base = map.levels[0]
        let texel = min(size.x / Float(base.width), size.y / Float(base.height))
        level = max(0, min(Float(map.levels.count - 1), log2f(max(detail / texel, 1))))
        let picked = map.levels[Int(level)]
        var steepest: Float = 0
        let pixels = picked.pixels, w = picked.width, h = picked.height
        for y in 0..<h { for x in 0..<w {
            let v = pixels[y * w + x][channel]
            steepest = max(steepest, Swift.abs(pixels[y * w + (x + 1) % w][channel] - v) * Float(w) / size.x,
                           Swift.abs(pixels[((y + 1) % h) * w + x][channel] - v) * Float(h) / size.y)
        } }
        rate = steepest * 1.5 * Swift.abs(amplitude)
        super.init(child: child, amplitude: Swift.abs(amplitude) * max(midpoint, 1 - midpoint))
    }

    override func offset(_ p: V3) -> Float {
        let u = (axis + 1) % 3, v = (axis + 2) % 3
        let uv: V2
        switch projection {
        case .planar: uv = (axis == 0 ? V2(p.z, -p.y) : axis == 1 ? V2(p.x, p.z) : V2(p.x, -p.y)) / size
        case .cylindrical: uv = V2(atan2f(p[v], p[u]) / (2 * .pi) + 0.5, p[axis] / size.y)
        case .spherical:
            let r = max(length(p), 1e-9)
            uv = V2(atan2f(p[v], p[u]) / (2 * .pi) + 0.5, acosf(max(-1, min(1, p[axis] / r))) / .pi)
        }
        return (map.sample(uv, lod: level)[channel] - midpoint) * scale
    }

    /// Wrapped projections squeeze the map near their axis, where no bound holds.
    override var steepness: Float { projection == .planar ? rate : .infinity }

    override func rebuilt(around child: FormField) -> FormField? {
        FormMapDisplace(child: child, map: map, projection: projection, axis: axis, channel: channel, size: size,
                        amplitude: scale, midpoint: midpoint, detail: 0, copying: self)
    }

    /// Reuse another field's measured level and rate rather than scanning the map again.
    private init(child: FormField, map: Texture2D, projection: Projection, axis: Int, channel: Int, size: V2,
                 amplitude: Float, midpoint: Float, detail: Float, copying other: FormMapDisplace) {
        self.map = map
        self.projection = projection
        self.axis = axis
        self.channel = channel
        self.size = size
        self.midpoint = midpoint
        scale = amplitude
        level = other.level
        rate = other.rate
        super.init(child: child, amplitude: other.amplitude)
    }
}
