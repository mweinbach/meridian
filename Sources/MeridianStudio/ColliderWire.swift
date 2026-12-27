#if os(macOS)
import Foundation
import Meridian

/// A collider's edges in its entity's own scaled axes, ready to be placed in
/// the world wherever the body is this frame.
struct ColliderWire: Equatable {
    struct Edge: Equatable {
        var a, b: D3
        /// Convex part of a decomposition; tints tell the parts apart.
        var piece: Int
    }
    var shape: Meridian.Body.Shape
    var edges: [Edge]
    var omitted = 0

    /// Segments drawn per round outline.
    static let roundSteps = 24

    /// Box, sphere, capsule and cylinder follow from the scale; the shapes
    /// built from a mesh come from the engine, at most `budget` edges.
    static func build(_ world: Entity, in game: Game, budget: Int) -> ColliderWire? {
        guard let body = world.body else { return world.solid == true ? box(D3(world.scale)) : nil }
        let shape = body.shape ?? .box, size = D3(world.scale)
        switch shape {
        case .box: return box(size)
        case .sphere:
            let r = min(size.x, size.y, size.z) / 2
            var wire = ColliderWire(shape: .sphere, edges: [])
            for axis in 0..<3 { wire.ring(axis: axis, radius: r, at: 0) }
            return wire
        case .capsule, .cylinder:
            let axis = ["x": 0, "y": 1, "z": 2][body.collider?.axis?.rawValue ?? "y"] ?? 1
            let r = min(size[(axis + 1) % 3], size[(axis + 2) % 3]) / 2
            let half = shape == .capsule ? max(0, size[axis] / 2 - r) : size[axis] / 2
            var wire = ColliderWire(shape: shape, edges: [])
            wire.ring(axis: axis, radius: r, at: half)
            wire.ring(axis: axis, radius: r, at: -half)
            for k in 0..<4 {
                let t = Double(k) * .pi / 2
                let side = Self.point(axis: axis, angle: t, radius: r, at: 0)
                var top = side, bottom = side
                top[axis] = half
                bottom[axis] = -half
                wire.edges.append(Edge(a: bottom, b: top, piece: 0))
            }
            if shape == .capsule {
                // Two half circles over each cap, in the planes of the side lines.
                for end in [1.0, -1.0] {
                    for k in 0..<2 {
                        var previous: D3?
                        for i in 0...(roundSteps / 2) {
                            let t = Double(i) * .pi / Double(roundSteps / 2)
                            var p = Self.point(axis: axis, angle: Double(k) * .pi / 2, radius: r * cos(t), at: 0)
                            p[axis] = end * (half + r * sin(t))
                            if let previous { wire.edges.append(Edge(a: previous, b: p, piece: 0)) }
                            previous = p
                        }
                    }
                }
            }
            return wire
        case .hull, .decomposed, .concave, .mesh:
            guard let outline = game.colliderOutline(world.id, budget: budget) else { return nil }
            return ColliderWire(shape: shape, edges: outline.edges.map { Edge(a: $0.a, b: $0.b, piece: $0.piece) },
                                omitted: outline.omitted)
        }
    }

    static func box(_ size: D3) -> ColliderWire {
        let h = size / 2
        var wire = ColliderWire(shape: .box, edges: [])
        for axis in 0..<3 {
            for (u, v) in [(-1.0, -1.0), (-1, 1), (1, -1), (1, 1)] {
                var a = D3.zero
                a[(axis + 1) % 3] = u * h[(axis + 1) % 3]
                a[(axis + 2) % 3] = v * h[(axis + 2) % 3]
                var b = a
                a[axis] = -h[axis]
                b[axis] = h[axis]
                wire.edges.append(Edge(a: a, b: b, piece: 0))
            }
        }
        return wire
    }

    private static func point(axis: Int, angle: Double, radius: Double, at height: Double) -> D3 {
        var p = D3.zero
        p[axis] = height
        p[(axis + 1) % 3] = cos(angle) * radius
        p[(axis + 2) % 3] = sin(angle) * radius
        return p
    }

    private mutating func ring(axis: Int, radius: Double, at height: Double) {
        for i in 0..<Self.roundSteps {
            let t0 = Double(i) * 2 * .pi / Double(Self.roundSteps), t1 = Double(i + 1) * 2 * .pi / Double(Self.roundSteps)
            edges.append(Edge(a: Self.point(axis: axis, angle: t0, radius: radius, at: height),
                              b: Self.point(axis: axis, angle: t1, radius: radius, at: height), piece: 0))
        }
    }
}

/// Wires by what they depend on. A moving body reuses its wire every frame;
/// only a change of mesh, scale, shape or settings builds it again.
struct ColliderWireCache {
    private struct Key: Hashable {
        let id, mesh: String
        let scale: SIMD3<UInt32>
        let shape: Meridian.Body.Shape?
        let settings: ColliderSettings?
        let geometry: [ObjectIdentifier]
        let dynamic, solid: Bool
    }
    private var wires: [Key: ColliderWire] = [:]
    private(set) var builds = 0

    mutating func wire(for world: Entity, in game: Game, budget: Int) -> ColliderWire? {
        var geometry = [ObjectIdentifier]()
        if world.body?.shape?.needsMesh == true {
            if let mesh = game.mesh(world.mesh) { geometry = [ObjectIdentifier(mesh)] }
            else if let model = game.model(world.mesh) { geometry = model.parts.map { ObjectIdentifier($0.mesh) } }
        }
        let key = Key(id: world.id, mesh: world.mesh, scale: SIMD3(world.scale.x.bitPattern, world.scale.y.bitPattern, world.scale.z.bitPattern),
                      shape: world.body?.shape, settings: world.body?.collider, geometry: geometry,
                      dynamic: world.body?.kind == .dynamic, solid: world.solid == true)
        if let wire = wires[key] { return wire }
        guard let wire = ColliderWire.build(world, in: game, budget: budget) else { return nil }
        if wires.count > 256 { wires.removeAll(keepingCapacity: true) }
        wires[key] = wire
        builds += 1
        return wire
    }
}
#endif
