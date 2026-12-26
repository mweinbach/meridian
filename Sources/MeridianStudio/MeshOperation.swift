#if os(macOS)
import Foundation
import Meridian

/// An edit being adjusted in the viewport before it is committed: G, R or S on elements,
/// or a tool whose value follows the pointer. Everything here is window-independent.
struct MeshOperation {
    enum Tool: String {
        case move = "Move", rotate = "Rotate", scale = "Scale", extrude = "Extrude", inset = "Inset", bevel = "Bevel"
        case loopCut = "Loop cut", slide = "Edge slide", knife = "Knife", bisect = "Bisect"

        var transform: TransformKind? {
            switch self {
            case .move: .move
            case .rotate: .rotate
            case .scale: .scale
            default: nil
            }
        }
        /// The edit the tool writes.
        var kind: String {
            switch self {
            case .move, .rotate, .scale: "transform"
            case .extrude: "extrude"
            case .inset: "inset"
            case .bevel: "bevel"
            case .loopCut: "loopCut"
            case .slide: "edgeSlide"
            case .knife: "knife"
            case .bisect: "bisect"
            }
        }
    }

    let tool: Tool
    /// The mesh and selection the edit starts from, and its place in the stack.
    let base: PolyMesh
    let before: PolySelection
    let lead: Int?
    let index: Int
    let pose: Pose
    /// Whether the shaded mesh follows every change, or only the overlay until confirmed.
    let live: Bool
    var select: PolySelector?
    /// The last value that applied cleanly: what confirming commits.
    var edit: PolyEdit?
    /// Peer overlays are always derived from the gesture's initial state.
    var companions: [(mode: MeshEdit, base: PolyMesh, before: PolySelection, lead: Int?)] = []
    /// Why the value under the pointer could not be applied.
    var note: String?
    /// Constraint, frames and typed entry of a modal transform.
    var transform: TransformSession?
    var gizmo = false
    /// Where the pointer stood when the value was zero; nil until it first moves.
    var origin: V2?
    var typed = ""
    var value: Float = 0
    /// Bevel segments or loop cuts, and the bevel profile.
    var count = 1
    var profile: Float = 0.5
    /// Loop cut: the edge whose ring is cut, and whether the click has fixed it.
    var seed: Int?
    var sliding = false
    /// Knife and bisect: the line drawn across the view, in points.
    var line: (V2, V2)?
    /// World point the value is measured about, the world direction it runs along when
    /// there is one, and world metres per unit of value.
    var anchor = D3.zero
    var axis: D3?
    var stretch = 1.0

    /// The typed number, when it parses.
    var entered: Float? {
        var text = typed.hasSuffix(".") ? String(typed.dropLast()) : typed
        if text.hasPrefix(".") { text = "0" + text } else if text.hasPrefix("-.") { text = "-0" + text.dropFirst() }
        return Float(text).flatMap { $0.isFinite ? $0 : nil }
    }

    /// The pointer's value for this tool: metres in the mesh's space, or a slide factor.
    func measure(_ pointer: V2, from origin: V2, view: ViewRays) -> Float {
        switch tool {
        case .extrude:
            if let axis, let a = view.parameter(origin, origin: anchor, axis: axis), let b = view.parameter(pointer, origin: anchor, axis: axis) {
                return Float((b - a) / stretch)
            }
            return Float(Double(origin.y - pointer.y) * view.metres(at: anchor) / stretch)
        case .inset, .bevel:
            let center = view.project(anchor) ?? view.size / 2
            let change = Double(span(pointer - center) - span(origin - center)) * view.metres(at: anchor) / stretch
            return Float(tool == .inset ? max(0, -change) : abs(change))
        case .slide, .loopCut: return max(-0.95, min(0.95, (pointer.x - origin.x) / 160))
        default: return 0
        }
    }

    /// The edit for the current value, count and selection; nil while there is nothing to apply.
    var proposal: PolyEdit? {
        let amount = entered ?? value
        switch tool {
        case .extrude: return PolyEdit(kind: "extrude", select: select, amount: amount)
        case .inset: return PolyEdit(kind: "inset", select: select, amount: max(0, amount))
        case .bevel: return PolyEdit(kind: "bevel", select: select, amount: max(0.0001, amount), count: count, profile: profile)
        case .slide: return abs(amount) < 1 ? PolyEdit(kind: "edgeSlide", select: select, amount: amount) : nil
        case .loopCut:
            guard select != nil else { return nil }
            return PolyEdit(kind: "loopCut", select: select, amount: sliding ? max(-0.95, min(0.95, amount)) : nil, count: count)
        case .knife, .bisect:
            guard let plane = line.flatMap({ Self.plane(through: $0.0, $0.1, pose: pose, camera: cameraAtLine) }) else { return nil }
            return PolyEdit(kind: tool.kind, select: select, point: plane.point, normal: plane.normal)
        default: return nil
        }
    }

    /// The view the knife line was last drawn in.
    var cameraAtLine: ViewRays?

    /// The plane through the eye and a line drawn on screen, in the mesh's own space.
    static func plane(through a: V2, _ b: V2, pose: Pose, camera view: ViewRays?) -> (point: V3, normal: V3)? {
        guard let view, span(b - a) > 3 else { return nil }
        let ra = view.ray(a), rb = view.ray(b)
        let n = D3(ra.y * rb.z - ra.z * rb.y, ra.z * rb.x - ra.x * rb.z, ra.x * rb.y - ra.y * rb.x)
        let size = (n * n).sum().squareRoot()
        guard size > 1e-9 else { return nil }
        let inverse = pose.rotation.transposed
        let reach = ((pose.position - view.camera.position) * ra).sum()
        let point = inverse(view.camera.position + ra * max(0, reach) - pose.position) / pose.scale
        // A plane normal maps by the inverse transpose: scale it instead of dividing.
        let normal = inverse(n / size) * pose.scale
        return (V3(point), normalized(V3(normal)))
    }

    /// One line for the viewport badge.
    var summary: String {
        if let transform { return transform.summary }
        let entry = typed.isEmpty ? "" : "  ·  [\(typed)]"
        let amount = entered ?? value
        switch tool {
        case .extrude, .inset: return String(format: "\(tool.rawValue)  ·  %.3f m", amount) + entry
        case .bevel: return String(format: "Bevel  ·  %.3f m  ·  \(count) segment\(count == 1 ? "" : "s")  ·  profile %.2f", max(0, amount), profile) + entry
        case .slide: return String(format: "Edge slide  ·  %.2f", amount) + entry
        case .loopCut:
            if seed == nil { return "Loop cut  ·  point at an edge  ·  \(count) cut\(count == 1 ? "" : "s")" }
            return sliding ? String(format: "Loop cut  ·  \(count) cut\(count == 1 ? "" : "s")  ·  slide %.2f", amount) + entry
                : "Loop cut  ·  \(count) cut\(count == 1 ? "" : "s")  ·  click to place"
        default: return line == nil ? "\(tool.rawValue)  ·  drag a line across the mesh" : tool.rawValue
        }
    }
}

extension ViewRays {
    /// Parameter along the line through `origin` closest to the pixel's ray.
    func parameter(_ p: V2, origin: D3, axis a: D3) -> Double? {
        let d = ray(p), w = camera.position - origin
        let b = (a * d).sum(), denominator = 1 - b * b
        guard denominator > 1e-5 else { return nil }
        return ((a * w).sum() - b * (d * w).sum()) / denominator
    }

    /// World metres one point of pointer travel covers at a world position.
    func metres(at point: D3) -> Double {
        let depth = max(Double(camera.near), (V3(point - camera.position) * camera.forward).sum().doubleValue)
        return depth / Double(0.5 * size.y / tanf(camera.fovY * 0.5))
    }
}

private extension Float { var doubleValue: Double { Double(self) } }
private func span(_ v: V2) -> Float { (v.x * v.x + v.y * v.y).squareRoot() }

/// A world-space transform of selected elements, written as the mesh-space `transform` edit.
enum ElementTransform {
    static func edit(_ delta: TransformDelta, pivot: D3, pose: Pose, select: PolySelector?) -> PolyEdit? {
        let inverse = pose.rotation.transposed
        let center = V3(inverse(pivot - pose.position) / pose.scale)
        switch delta {
        case .move(let offset):
            let local = V3(inverse(offset) / pose.scale)
            return length(local) > 0 ? PolyEdit(kind: "transform", select: select, offset: local) : nil
        case .rotate(let axis, let angle):
            guard abs(angle) > 1e-9 else { return nil }
            // The edit turns about X, then Y, then Z: read those angles back out of Rz·Ry·Rx.
            let m = inverse * Mat3(axis: axis, angle: angle) * pose.rotation
            let angles = V3(Float(atan2(m.y.z, m.z.z)), Float(asin(max(-1, min(1, -m.x.z)))), Float(atan2(m.x.y, m.x.x)))
            return PolyEdit(kind: "transform", select: select, rotation: angles, pivot: center)
        case .scale(let factors):
            var f = V3(factors)
            for i in 0..<3 where abs(f[i]) < 1e-4 { f[i] = f[i] < 0 ? -1e-4 : 1e-4 }
            return f == V3(repeating: 1) ? nil : PolyEdit(kind: "transform", select: select, scale: f, pivot: center)
        }
    }
}

extension TransformSession {
    /// A session for mesh elements: no objects, only the pivot, frames and key grammar.
    /// Scale runs along the object's own axes, the only frame one `transform` edit can express.
    init(elements kind: TransformKind, pivot: D3, local: Mat3, camera: Camera, orientation: TransformOrientation) {
        self.kind = kind
        self.orientation = orientation
        let view = Mat3(x: D3(camera.right), y: D3(camera.up), z: -D3(camera.forward))
        frames = kind == .scale ? [.world: local, .local: local, .view: local] : [.world: .identity, .local: local, .view: view]
        self.pivot = pivot
        individual = false
        items = []
        lights = []
        delta = kind == .scale ? .scale(D3(repeating: 1)) : kind == .rotate ? .rotate(axis: D3(0, 1, 0), angle: 0) : .move(.zero)
    }
}
#endif
