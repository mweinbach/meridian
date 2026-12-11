import Foundation

/// The fluid solvers are incompressible at their own time scale. Pressure
/// propagation uses an effective bulk modulus instead of their CFL speed.
struct AcousticMedium: Equatable {
    let density, speed: Double
    let isLiquid: Bool
    var impedance: Double { density * speed }

    func transmittedPower(to other: Self) -> Double {
        let a = impedance, b = other.impedance
        return 4 * a * b / ((a + b) * (a + b))
    }

    init(air: WorldPhysics) {
        density = air.airDensity
        speed = air.soundSpeed
        isLiquid = false
    }

    init(liquidDensity: Double) {
        density = liquidDensity
        speed = sqrt(PhysicalMaterial.preset(.water).youngModulus / density)
        isLiquid = true
    }
}

struct AcousticFlight {
    let receiver: AcousticMedium
    var seconds = 0.0, liquidDistance = 0.0
    var interfaces = 0, loss = 0.0

    mutating func cross(from a: AcousticMedium, to b: AcousticMedium) {
        guard a != b else { return }
        // Energy transmission at normal incidence. The mixer uses the
        // square root of the transmitted intensity as its amplitude.
        loss -= 10 * log10(a.transmittedPower(to: b))
        interfaces += 1
    }

    mutating func add(_ distance: Double, in phase: AcousticMedium) {
        seconds += distance / phase.speed
        if phase.isLiquid { liquidDistance += distance }
    }
}

extension Game {
    func soundMedium(at point: D3) -> AcousticMedium {
        if let water = fluidContact(at: point) { return AcousticMedium(liquidDensity: water.density) }
        return AcousticMedium(air: physics)
    }

    /// Bounded straight-ray quadrature. The endpoint probes retain thin
    /// submerged intervals. Bisect changes instead of rounding a waterline
    /// to the nearest sample. All positions stay relative to the ear.
    func acousticFlight(from ear: D3, to point: D3, atInterface: Bool) -> AcousticFlight {
        let ray = point - ear, length = ray.norm
        func medium(_ t: Double) -> AcousticMedium {
            soundMedium(at: ear + ray * t)
        }
        let receiver = medium(0)
        var result = AcousticFlight(receiver: receiver)
        guard length > 0, length.isFinite else { return result }
        // An exposed interface emits to both sides. Its energy centroid
        // can be below its real emission face. Use the outgoing medium,
        // avoiding a second transmission loss at that same interface.
        if atInterface {
            result.add(length, in: receiver)
            return result
        }
        let source = medium(1)
        if !receiver.isLiquid && !source.isLiquid && orderedBasins.isEmpty && liquidIDs?.isEmpty == true {
            result.add(length, in: receiver)
            return result
        }
        // No more than 24 coarse probes and four resolved boundaries on
        // a path. A small isolated pocket between probes may be missed.
        let samples = Int(max(4, min(24, ceil(length / 0.2))))
        var current = receiver, start = 0.0
        for i in 1...samples {
            let t = Double(i) / Double(samples)
            let next = i == samples ? source : medium(t)
            if current == next { continue }
            var a = Double(i-1) / Double(samples), b = t
            for _ in 0..<12 {
                let mid = (a+b) * 0.5
                if medium(mid) == current { a = mid } else { b = mid }
            }
            let boundary = (a+b) * 0.5
            result.add(length * (boundary - start), in: current)
            result.cross(from: current, to: next)
            current = next
            start = boundary
            if result.interfaces == 4 { break }
        }
        result.add(length * (1 - start), in: current)
        return result
    }
}
