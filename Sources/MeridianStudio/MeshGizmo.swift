#if os(macOS)
import Foundation
import Meridian

/// The transform handle at the element pivot: three axes in the chosen orientation and a
/// free centre, a fixed size on screen. Hit-testing needs no window.
struct MeshGizmo: Equatable {
    /// Axis length and grab distances, in points.
    static let reach: Float = 64
    static let grip: Float = 8

    let center: V2
    /// Where each axis ends on screen; nil when that end is behind the camera.
    let tips: [V2?]

    init?(pivot: D3, frame: Mat3, view: ViewRays) {
        guard let center = view.project(pivot) else { return nil }
        self.center = center
        let unit = view.metres(at: pivot) * Double(Self.reach)
        tips = (0..<3).map { view.project(pivot + frame[$0] * unit) }
    }

    private static func distance(_ p: V2, toSegment a: V2, _ b: V2) -> Float {
        let d = b - a, span = d.x * d.x + d.y * d.y
        let t = span > 0 ? min(1, max(0, ((p.x - a.x) * d.x + (p.y - a.y) * d.y) / span)) : 0
        let gap = a + d * t - p
        return (gap.x * gap.x + gap.y * gap.y).squareRoot()
    }

    /// The handle under a point: the centre moves freely, an axis locks to it.
    func hit(_ p: V2) -> Constraint? {
        let gap = p - center
        if (gap.x * gap.x + gap.y * gap.y).squareRoot() <= Self.grip { return .free }
        var best: (Float, Int)?
        for (i, tip) in tips.enumerated() {
            guard let tip else { continue }
            let d = Self.distance(p, toSegment: center, tip)
            if d <= Self.grip, d < best?.0 ?? .infinity { best = (d, i) }
        }
        return best.map { .axis($0.1) }
    }
}

extension Editor {
    /// The handle for the selected elements, in the orientation setting; nil with nothing
    /// selected, during an operation, or with the plain select tool.
    func meshGizmo(view: ViewRays) -> MeshGizmo? {
        guard let session = meshEdit, session.operation == nil, tool != .select, tool != .sculpt,
              let pose = meshPose, let pivot = meshPivot(session, pose: pose) else { return nil }
        let frame: Mat3 = switch orientation {
        case .world: tool == .scale ? pose.rotation : .identity
        case .local: pose.rotation
        case .view: tool == .scale ? pose.rotation : Mat3(x: D3(view.camera.right), y: D3(view.camera.up), z: -D3(view.camera.forward))
        }
        return MeshGizmo(pivot: pivot, frame: frame, view: view)
    }

    /// The operation the active tool's handle starts.
    var meshGizmoTool: MeshOperation.Tool? {
        switch tool {
        case .move: .move
        case .rotate: .rotate
        case .scale: .scale
        case .select, .sculpt: nil
        }
    }
}
#endif
