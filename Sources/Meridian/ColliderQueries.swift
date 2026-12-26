import Foundation

public struct ColliderHit: Codable, Equatable, Sendable {
    public let id: String
    public let point: D3
    public let normal: V3
    public let distance: Double
    public let surface: FootstepSurface
    /// On a triangle mesh, the triangle struck, counted through the entity's
    /// mesh as its index buffer lists them. On a decomposition, the part.
    public var triangle: Int? = nil
    public var part: Int? = nil
}

/// Static geometry only needs repartitioning after an edit. Movers and every
/// child of a moving parent are evaluated in world space at query time.
struct ColliderIndex {
    private struct Proxy {
        let entity: Entity
        let low, high: D3

        init(_ entity: Entity, _ collider: ColliderShape? = nil) {
            self.entity = entity
            if let collider {
                // A hull or a mesh is as large as its geometry, not its scale.
                let body = RigidBody(entity, prescribed: RigidMotion(), shape: collider)
                low = body.position - body.extent
                high = body.position + body.extent
                return
            }
            let shape = CharacterObstacle(entity)
            let basis = shape.basis, h = shape.half
            let extent = shape.sphere > 0 ? D3(repeating: shape.sphere) :
                basis.x.absolute * h.x + basis.y.absolute * h.y + basis.z.absolute * h.z
            low = entity.position - extent
            high = entity.position + extent
        }
    }

    private struct Node {
        let low, high: D3
        let range: Range<Int>
        var next: Int
    }

    private var fixed: [Proxy] = []
    private var nodes: [Node] = []
    private var moving: [String] = []
    private var posed: [Proxy]?

    /// Direct sound and its reflected paths all see one immutable pose.
    /// Resolve a moving assembly's child transforms once for that group
    /// of rays. Physics queries outside it must see live motion again.
    func samplingMotion(in game: Game) -> Self {
        guard !moving.isEmpty, posed == nil else { return self }
        var index = self
        index.posed = moving.compactMap { id in game.worldEntity(id).map { Proxy($0, game.colliderShape(of: $0)) } }
        return index
    }

    init(_ game: Game) {
        for id in game.colliders {
            var ancestor = game.entities[id]
            while let p = ancestor, !p.moves, p.body?.kind != .dynamic, game.slides[p.id] == nil {
                ancestor = p.parent.flatMap { game.entities[$0] }
            }
            if ancestor != nil { moving.append(id); continue }
            guard let entity = game.worldEntity(id) else { continue }
            if entity.fracture == nil { fixed.append(Proxy(entity, game.colliderShape(of: entity))) }
            else { fixed.append(contentsOf: fractureColliders(entity).map { Proxy($0) }) }
        }
        if !fixed.isEmpty { build(fixed.indices) }
    }

    private mutating func build(_ range: Range<Int>) {
        var lo = fixed[range.lowerBound].low, hi = fixed[range.lowerBound].high
        for i in range.dropFirst() {
            let p = fixed[i]
            for j in 0..<3 { lo[j] = min(lo[j], p.low[j]); hi[j] = max(hi[j], p.high[j]) }
        }
        let index = nodes.count
        let leaf = range.count <= 6
        nodes.append(Node(low: lo, high: hi, range: leaf ? range : 0..<0, next: index + 1))
        guard !leaf else { return }
        let span = hi - lo
        let axis = span.x >= max(span.y, span.z) ? 0 : (span.y >= span.z ? 1 : 2)
        fixed[range].sort { $0.entity.position[axis] < $1.entity.position[axis] }
        let split = range.lowerBound + range.count / 2
        build(range.lowerBound..<split)
        build(split..<range.upperBound)
        nodes[index].next = nodes.count
    }

    func visit(_ game: Game, low: D3, high: D3, sweep: Double = 0, _ body: (Entity) -> Void) {
        func intersects(_ a: D3, _ b: D3) -> Bool {
            a.x <= high.x && b.x >= low.x && a.y <= high.y && b.y >= low.y && a.z <= high.z && b.z >= low.z
        }
        var i = 0
        while i < nodes.count {
            let node = nodes[i]
            if !intersects(node.low, node.high) { i = node.next; continue }
            for j in node.range where intersects(fixed[j].low, fixed[j].high) { body(fixed[j].entity) }
            i += 1
        }
        if let posed, sweep == 0 {
            for proxy in posed where intersects(proxy.low,proxy.high) { body(proxy.entity) }
            return
        }
        for id in moving {
            guard let entity = game.worldEntity(id) else { continue }
            var r = D3(repeating: D3(entity.scale).norm * 0.5)
            if let collider = game.colliderShape(of: entity) { r = D3(repeating: collider.half.norm + collider.center.norm) }
            // A fast moving post can have cleared the entire query at
            // both ends of the tick. Its bounding sphere covers rotation.
            let travel = sweep > 0 ? Physics.inheritedMotion(entity, in: game.entities).linear * sweep : .zero
            let start = entity.position - travel
            if intersects(pointwiseMin(entity.position, start) - r, pointwiseMax(entity.position, start) + r) {
                body(entity)
            }
        }
    }
}

extension Game {
    var collisionIndex: ColliderIndex {
        if let spatialIndex { return spatialIndex }
        let index = ColliderIndex(self)
        spatialIndex = index
        return index
    }

    /// Finite line segment against oriented collision shapes, including actual
    /// openings in fractured walls. Terrain uses its own height-field queries.
    public func castSegment(from origin: D3, to end: D3, excluding: String? = nil,
                            includeTriggers: Bool = false) -> ColliderHit? {
        let segment = end - origin
        guard origin.inWorld, end.inWorld, segment.norm > 0 else { return nil }
        let half = segment.absolute * 0.5
        let mid = origin + segment * 0.5
        var result: ColliderHit?
        collisionIndex.visit(self, low: mid - half, high: mid + half) { entity in
            guard entity.id != excluding, includeTriggers || entity.body?.kind != .trigger else { return }
            if let collider = colliderShape(of: entity) {
                var cast = ShapeCast()
                let target = RigidBody(entity, prescribed: RigidMotion(), shape: collider)
                guard let hit = cast.strike(ConvexProxy(point: origin - target.position), travel: segment, on: target)
                else { return }
                let distance = segment.norm * hit.fraction
                if let result, result.distance < distance || (result.distance == distance && result.id <= entity.id) { return }
                result = ColliderHit(id: entity.id, point: target.position + hit.point, normal: V3(hit.normal), distance: distance,
                                     surface: surfaceMaterial(of: entity), triangle: hit.triangle, part: hit.part)
                return
            }
            let shape = CharacterObstacle(entity)
            guard let (fraction, normal) = shape.intersect(origin: origin, segment: segment) else { return }
            let distance = segment.norm * fraction
            if let result, result.distance < distance || (result.distance == distance && result.id <= entity.id) { return }
            result = ColliderHit(id: entity.id, point: origin + segment * fraction, normal: V3(normal),
                                 distance: distance, surface: surfaceMaterial(of: entity))
        }
        return result
    }
}

extension CharacterObstacle {
    func intersect(origin: D3, segment: D3) -> (Double, D3)? {
        if let solid { return solid.entry(origin - center, segment, margin: 0).map { ($0.fraction, $0.normal) } }
        let p = basis.inverse(origin - center), d = basis.inverse(segment)
        if sphere > 0 {
            let gap = p.projected(on: p) - sphere * sphere
            if gap <= 0 { return (0, -segment / segment.norm) }
            let projection = -p.projected(on: d)
            let discriminant = projection * projection - d.projected(on: d) * gap
            guard projection > 0, discriminant >= 0 else { return nil }
            let time = gap / (projection + discriminant.squareRoot())
            guard time <= 1 else { return nil }
            let contact = p + d * time
            return (time, basis.rotate(contact / contact.norm))
        }
        var near = 0.0, far = 1.0, normal = -segment / segment.norm
        for axis in 0..<3 {
            if abs(d[axis]) < 1e-14 {
                if abs(p[axis]) > half[axis] { return nil }
                continue
            }
            let a = (-half[axis] - p[axis]) / d[axis], b = (half[axis] - p[axis]) / d[axis]
            if min(a, b) > near {
                near = min(a, b)
                normal = basis[axis] * (d[axis] > 0 ? -1 : 1)
            }
            far = min(far, max(a, b))
            if far < near { return nil }
        }
        return (near, normal)
    }
}
