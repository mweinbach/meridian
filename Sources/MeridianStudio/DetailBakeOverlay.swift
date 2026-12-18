#if os(macOS)
import AppKit
import Meridian

/// The Bake panel's cage, drawn over the low object where it stands. Rays
/// start on this outline and look inward for the high surface.
@MainActor enum DetailBakeOverlay {
    static func draw(_ editor: Editor, view: ViewRays) {
        guard let session = editor.detailBake, !session.outline.isEmpty,
              let world = editor.game.worldEntity(session.low) else { return }
        let pose = Pose(world)
        func place(_ p: V3) -> D3 { pose.position + pose.rotation(D3(p) * pose.scale) }
        let path = NSBezierPath()
        for (a, b) in session.outline {
            guard let p = view.project(place(a)), let q = view.project(place(b)) else { continue }
            path.move(to: CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)))
            path.line(to: CGPoint(x: CGFloat(q.x), y: CGFloat(q.y)))
        }
        path.lineWidth = 0.75
        NSColor.systemOrange.withAlphaComponent(0.7).setStroke()
        path.stroke()
    }
}
#endif
