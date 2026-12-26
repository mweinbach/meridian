import Foundation

/// Solid contact in the volume's local frame. The centre is the pose
/// at the *end* of the tick. Translation is swept over the interval.
public struct LiquidObstacle: Sendable {
    public var center, velocity: V3
    private let half, x, y, z, extent, angular: V3
    private let sphere: Float
    // Keep the full query body out of the hot box/sphere value and share
    // its immutable geometry across all translated substep poses.
    private final class Geometry: Sendable {
        let body: RigidBody
        init(_ body: RigidBody) { self.body = body }
    }
    private var geometry: Geometry?
    /// Only assigned when a Game links this contact to a dynamic body.
    var bodyIndex: Int?
    /// The struck face can be a welded child of the body receiving momentum.
    var collider: String?
    /// Fraction of blocked hydraulic work that can excite this boundary.
    var coupling = 1.0

    public init(center: V3, radius: Float, velocity: V3 = .zero) {
        self.init(center: center, half: V3(repeating: radius), sphere: radius,
                  basis: Basis(pitch: 0, yaw: 0, roll: 0), velocity: velocity, angular: .zero)
    }

    public init(center: V3, size: V3, pitch: Float = 0, yaw: Float = 0, roll: Float = 0,
                velocity: V3 = .zero, angularVelocity: V3 = .zero) {
        self.init(center: center, half: size * 0.5, sphere: 0,
                  basis: Basis(pitch: pitch, yaw: yaw, roll: roll), velocity: velocity, angular: angularVelocity)
    }

    init(_ entity: Entity, relativeTo tank: Entity, inherited: RigidMotion? = nil, shape: ColliderShape? = nil) {
        let local = Basis(tank)
        let shape = shape ?? ColliderShape(primitive: entity)
        var query: RigidBody?
        let world = Basis(entity)
        if let shape {
            // Query relative to the mass centre, in tank axes, at the
            // accepted end pose. RigidBody normally rewinds kinematics.
            var body = RigidBody(entity, prescribed: RigidMotion(), shape: shape)
            body.position = .zero
            body.orient(tank.rotation.conjugate * body.orientation)
            query = body
        }
        let half = shape.map { V3($0.half) } ?? entity.scale * 0.5
        let rotation = query?.basis ?? Basis(x: local.inverse(world.x), y: local.inverse(world.y), z: local.inverse(world.z))
        let velocity = inherited?.linear ?? entity.velocity
        let omega = inherited?.angular ?? D3(entity.body?.angularVelocity ?? V3(0, -entity.spin, 0))
        let offset = shape.map { world.rotate($0.center) } ?? .zero
        self.init(center: V3(local.inverse(entity.position - tank.position + offset)),
                  half: half, sphere: entity.body?.shape == .sphere ? half.min() : 0,
                  basis: rotation, velocity: V3(local.inverse(velocity - tank.velocity)),
                  angular: V3(local.inverse(omega)))
        collider = entity.id
        geometry = query.map(Geometry.init)
    }

    private init(center: V3, half: V3, sphere: Float, basis: Basis, velocity: V3, angular: V3) {
        self.center = center
        self.half = half
        self.sphere = sphere
        self.velocity = velocity
        self.angular = angular
        x = V3(basis.x)
        y = V3(basis.y)
        z = V3(basis.z)
        extent = sphere > 0 ? V3(repeating: sphere) :
            V3(basis.x.absolute * Double(half.x) + basis.y.absolute * Double(half.y) + basis.z.absolute * Double(half.z))
    }

    func intersects(halfSize: V3, dt: Float) -> Bool {
        guard half.min() > 0, D3(half).inWorld, D3(velocity).inWorld, D3(angular).inWorld else { return false }
        let r = halfSize + extent, start = center - velocity * dt
        return (0..<3).allSatisfy { min(center[$0], start[$0]) <= r[$0] && max(center[$0], start[$0]) >= -r[$0] }
    }

    private func local(_ p: V3) -> V3 { V3(dot(p, x), dot(p, y), dot(p, z)) }
    private func rotate(_ p: V3) -> V3 { x * p.x + y * p.y + z * p.z }

    /// A parcel of radius `padding` against the actual collider. Queries
    /// and normals use tank axes throughout, including mesh edge normals.
    func contact(_ point: V3, padding: Float) -> (normal: V3, depth: Float)? {
        let d = point - center
        guard abs(d.x) < extent.x + padding, abs(d.y) < extent.y + padding,
              abs(d.z) < extent.z + padding else { return nil }
        if sphere > 0 {
            let r = sphere + padding, distance = length(d)
            guard distance < r else { return nil }
            return (distance > 1e-8 ? d / distance : V3(0, 1, 0), r - distance)
        }
        if let geometry {
            let body = geometry.body, p = D3(d)
            if let surface = body.mesh {
                guard let hit = body.meshTouch(surface, from: p, to: p, skin: Double(padding)) else { return nil }
                return (V3(hit.normal), Float((hit.point - p).projected(on: hit.normal)))
            }
            let hit = body.surface(at: p)
            guard hit.distance < Double(padding) else { return nil }
            return (V3(hit.normal), padding - Float(hit.distance))
        }
        let p = local(d)
        let v = p - p.clamped(lowerBound: -half, upperBound: half)
        let distance = length(v)
        guard distance < padding else { return nil }
        if distance > 1e-8 { return (rotate(v / distance), padding - distance) }
        let depth = half - V3(abs(p.x), abs(p.y), abs(p.z))
        let axis = depth.x <= min(depth.y, depth.z) ? 0 : (depth.y <= depth.z ? 1 : 2)
        var normal = V3.zero
        normal[axis] = copysignf(1, p[axis])
        return (rotate(normal), depth[axis] + padding)
    }

    /// A newly placed solid can pin a particle directly against the floor,
    /// leaving no free component of the contact normal. Convexity gives a
    /// single exit along each axis. Pick the closest one inside the tank.
    func exitWhenPinned(_ point: V3, padding: Float, limit: V3) -> V3 {
        var best = point, distance = Float.infinity
        for axis in 0..<3 {
            for end in [-limit[axis], limit[axis]] {
                var outside = point, inside = point
                outside[axis] = end
                guard contact(outside, padding: padding) == nil else { continue }
                for _ in 0..<16 {
                    let mid = (inside + outside) * 0.5
                    if contact(mid, padding: padding) == nil { outside = mid } else { inside = mid }
                }
                let travel = abs(point[axis] - outside[axis])
                if travel < distance { best = outside; distance = travel }
            }
        }
        return best
    }

    /// The fluid CFL limit bounds its own travel. A fast moving solid can
    /// still pass right through a particle, so sweep the relative segment.
    func swept(_ point: V3, from previous: V3, dt: Float, padding: Float) -> V3 {
        let start = previous - center + velocity * dt
        let travel = point - center - start
        let a = dot(travel, travel)
        if let geometry {
            let end = point - center, reach = extent + padding
            guard (0..<3).allSatisfy({ min(start[$0], end[$0]) <= reach[$0] &&
                max(start[$0], end[$0]) >= -reach[$0] }) else { return point }
            let body = geometry.body
            if let surface = body.mesh {
                guard let hit = body.meshTouch(surface, from: D3(start), to: D3(end), skin: Double(padding)) else { return point }
                return point + V3(hit.point - D3(end))
            }
            guard a > padding * padding,
                  let hit = body.firstTouch(from: D3(start), to: D3(end), skin: Double(padding)) else { return point }
            let axis = V3(hit.normal), approach = dot(travel, axis)
            guard approach < 0 else { return point }
            return point - axis * (approach * Float(1 - hit.fraction))
        }
        guard a > padding * padding else { return point }
        let fraction: Float, normal: V3
        if sphere > 0 {
            let b = dot(start, travel), r = sphere + padding
            let c = dot(start, start) - r * r
            let discriminant = b * b - a * c
            guard b < 0, c >= 0, discriminant >= 0 else { return point }
            fraction = c / (-b + discriminant.squareRoot())
            guard fraction <= 1 else { return point }
            normal = normalized(start + travel * fraction)
        } else {
            // Sweep through the conservative box expanded by the particle
            // radius. Resting and slow contacts use the exact rounded corners.
            let p = local(start), d = local(travel), h = half + padding
            var enter = -Float.infinity, leave: Float = 1, face = 0
            for axis in 0..<3 {
                if abs(d[axis]) < 1e-10 {
                    if abs(p[axis]) > h[axis] { return point }
                    continue
                }
                let t0 = (-h[axis] - p[axis]) / d[axis], t1 = (h[axis] - p[axis]) / d[axis]
                if min(t0, t1) > enter { enter = min(t0, t1); face = axis }
                leave = min(leave, max(t0, t1))
            }
            guard enter >= 0, enter <= leave else { return point }
            fraction = enter
            var n = V3.zero
            n[face] = -copysignf(1, d[face])
            normal = rotate(n)
        }
        return point - normal * (dot(travel, normal) * (1 - fraction))
    }

    func surfaceVelocity(at point: V3) -> V3 { velocity + cross(angular, point - center) }
}
