import Foundation

/// Amplitude decay rates are in reciprocal seconds. The radiation term is
/// part of total damping, so a good radiator cannot ring indefinitely.
public struct ContactMode: Encodable, Equatable, Sendable {
    public let frequencyHz, decayRate, radiationRate, participation: Double
    public let addedMassPerArea: Double
    public var decay60Seconds: Double { log(1000) / decayRate }
}

extension ContactExcitation {
    public func modes(of body: ContactRadiator) -> [ContactMode] {
        var result = [ContactMode]()
        visitModes(body) { _, mode in result.append(mode) }
        return result
    }

    func visitModes(_ body: ContactRadiator, _ consume: (Int, ContactMode) -> Void) {
        let air = WorldPhysics(airTemperature: airTemperature ?? 20, airPressure: airPressure)
        body.visitModes(air: air, loading: { film, limit, _ in
            waterDensity * loadedDepth(film: film, limit: limit)
        }, consume)
    }
}

extension ContactRadiator {
    // A rectangular flexural approximation with a through-axis component.
    // Use the two longest spans for bending. Modes above the output band
    // do not fold back into the audible range. The local strike point can
    // suppress a node without changing the body's natural frequencies.
    func visitModes(air: WorldPhysics, loading: (Double, Double, Double) -> Double,
                    _ consume: (Int, ContactMode) -> Void) {
        let body = self
        guard air.isValid, body.resonantMaterial.isValid else { return }
        let size = D3(body.size)
        guard size.min() > 0, size.max().isFinite else { return }
        let h = size.x <= min(size.y, size.z) ? 0 : size.y <= size.z ? 1 : 2
        var i = (h + 1) % 3, j = (h + 2) % 3
        if size[i] < size[j] { swap(&i, &j) }
        let a = size[i], b = size[j], m = body.resonantMaterial
        let point = D3(body.localPoint)
        let u = max(0, min(1, 0.5 + point[i] / a))
        let v = max(0, min(1, 0.5 + point[j] / b))
        let propagation = m.waveSpeed
        let gauge = body.wallThickness ?? size[h]
        let bending = 0.5 * Double.pi * propagation * gauge / sqrt(12 * (1 - m.poissonRatio * m.poissonRatio))
        let ax = bending / (a * a), az = bending / (b * b)
        let order = max(1, ceil(sqrt(42 / max(1e-8, ax + az))))
        // The pair absorbs energy during compression. After separation
        // the member rings with its own loss and the fluid it carries.
        let film = min(0.001, 0.00035 + body.material.roughness) * (1 - body.material.porosity)
        let dryMass = body.meshStrike.map { $0.mass / $0.area } ?? (m.density * gauge)
        guard dryMass > 0, dryMass.isFinite else { return }
        // Sample increasingly short bending wavelengths in both spans.
        let dx = SIMD8<Double>(0, 1, 0, 2, 3, 2, 5, 0)
        let dz = SIMD8<Double>(0, 0, 1, 1, 0, 2, 3, 0)
        for k in 0..<8 {
            let x = order + dx[k], z = order + dz[k]
            let dry: Double, mode: Double, patch: Double
            if let resolved = body.meshStrike {
                guard k < resolved.frequenciesHz.count, k < resolved.coupling.count else { break }
                dry = resolved.frequenciesHz[k]
                mode = Double(resolved.coupling[k]) * sqrt(resolved.mass)
                patch = resolved.area / Double(k + 2)
            } else if let ring = body.circumferentialFrequency(mode: k + 2) {
                let fraction = max(0, min(1, 0.5 + point.y / size.y))
                // Exciting the open end couples more bending energy than
                // a strike immediately beside the supporting flange.
                mode = 1 - fraction * fraction
                dry = ring
                patch = .pi * (body.ringRadius ?? 0) * size.y / Double(k + 2)
            } else {
                dry = k == 7 ? propagation / (2 * a) : ax * x * x + az * z * z
                patch = k == 7 ? b * gauge : a * b / (x * z)
                mode = k == 7 ? cos(.pi * u) : sin(.pi * x * u) * sin(.pi * z * v)
            }
            let addedMass = loading(film, b / .pi, dry)
            let massRatio = addedMass / dryMass
            let f = dry / sqrt(1 + massRatio)
            guard f >= 23 && f < 17_500, mode.isFinite else { continue }
            let lossFactor = min(1, m.lossFactor + 0.16 * massRatio / (1 + massRatio))
            // Approximate one coherent antinode by a disk of equal area.
            // The small-piston resistance scales as (ka)² / 2 and approaches
            // the air impedance for a large patch relative to wavelength.
            let ka = 2 * Double.pi * f * sqrt(patch / .pi) / air.soundSpeed
            let efficiency = ka * ka / (2 + ka * ka)
            let arealMass = dryMass * (1 + massRatio)
            let radiation = air.airDensity * air.soundSpeed * efficiency / (2 * arealMass)
            let internalLoss = Double.pi * f * lossFactor + 5 * m.porosity
            let shape = body.meshStrike == nil ? 0.16 + 0.84 * abs(mode) : min(8, abs(mode))
            let response = shape * (1 - 0.75 * m.porosity) / sqrt(1 + f / 2700)
            consume(k, ContactMode(frequencyHz: f, decayRate: max(2.5, internalLoss + radiation),
                                   radiationRate: radiation, participation: response, addedMassPerArea: addedMass))
        }
    }
}
