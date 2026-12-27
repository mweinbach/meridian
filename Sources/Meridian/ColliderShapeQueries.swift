import Foundation

/// A shape to sweep through the scene or to test for overlap with it.
public struct QueryShape: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable { case box, sphere, capsule, cylinder }
    public var kind: Kind
    /// Full dimensions in metres, read as an entity's scale would be.
    public var size: V3
    /// Long axis of a capsule or a cylinder. Y when omitted.
    public var axis: ColliderSettings.Axis?
    public var orientation: Quaternion

    public init(_ kind: Kind, size: V3, axis: ColliderSettings.Axis? = nil, orientation: Quaternion = .identity) {
        self.kind = kind
        self.size = size
        self.axis = axis
        self.orientation = orientation
    }

    public var isValid: Bool {
        (0..<3).allSatisfy { (0.000001...1e9).contains(size[$0]) } && orientation.isValid
            && (axis == nil || kind == .capsule || kind == .cylinder)
    }

    func body(at position: D3) -> RigidBody {
        let shape = Body.Shape(rawValue: kind.rawValue), settings = axis.map { ColliderSettings(axis: $0) }
        var entity = Entity(id: "", position: position, scale: size, body: Body(kind: .kinematic, shape: shape, collider: settings))
        entity.orientation = orientation
        return RigidBody(entity, prescribed: RigidMotion())
    }
}

/// One collider a query shape overlaps, by its deepest point.
public struct ColliderOverlap: Codable, Equatable, Sendable {
    public let id: String
    /// Midway through the overlap at its deepest point.
    public let point: D3
    /// From the collider towards the shape: the way out.
    public let normal: V3
    public let depth: Double
    public var triangle: Int? = nil
    public var part: Int? = nil
}

/// A moving convex shape against one collider, by conservative advancement.
/// Everything is relative to the collider's position.
struct ShapeCast {
    struct Hit {
        var fraction: Double
        /// On the collider's surface, pointing against the motion.
        var normal, point: D3
        var triangle, part: Int?
    }
    private var solver = ConvexSolver()

    /// First touch of `mover` travelling by `travel` with the collider.
    mutating func strike(_ mover: ConvexProxy, travel: D3, on target: RigidBody, reach: D3 = .zero) -> Hit? {
        let scale = target.half.norm + reach.norm + mover.radius
        var best: Hit?
        if let surface = target.mesh {
            let origin = target.basis.inverse(mover.origin), path = target.basis.inverse(travel)
            var margin = D3(repeating: mover.radius)
            for i in 0..<3 {
                for j in 0..<3 { margin[i] += abs((target.basis[i] * mover.basis[j]).sum()) * reach[j] }
            }
            let ray = mover.radius == 0 && reach == .zero
            surface.tree.along(origin, path, margin: margin, { t in
                let (a, b, c) = surface.triangle(t)
                var hit: Hit?
                if ray {
                    hit = Self.pierce(origin, path, a, b, c, twoSided: surface.twoSided, limit: best?.fraction ?? 1)
                    if var found = hit {
                        found.normal = target.basis.rotate(found.normal)
                        found.point = mover.origin + travel * found.fraction
                        hit = found
                    }
                } else {
                    var n = target.basis.rotate(surface.normals[t])
                    var v = (target.basis.rotate(a), target.basis.rotate(b), target.basis.rotate(c))
                    if (travel * n).sum() >= 0 {
                        guard surface.twoSided, (travel * n).sum() > 0 else { return }
                        n = -n
                        swap(&v.1, &v.2)
                    }
                    hit = advance(mover, ConvexProxy(triangle: v.0, v.1, v.2, index: t), travel, scale: scale,
                                  limit: best?.fraction ?? 1)
                }
                guard var found = hit, found.fraction < best?.fraction ?? .infinity else { return }
                found.triangle = Int(surface.source[t])
                best = found
            }, limit: { best?.fraction ?? 1 })
            return best
        }
        for part in 0..<target.partCount {
            guard let proxy = ConvexProxy(target, at: .zero, part: part),
                  var found = advance(mover, proxy, travel, scale: scale, limit: best?.fraction ?? 1),
                  found.fraction < best?.fraction ?? .infinity else { continue }
            if target.partCount > 1 || target.material.shape == .concave { found.part = part }
            best = found
        }
        return best
    }

    private mutating func advance(_ a: ConvexProxy, _ b: ConvexProxy, _ travel: D3, scale: Double, limit: Double) -> Hit? {
        var x = a, t = 0.0
        let radius = a.radius + b.radius, tolerance = max(1e-12, 1e-8 * scale)
        var last: Hit?, leading = D3.zero
        for _ in 0..<64 {
            x.origin = a.origin + travel * t
            switch solver.separation(x, b, scale: scale) {
            case .overlapping:
                // Begun inside, there is no surface to report but the way back.
                guard var hit = last else { return Hit(fraction: 0, normal: -travel / travel.norm, point: x.origin) }
                // The last step landed exactly: the point of the mover that
                // was nearest has arrived, along the normal it approached by.
                hit.point = leading + travel * (t - hit.fraction)
                hit.fraction = t
                return hit
            case .apart(let distance, let normal, let onA, let onB):
                let gap = distance - radius
                last = Hit(fraction: t, normal: normal, point: onB + normal * b.radius)
                leading = onA - normal * a.radius
                if gap <= tolerance { return last }
                let closing = -(travel * normal).sum()
                guard closing > 0 else { return nil }
                t += gap / closing
                if t > limit { return nil }
            }
        }
        return last
    }

    /// A ray through one triangle, in the mesh's own axes.
    private static func pierce(_ o: D3, _ d: D3, _ a: D3, _ b: D3, _ c: D3, twoSided: Bool, limit: Double) -> Hit? {
        let e1 = b - a, e2 = c - a, p = d.crossed(with: e2), det = (e1 * p).sum()
        // A positive determinant is a ray arriving at the front.
        guard twoSided ? det != 0 : det > 0 else { return nil }
        let s = o - a, u = (s * p).sum() / det
        let q = s.crossed(with: e1), v = (d * q).sum() / det
        // Rounding must not open a seam between two triangles.
        guard u >= -1e-12, v >= -1e-12, u + v <= 1 + 1e-12 else { return nil }
        let t = (e2 * q).sum() / det
        guard t >= 0, t <= limit else { return nil }
        var n = e1.crossed(with: e2)
        n /= n.norm
        return Hit(fraction: t, normal: det > 0 ? n : -n, point: .zero)
    }
}

extension Game {
    /// Sweep a shape from one place to another without turning it and
    /// report the first collider it touches. The point is on that collider,
    /// the normal faces the shape, and the distance is how far the shape's
    /// centre travelled. Terrain is not a collider; ask its height field.
    public func castShape(_ shape: QueryShape, from origin: D3, to end: D3, excluding: String? = nil,
                          includeTriggers: Bool = false) -> ColliderHit? {
        let travel = end - origin
        guard shape.isValid, origin.inWorld, end.inWorld, travel.norm > 0 else { return nil }
        let body = shape.body(at: origin)
        guard let mover = ConvexProxy(body, at: .zero) else { return nil }
        let reach = mover.radius > 0 && body.radius > 0 ? D3.zero : body.half
        let extent = body.extent, mid = origin + travel * 0.5, half = travel.absolute * 0.5 + extent
        var cast = ShapeCast(), result: ColliderHit?
        collisionIndex.visit(self, low: mid - half, high: mid + half) { entity in
            guard entity.id != excluding, includeTriggers || entity.body?.kind != .trigger else { return }
            let target = RigidBody(entity, prescribed: RigidMotion(), shape: colliderShape(of: entity))
            var placed = mover
            placed.origin = origin - target.position
            guard let hit = cast.strike(placed, travel: travel, on: target, reach: reach) else { return }
            let distance = travel.norm * hit.fraction
            if let result, result.distance < distance || (result.distance == distance && result.id <= entity.id) { return }
            result = ColliderHit(id: entity.id, point: target.position + hit.point, normal: V3(hit.normal), distance: distance,
                                 surface: surfaceMaterial(of: entity), triangle: hit.triangle, part: hit.part)
        }
        return result
    }

    /// Every collider a shape placed here overlaps, in order of name.
    public func overlaps(_ shape: QueryShape, at position: D3, excluding: String? = nil,
                         includeTriggers: Bool = false) -> [ColliderOverlap] {
        guard shape.isValid, position.inWorld else { return [] }
        let body = shape.body(at: position), extent = body.extent
        var patch = ContactPatch(), found = [String: ColliderOverlap]()
        collisionIndex.visit(self, low: position - extent, high: position + extent) { entity in
            guard entity.id != excluding, includeTriggers || entity.body?.kind != .trigger else { return }
            let target = RigidBody(entity, prescribed: RigidMotion(), shape: colliderShape(of: entity))
            patch.intersect(body, target)
            guard let hit = patch.hits.filter({ !$0.meanSupport }).max(by: { $0.depth < $1.depth }), hit.depth >= 0,
                  hit.depth > found[entity.id]?.depth ?? -.infinity else { return }
            var overlap = ColliderOverlap(id: entity.id, point: position + hit.arm, normal: V3(hit.normal), depth: hit.depth)
            if let surface = target.mesh { overlap.triangle = Int(surface.source[Int(hit.feature >> 32 & 0xff_ffff)]) }
            else if target.partCount > 1 || target.material.shape == .concave { overlap.part = Int(hit.feature >> 48 & 0xff) }
            found[entity.id] = overlap
        }
        return found.keys.sorted().map { found[$0]! }
    }
}
