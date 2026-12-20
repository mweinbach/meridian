#if os(macOS)
import AppKit
import Meridian

/// Lightweight 2D wireframe viewport guide showing the emitter shape of selected `ParticleSystem` entities.
@MainActor enum ParticleOverlay {
    static func draw(_ editor: Editor, view: ViewRays) {
        for id in editor.selectedIDs {
            guard let raw = editor.game.entities[id],
                  raw.particles != nil,
                  let world = editor.game.presentedEntity(id) ?? editor.game.worldEntity(id),
                  let ps = world.particles ?? raw.particles else { continue }
            drawEmitter(ps, id: id, world: world, game: editor.game, view: view)
        }
    }

    private static func pt(_ v: V2) -> CGPoint { CGPoint(x: CGFloat(v.x), y: CGFloat(v.y)) }

    private static func stroke(_ path: NSBezierPath, color: NSColor, width: CGFloat, dashed: Bool = false) {
        if dashed { path.setLineDash([5, 4], count: 2, phase: 0) }
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }

    private static func appendSegment(_ a: D3, _ b: D3, view: ViewRays, to path: NSBezierPath) {
        guard let pa = view.project(a), let pb = view.project(b) else { return }
        path.move(to: pt(pa))
        path.line(to: pt(pb))
    }

    private static func appendCircle(center: D3, u: D3, v: D3, segments: Int = 36,
                                     view: ViewRays, to path: NSBezierPath) {
        var prev: D3?
        for i in 0...segments {
            let a = Double(i) * (2.0 * .pi / Double(segments))
            let p = center + u * cos(a) + v * sin(a)
            if let prev { appendSegment(prev, p, view: view, to: path) }
            prev = p
        }
    }

    private static func appendBox(origin: D3, rx: D3, ry: D3, rz: D3, low: D3, high: D3,
                                  view: ViewRays, to path: NSBezierPath) {
        func corner(_ x: Double, _ y: Double, _ z: Double) -> D3 {
            origin + rx * x + ry * y + rz * z
        }
        let corners: [D3] = [
            corner(low.x, low.y, low.z),
            corner(high.x, low.y, low.z),
            corner(high.x, high.y, low.z),
            corner(low.x, high.y, low.z),
            corner(low.x, low.y, high.z),
            corner(high.x, low.y, high.z),
            corner(high.x, high.y, high.z),
            corner(low.x, high.y, high.z),
        ]
        let edges = [(0,1),(1,2),(2,3),(3,0),(4,5),(5,6),(6,7),(7,4),(0,4),(1,5),(2,6),(3,7)]
        for (a, b) in edges { appendSegment(corners[a], corners[b], view: view, to: path) }
    }

    private static func appendCross(origin: D3, rx: D3, ry: D3, rz: D3, arm: Double,
                                    view: ViewRays, to path: NSBezierPath) {
        appendSegment(origin - rx * arm, origin + rx * arm, view: view, to: path)
        appendSegment(origin - ry * arm, origin + ry * arm, view: view, to: path)
        appendSegment(origin - rz * arm, origin + rz * arm, view: view, to: path)
    }

    private static func drawEmitter(_ ps: ParticleSystem, id: String, world: Entity, game: Game, view: ViewRays) {
        let origin = world.position
        let turn = world.rotation
        let rx = turn.rotate(D3(1, 0, 0))
        let ry = turn.rotate(D3(0, 1, 0))
        let rz = turn.rotate(D3(0, 0, 1))
        let alpha: CGFloat = ps.enabled ? 0.92 : 0.35
        let tint: NSColor = ps.blend == .additive ? .systemYellow : .systemMint

        let shapePath = NSBezierPath()
        switch ps.shape {
        case .point:
            appendCross(origin: origin, rx: rx, ry: ry, rz: rz, arm: 0.25, view: view, to: shapePath)
            appendCircle(center: origin, u: rx * 0.14, v: rz * 0.14, segments: 24, view: view, to: shapePath)
        case .sphere(let radius):
            let r = max(0.05, Double(radius))
            appendCircle(center: origin, u: rx * r, v: ry * r, view: view, to: shapePath)
            appendCircle(center: origin, u: ry * r, v: rz * r, view: view, to: shapePath)
            appendCircle(center: origin, u: rz * r, v: rx * r, view: view, to: shapePath)
        case .box(let extents):
            let hx = max(0.02, Double(extents.x) * 0.5)
            let hy = max(0.02, Double(extents.y) * 0.5)
            let hz = max(0.02, Double(extents.z) * 0.5)
            appendBox(origin: origin, rx: rx, ry: ry, rz: rz,
                      low: D3(-hx, -hy, -hz), high: D3(hx, hy, hz), view: view, to: shapePath)
        case .cone(let angle, let radius):
            let baseR = Double(radius)
            let a = Double(angle)
            let length = max(0.9, baseR * 2.5)
            let topCenter = origin + ry * (cos(a) * length)
            let topR = max(0.04, baseR + sin(a) * length)
            if baseR > 1e-4 {
                appendCircle(center: origin, u: rx * baseR, v: rz * baseR, view: view, to: shapePath)
            }
            appendCircle(center: topCenter, u: rx * topR, v: rz * topR, view: view, to: shapePath)
            for k in 0..<4 {
                let phi = Double(k) * (.pi * 0.5)
                let radial = rx * cos(phi) + rz * sin(phi)
                let p0 = origin + radial * baseR
                let p1 = topCenter + radial * topR
                appendSegment(p0, p1, view: view, to: shapePath)
            }
        case .surfaceMesh:
            if let bounds = game.particleEmitterBounds(for: id) {
                appendBox(origin: origin, rx: rx, ry: ry, rz: rz,
                          low: D3(bounds.low), high: D3(bounds.high), view: view, to: shapePath)
            } else {
                appendCross(origin: origin, rx: rx, ry: ry, rz: rz, arm: 0.4, view: view, to: shapePath)
            }
        }
        stroke(shapePath, color: tint.withAlphaComponent(alpha), width: 1.4, dashed: ps.shape == .surfaceMesh)

        // Direction arrow along local +Y for directional shapes (box/cone).
        if case .cone = ps.shape {
            let arrow = NSBezierPath()
            let tip = origin + ry * 0.7
            appendSegment(origin, tip, view: view, to: arrow)
            appendSegment(tip, tip - ry * 0.16 + rx * 0.08, view: view, to: arrow)
            appendSegment(tip, tip - ry * 0.16 - rx * 0.08, view: view, to: arrow)
            stroke(arrow, color: NSColor.systemOrange.withAlphaComponent(alpha), width: 1.5)
        } else if case .box(let extents) = ps.shape {
            let arrow = NSBezierPath()
            let start = origin + ry * (Double(extents.y) * 0.5)
            let tip = start + ry * 0.55
            appendSegment(start, tip, view: view, to: arrow)
            appendSegment(tip, tip - ry * 0.14 + rx * 0.07, view: view, to: arrow)
            appendSegment(tip, tip - ry * 0.14 - rx * 0.07, view: view, to: arrow)
            stroke(arrow, color: NSColor.systemOrange.withAlphaComponent(alpha), width: 1.4)
        }
    }
}
#endif
