import Foundation

/// Optical markers of water already represented by the equal-mass solve.
/// Foam follows stable parcel IDs. A flying marker has no independent mass,
/// discharge, contact impulse or sound source.
public struct LiquidSpray: Codable, Equatable, Sendable {
    public static let capacity = 2_048
    static let birthsPerTick = 128

    public struct Drop: Codable, Equatable, Sendable {
        public internal(set) var position, velocity: V3
        public let radius: Float
        public internal(set) var remaining: Float
        /// A substep can end less than one radius from the source. Wait
        /// until the tracer clears the sheet before testing for re-entry.
        public internal(set) var detached = false
    }

    public internal(set) var foam: [Float] = []
    public private(set) var drops: [Drop] = []
    public var foamParcels: Int { foam.lazy.filter { $0 > 0 }.count }
    private var sequence: UInt32 = 0
    private var births = 0
    private enum CodingKeys: String, CodingKey { case foam, drops, sequence }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.foam == rhs.foam && lhs.drops == rhs.drops && lhs.sequence == rhs.sequence
    }

    func valid(for settings: LiquidSettings) -> Bool {
        guard foam.count == settings.particleCount, drops.count <= Self.capacity,
              foam.allSatisfy({ (0...1).contains($0) }) else { return false }
        let half = settings.size * 0.5
        return drops.allSatisfy { d in
            d.remaining > 0 && d.remaining <= 1 && d.radius > 0 && d.radius <= 0.1 * settings.spacing &&
            length(d.velocity) <= 100.01 && (0..<3).allSatisfy { abs(d.position[$0]) <= half[$0] - d.radius }
        }
    }

    mutating func beginTick(count: Int) {
        births = 0
        if foam.isEmpty { foam = Array(repeating: 0, count: count) }
        // Decay on the scene clock, independently of pressure iterations and
        // bake substeps. Avoid a never-ending tail of subnormal values.
        let decay = exp2f(-Float(Game.timeStep) / 0.55)
        for i in foam.indices where foam[i] > 0 {
            let amount = foam[i] * decay
            foam[i] = amount < 0.001 ? 0 : amount
        }
    }

    /// Incoming normal or mixing work per mass is speed²/2. To tear a
    /// spherical drop from the sheet, first overcome gravity over one radius,
    /// the new interface (3σ/ρr per mass) and viscous damping at that scale.
    mutating func impact(_ i: Int, at point: V3, axis: V3, speed2: Float, exposure: Float,
                         settings: LiquidSettings) {
        guard exposure > 0, let gain = settings.spray, gain > 0 else { return }
        let h = settings.spacing, gravity = length(settings.gravity)
        let head = max(0.01, gravity * h)
        let strength = saturate((speed2 / head - 0.16) * 0.5) * gain * exposure
        guard strength > 0 else { return }
        foam[i] += (1 - foam[i]) * strength
        guard births < Self.birthsPerTick, drops.count < Self.capacity else { return }

        // A fixed sequence, independent of the camera and render LOD.
        sequence &+= 1
        var seed = sequence &* 0x9e3779b9
        seed = (seed ^ (seed >> 16)) &* 0x7feb352d
        seed ^= seed >> 15
        guard Float(seed & 255) < strength * 256 else { return }
        let radius = h * (0.025 + Float((seed >> 8) & 255) * (0.045 / 255))
        let surface = 6 * (settings.surfaceTension ?? 0.073) / (Float(settings.massDensity) * radius)
        let damping = 2 * Float(settings.kinematicViscosity ?? 0) * speed2.squareRoot() / radius
        let excess = speed2 - 2 * gravity * radius - surface - damping
        guard excess > 0, dot(axis, axis) > 0.99 else { return }
        let tangent = normalized(cross(axis, abs(axis.y) < 0.9 ? V3(0,1,0) : V3(1,0,0)))
        let angle = Float(seed >> 16) * (2 * .pi / 65536)
        let lateral = tangent * cosf(angle) + cross(axis, tangent) * sinf(angle)
        let speed = min(100, excess.squareRoot())
        let velocity = (0.83 * axis + 0.44 * lateral) * speed
        drops.append(Drop(position: point, velocity: velocity, radius: radius,
                          remaining: min(0.8, 0.2 + 0.12 * speed)))
        births += 1
    }

    /// Reuse the actual swept collider query. End the tracer on a solid,
    /// even if that solid passed through the entire segment this substep.
    mutating func fly(force: V3, dt: Float, contacts: [LiquidObstacle], halfSize: V3) {
        var kept = 0
        flight: for i in drops.indices {
            var drop = drops[i]
            drop.remaining -= dt
            guard drop.remaining > 0 else { continue }
            let accelerated = drop.velocity + force * dt
            let speed = length(accelerated)
            drop.velocity = speed > 100 ? accelerated * (100 / speed) : accelerated
            let next = drop.position + (drops[i].velocity + drop.velocity) * (0.5 * dt)
            guard (0..<3).allSatisfy({ abs(next[$0]) <= halfSize[$0] - drop.radius }) else { continue }
            for solid in contacts {
                if solid.swept(next, from: drop.position, dt: dt, padding: drop.radius) != next ||
                   solid.contact(next, padding: drop.radius) != nil { continue flight }
            }
            drop.position = next
            drops[kept] = drop
            kept += 1
        }
        drops.removeLast(drops.count - kept)
    }

    mutating func absorb(cells: [Int], parcel: (V3, Int) -> Int?) {
        var kept = 0
        for i in drops.indices {
            var drop = drops[i]
            let near = parcel(drop.position, cells[i])
            if let j = near, drop.detached {
                foam[j] += 0.12 * (1 - foam[j])
                continue
            }
            if near == nil { drop.detached = true }
            drops[kept] = drop
            kept += 1
        }
        drops.removeLast(drops.count - kept)
    }

    func draw(tank: Entity, eye: D3) -> Draw? {
        guard !drops.isEmpty else { return nil }
        let frame = Basis(tank), offset = tank.position - eye
        var mesh = MeshBuilder(vertices: drops.count * 12, triangles: drops.count * 20)
        for drop in drops where drop.detached {
            let p = V3(offset + frame.rotate(D3(drop.position)))
            let coverage = min(1, 1400 * drop.radius / max(0.1, length(p)))
            guard coverage > 0.1 else { continue }
            let v = V3(frame.rotate(D3(drop.velocity)))
            BreakerSpray.bead(p, v, drop.radius, 0.53 * coverage * min(1, 12 * drop.remaining), &mesh,
                              above: -.infinity, airborne: true, air: 0.24)
        }
        guard !mesh.indices.isEmpty else { return nil }
        return Draw(mesh: mesh.build(), material: Material(color: V3(0.57, 0.74, 0.79), roughness: 0.07,
                                                            kind: .whitewater), offset: .zero)
    }
}
