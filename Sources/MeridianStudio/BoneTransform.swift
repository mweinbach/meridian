#if os(macOS)
import Foundation
import Meridian

/// A rotate, move or scale of selected bones, or an IK drag of a chain's tip.
/// Every update recomputes offsets from the joints as they were when the
/// gesture began, so the result never drifts.
struct BoneSession: Equatable {
    struct Chain: Equatable {
        var joints: [JointInfo]
        var pole: D3?
        var output: IKOutput
    }

    let kind: TransformKind
    var constraint = Constraint.free
    var space: PoseSpace
    let base: PoseSpace
    let start: [String: JointInfo]
    let active: String
    let model: Mat3
    let anchor: V2
    var pointer: V2
    /// Held mouse button: confirms on release. A keyboard session follows the pointer until a click or Return.
    var dragging: Bool
    var typed = ""
    var chain: Chain?
    /// The last world target an IK drag solved for.
    var goal: D3?

    var pivot: D3 { BoneMath.point(start[active]!.world.translation) }

    func frame(_ name: String) -> Mat3 { BoneMath.frame(start[name]!, space: space, model: model) }

    /// Blender's lock grammar: X, Y or Z locks an axis, Shift the other two;
    /// the same lock again switches to world space (or local from world), then frees.
    mutating func key(_ text: String, shift: Bool) -> ModalOutcome {
        switch text.lowercased() {
        case "\u{1b}": return .cancel
        case "\r", "\u{3}", " ": return .confirm
        case "x", "y", "z":
            guard chain == nil else { return .handled }
            let axis = ["x", "y", "z"].firstIndex(of: text.lowercased())!
            let lock: Constraint = shift && kind != .rotate ? .plane(axis) : .axis(axis)
            if constraint != lock { constraint = lock; space = base }
            else if space == base { space = base == .world ? .local : .world }
            else { constraint = .free; space = base }
            return .handled
        case "\u{7f}", "\u{8}":
            guard !typed.isEmpty else { return .ignored }
            typed.removeLast()
            return .handled
        case "-":
            typed = typed.hasPrefix("-") ? String(typed.dropFirst()) : "-" + typed
            return .handled
        case let digit where digit.count == 1 && ((digit.first!.isASCII && digit.first!.isNumber) || digit == "."):
            if digit == ".", typed.contains(".") { return .handled }
            typed += digit
            return .handled
        default: return .ignored
        }
    }

    var typedValue: Double? { typed.isEmpty || typed == "-" || typed == "." ? nil : Double(typed) }

    /// The offsets this session gives each bone for the pointer or typed value.
    func offsets(view: ViewRays) -> [String: JointOffset] {
        if let chain { return solve(chain, view: view) }
        var result = [String: JointOffset]()
        let center = view.project(pivot) ?? view.size / 2
        switch kind {
        case .rotate:
            for (name, info) in start {
                let axis: D3 = switch constraint {
                case .axis(let i), .plane(let i): frame(name)[i]
                case .free: -D3(view.camera.forward)
                }
                let angle = typedValue.map { $0 * .pi / 180 } ?? view.angle(from: anchor, to: pointer, around: center, axis: axis)
                result[name] = BoneMath.rotated(info, by: Mat3(axis: axis, angle: angle))
            }
        case .move:
            var delta = view.offset(from: anchor, to: pointer, pivot: pivot, constraint: constraint, frame: frame(active))
            if let value = typedValue {
                let i: Int = if case .axis(let i) = constraint { i } else { 0 }
                delta = frame(active)[i] * value
            }
            // Each bone moves along its own axes by the active bone's amounts in its frame.
            let local = frame(active).transposed(delta)
            for (name, info) in start { result[name] = BoneMath.moved(info, by: frame(name)(local)) }
        case .scale:
            let factor = typedValue ?? view.factor(from: anchor, to: pointer, around: center)
            let f: D3 = switch constraint {
            case .free: D3(repeating: factor)
            case .axis(let i): D3((0..<3).map { $0 == i ? factor : 1 })
            case .plane(let i): D3((0..<3).map { $0 == i ? 1 : factor })
            }
            for (name, info) in start { result[name] = BoneMath.scaled(info, by: f) }
        }
        return result
    }

    /// The pointer on the plane through the tip that faces the camera.
    func target(view: ViewRays) -> D3 {
        let tip = BoneMath.point(chain!.joints.last!.world.translation)
        return tip + view.offset(from: anchor, to: pointer, pivot: tip, constraint: .free, frame: .identity)
    }

    private func solve(_ chain: Chain, view: ViewRays) -> [String: JointOffset] {
        BoneMath.solved(chain.joints, target: target(view: view), pole: chain.pole) ?? [:]
    }

    var channels: Set<PoseChannel> {
        if chain != nil { return [.rotation] }
        return switch kind { case .rotate: [.rotation]; case .move: [.translation]; case .scale: [.scale] }
    }

    func summary(view: ViewRays) -> String {
        if chain != nil { return "IK  ·  \(self.chain!.joints.count) bones  ·  \(self.chain!.output.rawValue)" }
        let lock = constraint == .free ? "" : "  ·  \(space.rawValue) \(constraint.label)"
        let amount: String
        let center = view.project(pivot) ?? view.size / 2
        switch kind {
        case .rotate:
            let axis: D3 = if case .axis(let i) = constraint { frame(active)[i] } else { -D3(view.camera.forward) }
            let angle = typedValue ?? view.angle(from: anchor, to: pointer, around: center, axis: axis) * 180 / .pi
            amount = String(format: "%.2f°", angle)
        case .move:
            let d = frame(active).transposed(view.offset(from: anchor, to: pointer, pivot: pivot, constraint: constraint, frame: frame(active)))
            amount = typedValue.map { String(format: "%.3f m", $0) } ?? String(format: "Δ %.3f  %.3f  %.3f m", d.x, d.y, d.z)
        case .scale: amount = String(format: "× %.3f", typedValue ?? view.factor(from: anchor, to: pointer, around: center))
        }
        let entry = typed.isEmpty ? "" : "  ·  [\(typed)]"
        return "\(kind.rawValue) \(start.count == 1 ? PoseLane.short(active) : "\(start.count) bones")\(lock)  ·  \(amount)\(entry)"
    }
}

/// Screen geometry of the bone gizmo: rings for rotate, arrows for move and scale.
enum BoneGizmo {
    static let radius: Float = 58, arrow: Float = 72

    /// Points of the ring about axis `i` of `frame`, `radius` pixels across at the pivot's depth.
    static func ring(_ i: Int, frame: Mat3, pivot: D3, view: ViewRays) -> [V2] {
        let depth = max(0.05, Double(dot(V3(pivot - view.camera.position), view.camera.forward)))
        let focal = 0.5 * Double(view.size.y) / Double(tanf(view.camera.fovY * 0.5))
        let r = Double(radius) * depth / focal
        let u = frame[(i + 1) % 3], v = frame[(i + 2) % 3]
        return (0...48).compactMap { k in
            let t = Double(k) * .pi / 24
            return view.project(pivot + (u * cos(t) + v * sin(t)) * r)
        }
    }

    /// Screen direction of axis `i`, in pixels per unit.
    static func direction(_ i: Int, frame: Mat3, view: ViewRays) -> V2 {
        let axis = V3(frame[i])
        return V2(dot(view.camera.right, axis), -dot(view.camera.up, axis))
    }

    /// The axis whose handle lies under a pixel.
    static func hit(_ p: V2, kind: TransformKind, frame: Mat3, pivot: D3, view: ViewRays) -> Int? {
        guard let center = view.project(pivot) else { return nil }
        var best: (axis: Int, distance: Float)?
        for i in 0..<3 {
            let d: Float
            if kind == .rotate {
                let ring = Self.ring(i, frame: frame, pivot: pivot, view: view)
                d = zip(ring, ring.dropFirst()).map { BoneRig.distance(p, $0, $1) }.min() ?? .infinity
            } else {
                let dir = direction(i, frame: frame, view: view)
                guard dir.x * dir.x + dir.y * dir.y > 0.02 else { continue }
                d = BoneRig.distance(p, center + dir * 10, center + dir * arrow)
            }
            if d < 7, best.map({ d < $0.distance }) ?? true { best = (i, d) }
        }
        return best?.axis
    }
}
#endif
