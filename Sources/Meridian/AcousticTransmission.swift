import Foundation

/// Losses are positive decibels relative to an unobstructed ray in a
/// homogeneous medium. No geometric spreading, source gain or late return.
public struct AcousticPath: Encodable, Sendable {
    public let distance, delaySeconds: Double
    public let barriers: Int
    public let loss250Hz, loss4000Hz: Double
    public let liquidDistance, receiverSpeed: Double
    public let interfaceCrossings: Int
    public let interfaceLossDB: Double
    public internal(set) var reflections: [AcousticReflection] = []

    var transmission: AcousticTransmission {
        guard barriers > 0 || interfaceCrossings > 0 else { return .open }
        // Fit a single 48 kHz low-pass to the two band powers. Its squared
        // response is 1 / (1 + k * 4 sin²(πf/fs)), k = (1-a)/a².
        let ratio = pow(10, (loss250Hz - loss4000Hz) / 10)
        let k = max(0, (1 - ratio) / max(1e-8, ratio * Self.high - Self.low))
        let alpha = 2 / (1 + sqrt(1 + 4 * k))
        let dc = min(1, sqrt(pow(10, -loss250Hz / 10) * (1 + k * Self.low)))
        return AcousticTransmission(gain: Float(dc), filter: Float(alpha))
    }

    private static let low = 4 * pow(sin(.pi * 250.0 / 48_000), 2.0)
    private static let high = 4 * pow(sin(.pi * 4000.0 / 48_000), 2.0)
}

struct AcousticTransmission: Sendable, Equatable {
    let gain, filter: Float
    static let open = Self(gain: 1, filter: 1)
}

extension Game {
    /// Measure the real collision shapes along the ray. A source's own
    /// contact pair is exempt. An opening in a broken wall remains open.
    public func acousticPath(from ear: D3, to point: D3, clearance: Double = 0.02,
                             excluding a: String? = nil, and b: String? = nil,
                             includeReflections: Bool = true, atInterface: Bool = false,
                             surfaceNormal: D3? = nil) -> AcousticPath {
        let ray = point - ear, length = ray.norm
        let flight = acousticFlight(from: ear, to: point, atInterface: atInterface)
        let speed = flight.receiver.speed
        var count = 0, through = SIMD2<Double>(repeating: 1), detour = 0.0
        let bands = SIMD2<Double>(250, 4000)
        if length > max(0, clearance) {
            let mid = ear + 0.5 * ray, extent = ray.absolute * 0.5
            let impedance = flight.receiver.impedance
            let shellA = a.flatMap { entities[$0] }.map { structuralShell(of: $0).id }
            let shellB = b.flatMap { entities[$0] }.map { structuralShell(of: $0).id }
            collisionIndex.visit(self, low: mid - extent, high: mid + extent) { entity in
                guard entity.id != a, entity.id != b, entity.body?.kind != .trigger else { return }
                let shape = CharacterObstacle(entity)
                guard let (t, n) = shape.intersect(origin: ear, segment: ray),
                      length * (1 - t) > clearance else { return }
                let shell = structuralShell(of: entity)
                guard shell.id != shellA, shell.id != shellB else { return }
                let cosine = abs(n.projected(on: ray)) / length
                let screen = shape.screen(at: ear + t * ray, normal: n)
                let thickness = shell.wallThickness.map(Double.init) ?? screen.thickness
                let matter = physicalMaterial(of: shell)
                let areaMass = matter.density * thickness * Double(shell.body?.solidFraction ?? 1)
                // Mass law relative to the medium at the listener.
                let reactance = bands * (.pi * areaMass * cosine / impedance)
                through /= 1 + reactance * reactance
                let d = t * length
                let extra = hypot(d, screen.edge) + hypot(length - d, screen.edge) - length
                detour = max(detour, extra)
                count += 1
            }
            if terrain?.blocksSegment(from: ear, to: point) == true {
                // The terrain query reports a blocked segment without a
                // silhouette. Treat the ground as opaque with one edge.
                through = .zero
                detour = max(detour, min(1, length * 0.25))
                count += 1
            }
        }
        if count > 0 {
            // Finite barriers also pass long wavelengths around the closest
            // edge. Use the largest obstruction for the shared indirect path.
            let around = 1 / (3 + bands * (40 * detour / speed))
            through += (1 - through) * around
        }
        var path = AcousticPath(distance: length, delaySeconds: flight.seconds, barriers: count,
                                loss250Hz: flight.loss - 10 * log10(through.x),
                                loss4000Hz: flight.loss - 10 * log10(through.y),
                                liquidDistance: flight.liquidDistance, receiverSpeed: speed,
                                interfaceCrossings: flight.interfaces, interfaceLossDB: flight.loss)
        // A single mirror source assumes one medium along both legs.
        if includeReflections && flight.interfaces == 0 {
            let normal = atInterface ? surfaceNormal.map { flight.receiver.isLiquid ? -$0 : $0 } : nil
            path.reflections = reflectedPaths(from: ear, to: point, excluding: a, and: b,
                                             medium: flight.receiver, emittingNormal: normal)
        }
        return path
    }

}

private extension CharacterObstacle {
    /// Width of the struck face and distance from the hit to its nearest edge.
    func screen(at hit: D3, normal: D3) -> (thickness: Double, edge: Double) {
        let local = basis.inverse(hit - center).absolute
        if sphere > 0 { return (2 * sphere, sphere) }
        let n = basis.inverse(normal).absolute
        let axis = n.x >= max(n.y, n.z) ? 0 : n.y >= n.z ? 1 : 2
        let gaps = half - local
        return (2 * half[axis], max(0, min(gaps[(axis + 1) % 3], gaps[(axis + 2) % 3])))
    }
}
