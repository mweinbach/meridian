#if os(macOS)
import AppKit
import Meridian

/// Editor guides only. An occluded target ends at the remembered location,
/// so the overlay cannot reveal movement behind cover.
@MainActor enum AgentOverlay {
    static func draw(_ actor: Entity, route: ActorRoute, camera: Camera, size: V2) {
        let view = ViewRays(camera: camera, size: size)
        func project(_ p: D3) -> CGPoint? {
            guard let pixel = view.project(p) else { return nil }
            return CGPoint(x: CGFloat(pixel.x), y: CGFloat(pixel.y))
        }
        func line(_ nodes: [D3], _ color: NSColor, radius: CGFloat = 0) {
            let path = NSBezierPath()
            var connected = false
            for node in nodes {
                guard let p = project(node) else { connected = false; continue }
                if connected { path.line(to: p) } else { path.move(to: p) }
                if radius > 0 {
                    let box = CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius)
                    color.setStroke()
                    NSBezierPath(ovalIn: box).stroke()
                }
                connected = true
            }
            NSColor.black.withAlphaComponent(0.45).setStroke()
            path.lineWidth = 3.5
            path.stroke()
            color.setStroke()
            path.lineWidth = 1.7
            path.stroke()
        }
        let lift = D3(0, 0.04, 0)
        let remaining = route.path.points.dropFirst(route.waypoint)
        let path = route.agent == nil ? route.path.points : [actor.position] + Array(remaining)
        line(path.map { $0 + lift }, route.status == .blocked ? .systemRed : .systemTeal, radius: 3)
        guard let agent = route.agent else { return }
        let plan = agent.plan
        line(plan.patrol.map { $0 + lift }, .systemIndigo, radius: 5)
        if let goal = agent.goal { line([goal], route.status == .blocked ? .systemRed : .systemOrange, radius: 8) }
        let eye = actor.position + D3(0, 1.55, 0)
        if let target = agent.lastKnown ?? plan.lookAt {
            let color = agent.visible ? NSColor.systemGreen : .systemYellow
            line([eye, target + D3(0, 1.35, 0)], color, radius: 4)
        }
        guard plan.reaction != .ignore else { return }
        let heading = Double(actor.yaw - route.yawOffset)
        let arc: [D3] = (0...40).map { i in
            let yaw = heading + (Double(i) / 40 - 0.5) * plan.fieldOfView * .pi / 180
            return eye + D3(sin(yaw), 0, -cos(yaw)) * plan.sightRange
        }
        line([eye] + arc + [eye], .systemCyan.withAlphaComponent(0.65))
    }
}
#endif
