#if os(macOS)
import Foundation
import Meridian

enum TransformKind: String { case move = "Move", rotate = "Rotate", scale = "Scale" }

enum TransformDelta: Equatable {
    case move(D3)
    /// Right-handed rotation about a world axis through each pivot.
    case rotate(axis: D3, angle: Double)
    /// Factors along the session frame's axes.
    case scale(D3)
}

/// One group transform, from the press of G or a gizmo handle to confirm or cancel.
/// It keeps the starting poses, so every update is absolute and never accumulates error.
struct TransformSession: Equatable {
    struct Item: Equatable {
        let start: Entity
        let world: Pose
        let parent: Pose?
        var yawOnly: Bool { start.fracture != nil || start.isFluid }
    }

    let kind: TransformKind
    var constraint = Constraint.free
    var orientation: TransformOrientation
    let frames: [TransformOrientation: Mat3]
    let pivot: D3
    let individual: Bool
    let items: [Item]
    let lights: [(index: Int, position: D3)]
    /// Typed numeric entry. Empty while the mouse drives the transform.
    var typed = ""
    var delta: TransformDelta
    /// The last mouse-driven delta, restored when typed entry is cleared.
    var pointer: TransformDelta?
    /// Surface normal to align moved objects' +Y with, from a face snap.
    var normal: D3?

    var frame: Mat3 { frames[orientation] ?? .identity }

    static func == (a: Self, b: Self) -> Bool {
        a.kind == b.kind && a.constraint == b.constraint && a.orientation == b.orientation && a.pivot == b.pivot
            && a.items == b.items && a.typed == b.typed && a.delta == b.delta
            && a.lights.map(\.index) == b.lights.map(\.index)
    }

    /// `ids` must already exclude descendants of other selected objects.
    init?(kind: TransformKind, ids: [String], lights: [Int], entities: [String: Entity], environment: [PointLight],
          active: Selection, pivot mode: PivotMode, orientation: TransformOrientation, camera: Camera, cursor: D3) {
        let items = ids.compactMap { id -> Item? in
            guard let item = entities[id], let world = Pose.world(id, in: entities) else { return nil }
            return Item(start: item, world: world, parent: item.parent.flatMap { Pose.world($0, in: entities) })
        }
        let fixtures = lights.filter(environment.indices.contains).map { ($0, environment[$0].position) }
        let points = items.map(\.world.position) + fixtures.map(\.1)
        guard !points.isEmpty else { return nil }
        self.kind = kind
        self.items = items
        self.lights = fixtures
        self.orientation = orientation
        let local: Mat3 = if case .entity(let id) = active, let pose = Pose.world(id, in: entities) { pose.rotation }
            else { items.first?.world.rotation ?? .identity }
        let view = Mat3(x: D3(camera.right), y: D3(camera.up), z: -D3(camera.forward))
        frames = [.world: .identity, .local: local, .view: view]
        individual = mode == .individual
        let mean = points.reduce(D3.zero, +) / Double(points.count)
        switch mode {
        case .median, .individual: pivot = mean
        case .bounds:
            let low = points.reduce(points[0]) { pointwiseMin($0, $1) }, high = points.reduce(points[0]) { pointwiseMax($0, $1) }
            pivot = (low + high) / 2
        case .active:
            if case .entity(let id) = active, let pose = Pose.world(id, in: entities) { pivot = pose.position }
            else if case .light(let i) = active, environment.indices.contains(i) { pivot = environment[i].position }
            else { pivot = mean }
        case .cursor: pivot = cursor
        }
        delta = kind == .scale ? .scale(D3(repeating: 1)) : kind == .rotate ? .rotate(axis: D3(0, 1, 0), angle: 0) : .move(.zero)
    }

    /// Absolute result for the current delta: local entities to upsert and light positions.
    func result() -> (entities: [Entity], lights: [(index: Int, position: D3)]) {
        func place(_ point: D3, around center: D3) -> D3 {
            switch delta {
            case .move(let offset): return point + offset
            case .rotate(let axis, let angle): return center + Mat3(axis: axis, angle: angle)(point - center)
            case .scale(let factors):
                let f = frame, local = f.transposed(point - center)
                return center + f(local * factors)
            }
        }
        let entities = items.map { item -> Entity in
            var world = item.world
            let center = individual ? world.position : pivot
            world.position = place(world.position, around: center)
            switch delta {
            case .move: if let normal { world = world.aligned(to: normal) }
            case .rotate(let axis, let angle): world.rotation = Mat3(axis: axis, angle: angle) * world.rotation
            case .scale(let factors) where !item.start.isFluid:
                let f = frame
                let stretch = { (v: D3) in f(f.transposed(v) * factors) }
                world.scale = D3((0..<3).map { i -> Double in
                    let column = stretch(world.rotation[i])
                    return world.scale[i] * max(1e-6, (column * column).sum().squareRoot())
                })
            case .scale: break
            }
            var next = item.start
            (item.parent?.local(world) ?? world).write(to: &next, yawOnly: item.yawOnly)
            return next
        }
        let fixtures = lights.map { light in (light.index, place(light.position, around: individual ? light.position : pivot)) }
        return (entities, fixtures)
    }

    /// Apply typed digits in place of the mouse. Move uses metres, rotate degrees, scale a factor.
    mutating func applyTyped(view: D3) -> Bool {
        var text = typed.hasSuffix(".") ? String(typed.dropLast()) : typed
        if text.hasPrefix(".") { text = "0" + text } else if text.hasPrefix("-.") { text = "-0" + text.dropFirst() }
        guard let value = Double(text), value.isFinite else { return false }
        let f = frame
        switch kind {
        case .move:
            let axis = switch constraint { case .axis(let i): i; case .plane(let i): i == 0 ? 1 : 0; case .free: 0 }
            delta = .move(f[axis] * value)
        case .rotate:
            let axis = switch constraint { case .axis(let i), .plane(let i): f[i]; case .free: view }
            delta = .rotate(axis: axis, angle: value * .pi / 180)
        case .scale:
            delta = .scale(Self.factors(value, constraint))
        }
        return true
    }

    static func factors(_ value: Double, _ constraint: Constraint) -> D3 {
        switch constraint {
        case .free: D3(repeating: value)
        case .axis(let i): D3((0..<3).map { $0 == i ? value : 1 })
        case .plane(let i): D3((0..<3).map { $0 == i ? 1 : value })
        }
    }

    var summary: String {
        let lock = constraint == .free ? "" : "  ·  \(orientation.rawValue) \(constraint.label)"
        let amount: String
        switch delta {
        case .move(let d):
            let local = frame.transposed(d)
            amount = String(format: "Δ %.3f  %.3f  %.3f m", local.x, local.y, local.z)
        case .rotate(_, let angle): amount = String(format: "%.2f°", angle * 180 / .pi)
        case .scale(let s): amount = String(format: "× %.3f  %.3f  %.3f", s.x, s.y, s.z)
        }
        let entry = typed.isEmpty ? "" : "  ·  [\(typed)]"
        return "\(kind.rawValue)\(lock)  ·  \(amount)\(entry)"
    }
}

/// Screen-to-world mapping for transform drags. Pixels use a top-left origin.
struct ViewRays {
    let camera: Camera
    let size: V2

    var aspect: Float { size.x / max(1, size.y) }

    func ray(_ p: V2) -> D3 { D3(camera.ray(through: p / size, aspect: aspect)) }

    func project(_ point: D3) -> V2? {
        let focal = 0.5 * size.y / tanf(camera.fovY * 0.5)
        let relative = V3(point - camera.position)
        let z = dot(relative, camera.forward)
        guard z >= camera.near, z <= camera.far else { return nil }
        return size / 2 + V2(dot(relative, camera.right), -dot(relative, camera.up)) * (focal / z)
    }

    private func hit(_ p: V2, plane point: D3, normal n: D3) -> D3? {
        let d = ray(p), denominator = (d * n).sum()
        guard abs(denominator) > 0.02 else { return nil }
        let t = ((point - camera.position) * n).sum() / denominator
        return t > 0 ? camera.position + d * t : nil
    }

    /// Parameter along the line through `origin` closest to the pixel's ray.
    private func along(_ p: V2, origin: D3, axis a: D3) -> Double? {
        let d = ray(p), w = camera.position - origin
        let b = (a * d).sum(), denominator = 1 - b * b
        guard denominator > 1e-5 else { return nil }
        return ((a * w).sum() - b * (d * w).sum()) / denominator
    }

    /// World offset of a drag from `start` to `current` under a constraint.
    func offset(from start: V2, to current: V2, pivot: D3, constraint: Constraint, frame: Mat3) -> D3 {
        switch constraint {
        case .axis(let i):
            guard let t0 = along(start, origin: pivot, axis: frame[i]), let t1 = along(current, origin: pivot, axis: frame[i])
            else { return .zero }
            return frame[i] * (t1 - t0)
        case .plane(let i):
            if let a = hit(start, plane: pivot, normal: frame[i]), let b = hit(current, plane: pivot, normal: frame[i]) {
                return b - a
            }
            return Constraint.plane(i).project(offset(from: start, to: current, pivot: pivot, constraint: .free, frame: frame), in: frame)
        case .free:
            let n = D3(camera.forward)
            guard let a = hit(start, plane: pivot, normal: n), let b = hit(current, plane: pivot, normal: n) else { return .zero }
            return b - a
        }
    }

    /// Counter-clockwise screen angle swept around `center`, as a right-handed angle about `axis`.
    func angle(from start: V2, to current: V2, around center: V2, axis: D3) -> Double {
        let a = start - center, b = current - center
        guard a.x * a.x + a.y * a.y > 1, b.x * b.x + b.y * b.y > 1 else { return 0 }
        // Pixel y points down, so negate the cross product for a visually counter-clockwise sweep.
        let sweep = Double(atan2(-(a.x * b.y - a.y * b.x), a.x * b.x + a.y * b.y))
        return (axis * -D3(camera.forward)).sum() >= 0 ? sweep : -sweep
    }

    /// Ratio of cursor distances from the pivot, as in a modal scale.
    func factor(from start: V2, to current: V2, around center: V2) -> Double {
        let a = start - center, b = current - center
        let r0 = Double((a.x * a.x + a.y * a.y).squareRoot()), r1 = Double((b.x * b.x + b.y * b.y).squareRoot())
        return r0 < 2 ? 1 : r1 / r0
    }
}

enum Increment {
    static func round(_ value: Double, step: Double) -> Double { step > 0 ? (value / step).rounded() * step : value }

    /// Round each frame component of an offset to the step.
    static func round(_ offset: D3, step: Double, frame: Mat3) -> D3 {
        let local = frame.transposed(offset)
        return frame(D3(round(local.x, step: step), round(local.y, step: step), round(local.z, step: step)))
    }
}
#endif
