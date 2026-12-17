#if os(macOS)
import Foundation
import Meridian

/// Rotation matrix stored as three world-space columns, in double precision.
struct Mat3: Equatable {
    var x, y, z: D3

    static let identity = Mat3(x: D3(1, 0, 0), y: D3(0, 1, 0), z: D3(0, 0, 1))

    /// Matches the engine's intrinsic pitch, yaw and roll basis exactly.
    init(pitch: Float, yaw: Float, roll: Float) {
        let a = cos(Double(roll)), b = sin(Double(roll)), c = cos(Double(pitch)), d = sin(Double(pitch))
        let u = cos(Double(yaw)), v = sin(Double(yaw))
        x = D3(u*a - v*d*b, c*b, v*a + u*d*b)
        y = D3(-u*b - v*d*a, c*a, -v*b + u*d*a)
        z = D3(-v*c, -d, u*c)
    }

    init(x: D3, y: D3, z: D3) { self.x = x; self.y = y; self.z = z }

    /// Right-handed rotation about a unit axis.
    init(axis: D3, angle: Double) {
        let n = axis / max(1e-12, (axis * axis).sum().squareRoot())
        let c = cos(angle), s = sin(angle), t = 1 - c
        x = D3(t*n.x*n.x + c, t*n.x*n.y + s*n.z, t*n.x*n.z - s*n.y)
        y = D3(t*n.x*n.y - s*n.z, t*n.y*n.y + c, t*n.y*n.z + s*n.x)
        z = D3(t*n.x*n.z + s*n.y, t*n.y*n.z - s*n.x, t*n.z*n.z + c)
    }

    subscript(_ i: Int) -> D3 { i == 0 ? x : i == 1 ? y : z }
    var transposed: Mat3 { Mat3(x: D3(x.x, y.x, z.x), y: D3(x.y, y.y, z.y), z: D3(x.z, y.z, z.z)) }
    func callAsFunction(_ p: D3) -> D3 { x * p.x + y * p.y + z * p.z }
    static func * (a: Mat3, b: Mat3) -> Mat3 { Mat3(x: a(b.x), y: a(b.y), z: a(b.z)) }

    /// The engine's Euler extraction, including its gimbal convention.
    var euler: (pitch: Float, yaw: Float, roll: Float) {
        let vertical = abs(z.y) > 1 - 1e-12
        let yaw = Float(vertical ? atan2(x.z, x.x) : atan2(-z.x, z.z))
        let pitch = Float(asin(-max(-1, min(1, z.y))))
        let roll = vertical ? Float.zero : Float(atan2(x.y, y.y))
        return (pitch, yaw, roll)
    }

    /// Shortest rotation taking unit `a` onto unit `b`.
    static func aligning(_ a: D3, to b: D3) -> Mat3 {
        let axis = D3(a.y*b.z - a.z*b.y, a.z*b.x - a.x*b.z, a.x*b.y - a.y*b.x)
        let sine = (axis * axis).sum().squareRoot(), cosine = (a * b).sum()
        if sine < 1e-9 {
            if cosine > 0 { return .identity }
            let side = abs(a.x) < 0.9 ? D3(1, 0, 0) : D3(0, 0, 1)
            return Mat3(axis: D3(a.y*side.z - a.z*side.y, a.z*side.x - a.x*side.z, a.x*side.y - a.y*side.x), angle: .pi)
        }
        return Mat3(axis: axis, angle: atan2(sine, cosine))
    }
}

/// A world or parent-relative transform with scale carried per local axis, as in the scene graph.
struct Pose: Equatable {
    var position: D3
    var rotation: Mat3
    var scale: D3

    init(position: D3, rotation: Mat3, scale: D3) {
        self.position = position; self.rotation = rotation; self.scale = scale
    }

    init(_ e: Entity) {
        position = e.position
        rotation = Mat3(pitch: e.pitch ?? 0, yaw: e.yaw, roll: e.roll ?? 0)
        scale = D3(e.scale)
    }

    /// Child in this parent's space, composed exactly as the engine resolves a hierarchy.
    func compose(_ child: Pose) -> Pose {
        Pose(position: position + rotation(child.position * scale), rotation: rotation * child.rotation,
             scale: child.scale * scale)
    }

    /// The local pose that composes with this parent to give `world`.
    func local(_ world: Pose) -> Pose {
        let inverse = rotation.transposed
        return Pose(position: inverse(world.position - position) / scale, rotation: inverse * world.rotation,
                    scale: world.scale / scale)
    }

    /// Write position, orientation and scale back to an entity. Walls and fluids keep only yaw.
    func write(to e: inout Entity, yawOnly: Bool = false) {
        e.position = position
        let angles = rotation.euler
        if yawOnly {
            e.yaw = abs(rotation.z.y) > 1 - 1e-9 ? angles.yaw : Float(atan2(-rotation.z.x, rotation.z.z))
        } else {
            e.yaw = angles.yaw
            e.pitch = angles.pitch == 0 ? nil : angles.pitch
            e.roll = angles.roll == 0 ? nil : angles.roll
        }
        e.scale = V3(scale)
    }
}

extension Pose {
    /// World pose from the authored hierarchy, ignoring animated joints so the inverse is exact.
    static func world(_ id: String, in entities: [String: Entity]) -> Pose? {
        guard let item = entities[id] else { return nil }
        var pose = Pose(item), key = item.parent, depth = 0
        while let parent = key, depth < 64 {
            guard let node = entities[parent] else { return nil }
            pose = Pose(node).compose(pose)
            key = node.parent
            depth += 1
        }
        return pose
    }
}

enum PivotMode: String, CaseIterable, Identifiable {
    case median = "Median point", bounds = "Bounding box center", active = "Active element"
    case individual = "Individual origins", cursor = "3D cursor"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .median: "circle.grid.cross"
        case .bounds: "square.dashed"
        case .active: "smallcircle.filled.circle"
        case .individual: "circle.grid.2x2"
        case .cursor: "scope"
        }
    }
}

enum TransformOrientation: String, CaseIterable, Identifiable {
    case world = "World", local = "Local", view = "View"
    var id: String { rawValue }
}

/// Axis and plane locks in the current orientation. A plane lock excludes its axis.
enum Constraint: Equatable {
    case free, axis(Int), plane(Int)

    var label: String {
        let names = ["X", "Y", "Z"]
        switch self {
        case .free: return ""
        case .axis(let i): return names[i]
        case .plane(let i): return names.enumerated().filter { $0.offset != i }.map(\.element).joined()
        }
    }

    /// Restrict a world offset to the constraint in `frame`.
    func project(_ offset: D3, in frame: Mat3) -> D3 {
        switch self {
        case .free: return offset
        case .axis(let i): return frame[i] * (offset * frame[i]).sum()
        case .plane(let i): return offset - frame[i] * (offset * frame[i]).sum()
        }
    }
}
#endif
