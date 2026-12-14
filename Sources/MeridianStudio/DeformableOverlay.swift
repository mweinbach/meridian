#if os(macOS)
import AppKit
import Meridian

/// With the collider overlay on, the thickness a selected cloth, rope or soft
/// body keeps from what it touches: a ring of that radius about each particle,
/// or a tube's outline along a rope's links. It reads the particles where
/// they are this frame, so it follows the simulation while playing.
@MainActor enum DeformableOverlay {
    /// Rings drawn per frame across every deformable. A denser cloth is
    /// thinned evenly to this many, so the cost does not grow with it.
    static let ringBudget = 2_000
    /// Rope links outlined per frame.
    static let linkBudget = 4_096

    struct Outline {
        var rings: [(center: CGPoint, radius: CGFloat)] = []
        var lines: [(CGPoint, CGPoint)] = []
    }

    static func outline(_ editor: Editor, view: ViewRays) -> Outline {
        var result = Outline()
        guard editor.physicsTools.showColliders else { return result }
        let game = editor.game, camera = view.camera
        let focal = Double(0.5 * view.size.y / tanf(camera.fovY * 0.5)), forward = D3(camera.forward)
        func pixels(_ radius: Double, at point: D3) -> CGFloat? {
            let depth = ((point - camera.position) * forward).sum()
            return depth > 0 ? CGFloat(radius * focal / depth) : nil
        }
        for id in editor.selectedIDs {
            guard let settings = game.entities[id]?.deformable, let points = game.deformableParticles(id), !points.isEmpty
            else { continue }
            let radius = settings.thickness ?? DeformableRules.thickness(settings.kind).defaults(settings.kind)
            if settings.kind == .rope {
                for (a, b) in zip(points, points.dropFirst()).prefix(linkBudget - result.lines.count / 2) {
                    guard let p = view.project(a), let q = view.project(b), let r = pixels(radius, at: a),
                          let s = pixels(radius, at: b) else { continue }
                    let along = q - p, length = (along.x * along.x + along.y * along.y).squareRoot()
                    guard length > 1e-3 else { continue }
                    let side = V2(-along.y, along.x) / length
                    for sign in [Float(1), -1] {
                        let u = p + side * Float(r) * sign, v = q + side * Float(s) * sign
                        result.lines.append((CGPoint(x: CGFloat(u.x), y: CGFloat(u.y)), CGPoint(x: CGFloat(v.x), y: CGFloat(v.y))))
                    }
                }
            } else {
                let room = ringBudget - result.rings.count
                guard room > 0 else { break }
                let stride = max(1, (points.count + room - 1) / room)
                for i in Swift.stride(from: 0, to: points.count, by: stride) {
                    guard let p = view.project(points[i]), let r = pixels(radius, at: points[i]) else { continue }
                    result.rings.append((CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)), max(1, r)))
                }
            }
        }
        return result
    }

    static func draw(_ editor: Editor, view: ViewRays) {
        let shape = outline(editor, view: view)
        guard !shape.rings.isEmpty || !shape.lines.isEmpty else { return }
        let path = NSBezierPath()
        for ring in shape.rings {
            path.appendOval(in: CGRect(x: ring.center.x - ring.radius, y: ring.center.y - ring.radius,
                                       width: ring.radius * 2, height: ring.radius * 2))
        }
        for (a, b) in shape.lines { path.move(to: a); path.line(to: b) }
        path.lineWidth = 1
        NSColor.systemOrange.withAlphaComponent(0.85).setStroke()
        path.stroke()
    }
}
#endif
