import Foundation

/// Reconstruct optical properties on a coarse tank-local lattice. The
/// sampling radius is independent of the contour LOD, so zooming the
/// camera cannot create foam or change the energy in a jet.
struct LiquidSurfaceFlow {
    private struct Moment {
        var momentum = V4.zero
        var energy = V2.zero
        var air: Float = 0
    }

    private let origin: V3
    private let scale: Float
    private let row, plane: Int
    private let flow: [V2]
    private let current: [V4]
    /// XZ displacement and mean velocity of the conserved set of parcels.
    let transport: V4

    init(_ state: LiquidState, settings: LiquidSettings, trackCurrent: Bool = false) {
        scale = 1 / (1.35 * settings.spacing)
        origin = (settings.size * (0.5 * scale)).rounded(.up) + 2
        row = 2 * Int(origin.x) + 1
        plane = row * (2 * Int(origin.y) + 1)
        var moments = [Moment](repeating: Moment(), count: plane * (2 * Int(origin.z) + 1))
        let downDirection = normalized(settings.gravity)
        let history = (settings.spray ?? 0) > 0 ? state.spray?.foam : nil
        var sum = SIMD4<Double>.zero
        for i in state.positions.indices {
            let p = state.positions[i] * scale + origin, v = state.velocities[i]
            if trackCurrent {
                let point = state.positions[i]
                sum += SIMD4<Double>(V4(point.x, point.z, v.x, v.z))
            }
            let down = max(0, dot(v, downDirection))
            let energy = V2(dot(v, v), down * down)
            for z in (Int(p.z) - 1)...(Int(p.z) + 2) {
                let dz = Float(z) - p.z
                for y in (Int(p.y) - 1)...(Int(p.y) + 2) {
                    let dy = Float(y) - p.y
                    let span = 4 - dz * dz - dy * dy
                    if span <= 0 { continue }
                    for x in (Int(p.x) - 1)...(Int(p.x) + 2) {
                        let dx = Float(x) - p.x, q = span - dx * dx
                        if q <= 0 { continue }
                        let j = z * plane + y * row + x, w = q * q * q
                        moments[j].momentum += V4(v, 1) * w
                        moments[j].energy += energy * w
                        if let history { moments[j].air += history[i] * w }
                    }
                }
            }
        }
        // The seed lattice centers unused horizontal space on each side.
        // Reconstruct its centroid on demand, without per-parcel history.
        let rest = (settings.fillMax + settings.fillMin - 1) * (0.5 * settings.size)
        transport = V4(sum / Double(max(1, state.positions.count))) - V4(rest.x, rest.z, 0, 0)

        let head = max(0.05, length(settings.gravity) * settings.spacing)
        let gain = settings.aeration ?? 0
        var currents = [V4]()
        if trackCurrent { currents.reserveCapacity(moments.count) }
        flow = moments.map { sample in
            let m = sample.momentum
            guard m.w > 0.1 else {
                if trackCurrent { currents.append(.zero) }
                return .zero
            }
            let mean = V3(m.x, m.y, m.z) / m.w
            if trackCurrent { currents.append(V4(mean, 1)) }
            let energy = sample.energy / m.w
            // Subtract coherent motion. Plunging flow entrains the most
            // air, with a smaller contribution from shear in a fast jet.
            let variance = max(0, energy.x - dot(mean, mean))
            let mixing = saturate(variance / head - 0.08)
            let plunge = saturate(2 * energy.y / head)
            let speed = energy.x.squareRoot()
            let shear = saturate(8 * variance / head - 0.08) * saturate((speed - 0.8) / 1.4)
            let entrained = gain * max(mixing * plunge, 0.32 * shear)
            return V2(speed, max(entrained, sample.air / m.w))
        }
        current = currents
    }

    func sample(_ position: V3) -> V2 { interpolate(flow, at: position) }
    func velocity(at position: V3) -> V3 {
        // Empty neighbors do not brake a drop in flight.
        let sample = interpolate(current, at: position)
        return sample.w > 0 ? V3(sample.x, sample.y, sample.z) / sample.w : .zero
    }

    private func interpolate<T: SIMD>(_ field: [T], at position: V3) -> T where T.Scalar == Float {
        let p = position * scale + origin, base = p.rounded(.down), t = p - base
        let i = Int(base.x) + row * Int(base.y) + plane * Int(base.z)
        func layer(_ j: Int) -> T {
            let a = field[j] + (field[j + 1] - field[j]) * t.x
            let b = field[j + row] + (field[j + row + 1] - field[j + row]) * t.x
            return a + (b - a) * t.y
        }
        let a = layer(i)
        return a + (layer(i + plane) - a) * t.z
    }
}
