import Foundation

/// Bedding layers: the surface stands out or sinks back by a different
/// amount in each layer, and pinches in where one layer meets the next, as
/// sandstone and shale weather in a cliff. Layers are flat sheets `thickness`
/// apart across `normal`, waved a little by noise so their edges are not ruled.
///
/// The pinch at a seam is a groove with a round floor, `seam` of half a
/// layer wide on each side. It was once a cut that narrowed to a point, far
/// thinner at its foot than any cell: the mesh caught it at one vertex and
/// missed it at the next, and the seam came out as a row of spikes. A seam
/// of 0 still gives that cut.
final class FormStrata: FormDisplace, @unchecked Sendable {
    let normal: V3
    let thickness, scale, seam: Float
    let seed: UInt32
    let wave: FormNoise

    init(child: FormField, normal: V3, thickness: Float, amplitude: Float, seed: UInt32, seam: Float = 0.25) {
        self.normal = normalized(normal)
        self.thickness = thickness
        self.seed = seed
        self.seam = max(0, min(1, seam))
        scale = amplitude
        wave = FormNoise(kind: .fbm, seed: seed ^ 0x5bd1_e995, frequency: 0.35 / thickness, octaves: 2)
        super.init(child: child, amplitude: amplitude)
    }

    /// How far each layer stands out, the same for every point in it: a hard
    /// bed 0.7...1 of the amplitude, or a soft one 0...0.3 that weathers back.
    @inline(__always) private func stand(_ layer: Int32) -> Float {
        var h = UInt32(bitPattern: layer) &* 0x9e37_79b9 ^ seed &* 0x85eb_ca6b
        h ^= h >> 15
        h &*= 0x2c1b_3c6d
        h ^= h >> 12
        let u = Float(h >> 8) * 0x1p-24
        return u < 0.6 ? 0.7 + 0.5 * u : (u - 0.6) * 0.75
    }

    override func offset(_ p: V3) -> Float {
        let height = (dot(p, normal) + wave.value(p) * thickness * 0.3) / thickness
        let layer = height.rounded(.down), within = height - layer
        let amount = scale * stand(Int32(truncatingIfNeeded: Int64(max(-2e9, min(2e9, layer)))))
        // 1 across most of a layer, falling to 0 at its two seams, so each bed shows a flat face.
        let s = 2 * within - 1
        guard seam > 0 else {
            let s2 = s * s, s4 = s2 * s2
            return amount * (1 - s4 * s4)
        }
        // Level at the seam and level again where the face begins: a groove with a round floor and round shoulders.
        let x = min(1, (1 - Swift.abs(s)) / seam)
        return amount * x * x * (3 - 2 * x)
    }

    /// The seam profile changes by at most 16 per layer when cut to a point and 3 over its width
    /// when round, and the wave tilts the layers a little.
    override var steepness: Float {
        Swift.abs(scale) * ((seam > 0 ? 3 / seam : 16) / thickness) * (1 + wave.slope * thickness * 0.3)
    }

    override func rebuilt(around child: FormField) -> FormField? {
        FormStrata(child: child, normal: normal, thickness: thickness, amplitude: scale, seed: seed, seam: seam)
    }
}

enum FormFracture {
    /// A solid cut by `count` flat faces at seeded angles, each taking off up
    /// to `depth` metres from the box round the solid: a broken stone or a
    /// quarried block. `blend` softens the edges where faces meet.
    static func cut(_ child: FormField, count: Int, depth: Float, seed: UInt32, blend: Float) -> FormField {
        let box = child.bounds, middle = (box.low + box.high) * 0.5, half = (box.high - box.low) * 0.5
        var state = UInt64(seed) &* 0x9e37_79b9_7f4a_7c15 &+ 0x2545_f491_4f6c_dd1d
        func unit() -> Float {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return Float((z ^ (z >> 31)) >> 40) * 0x1p-24
        }
        var cuts: [FormField] = [child]
        for _ in 0..<count {
            let z = unit() * 2 - 1, a = unit() * 2 * .pi, r = (1 - z * z).squareRoot()
            let n = V3(r * cosf(a), z, r * sinf(a))
            // The ellipsoid's reach along n, less a seeded share of the depth.
            let reach = length(n * half)
            let offset = dot(middle, n) + reach - depth * (0.35 + 0.65 * unit())
            cuts.append(FormPlane(normal: n, offset: offset))
        }
        return FormCombine(.intersection, cuts, blend: blend)
    }
}
