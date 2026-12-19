#if os(macOS)
import AppKit
import Meridian

/// Lightweight 2D wireframe viewport guides for selected area light entities.
@MainActor enum AreaLightOverlay {
    static func draw(_ editor: Editor, view: ViewRays) {
        for id in editor.selectedIDs {
            guard let raw = editor.game.entities[id], raw.areaLight != nil,
                  let world = editor.game.presentedEntity(id) ?? editor.game.worldEntity(id),
                  let light = world.areaLight ?? raw.areaLight else { continue }
            drawLight(light, world: world, view: view)
        }
    }

    private static func pt(_ v: V2) -> CGPoint { CGPoint(x: CGFloat(v.x), y: CGFloat(v.y)) }

    private static func stroke(_ path: NSBezierPath, color: NSColor, width: CGFloat, dashed: Bool = false) {
        guard !path.isEmpty else { return }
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

    private static func appendArrow(_ start: D3, _ end: D3, side: D3, view: ViewRays, to path: NSBezierPath) {
        appendSegment(start, end, view: view, to: path)
        let dir = end - start
        let len = (dir.x * dir.x + dir.y * dir.y + dir.z * dir.z).squareRoot()
        guard len > 1e-6 else { return }
        let unit = dir / len
        let head = len * 0.22
        let base = end - unit * head
        appendSegment(end, base + side * (head * 0.55), view: view, to: path)
        appendSegment(end, base - side * (head * 0.55), view: view, to: path)
    }

    private static func appendArc(center: D3, u: D3, v: D3, radius: Double,
                                  from startAngle: Double = 0, to endAngle: Double = 2.0 * .pi,
                                  segments: Int = 36, view: ViewRays, into path: NSBezierPath) {
        var prev: D3?
        let span = endAngle - startAngle
        for i in 0...segments {
            let angle = startAngle + span * (Double(i) / Double(segments))
            let p = center + u * (cos(angle) * radius) + v * (sin(angle) * radius)
            if let prev { appendSegment(prev, p, view: view, to: path) }
            prev = p
        }
    }

    private static func drawLight(_ light: AreaLight, world: Entity, view: ViewRays) {
        let origin = world.position
        let turn = world.rotation
        let rx = turn.rotate(D3(1, 0, 0))
        let ry = turn.rotate(D3(0, 1, 0))
        let fwd = -turn.rotate(D3(0, 0, 1))
        let alpha: CGFloat = light.isEnabled ? 0.92 : 0.35
        let tint = NSColor.systemYellow.withAlphaComponent(alpha)
        let soft = NSColor.systemOrange.withAlphaComponent(alpha * 0.7)

        let frame = NSBezierPath()
        let guide = NSBezierPath()
        let spread = Double(light.resolvedSpread)
        let showSpread = (light.shape == .rectangle || light.shape == .disk) && spread < Double.pi - 0.02

        switch light.shape {
        case .rectangle:
            let hx = Double(light.width) * 0.5
            let hy = Double(light.height) * 0.5
            let c0 = origin - rx * hx - ry * hy
            let c1 = origin + rx * hx - ry * hy
            let c2 = origin + rx * hx + ry * hy
            let c3 = origin - rx * hx + ry * hy
            appendSegment(c0, c1, view: view, to: frame)
            appendSegment(c1, c2, view: view, to: frame)
            appendSegment(c2, c3, view: view, to: frame)
            appendSegment(c3, c0, view: view, to: frame)
            let arrowLen = max(0.5, min(2.0, max(hx, hy) * 1.4))
            appendArrow(origin, origin + fwd * arrowLen, side: ry, view: view, to: guide)
            if light.isTwoSided {
                appendArrow(origin, origin - fwd * (arrowLen * 0.65), side: ry, view: view, to: guide)
            }
            if showSpread {
                let half = spread * 0.5
                let tickLen = arrowLen * 1.15
                let reach = cos(half) * tickLen
                let out = sin(half) * tickLen
                for (corner, dir) in [(c0, (-rx - ry) * 0.7071), (c1, (rx - ry) * 0.7071),
                                      (c2, (rx + ry) * 0.7071), (c3, (-rx + ry) * 0.7071)] {
                    appendSegment(corner, corner + fwd * reach + dir * out, view: view, to: guide)
                }
            }

        case .disk:
            let r = Double(light.radius)
            appendArc(center: origin, u: rx, v: ry, radius: r, view: view, into: frame)
            let arrowLen = max(0.5, min(2.0, r * 1.6))
            appendArrow(origin, origin + fwd * arrowLen, side: ry, view: view, to: guide)
            if light.isTwoSided {
                appendArrow(origin, origin - fwd * (arrowLen * 0.65), side: ry, view: view, to: guide)
            }
            if showSpread {
                let half = spread * 0.5
                let tickLen = arrowLen * 1.15
                let reach = cos(half) * tickLen
                let out = sin(half) * tickLen
                for dir in [rx, -rx, ry, -ry] {
                    let edge = origin + dir * r
                    appendSegment(edge, edge + fwd * reach + dir * out, view: view, to: guide)
                }
            }

        case .sphere:
            let r = Double(light.radius)
            appendArc(center: origin, u: rx, v: ry, radius: r, view: view, into: frame)
            appendArc(center: origin, u: ry, v: fwd, radius: r, view: view, into: frame)
            appendArc(center: origin, u: fwd, v: rx, radius: r, view: view, into: frame)

        case .tube:
            let hl = Double(light.width) * 0.5
            let r = Double(light.radius)
            let left = origin - rx * hl
            let right = origin + rx * hl
            appendArc(center: left, u: ry, v: fwd, radius: r, segments: 24, view: view, into: frame)
            appendArc(center: right, u: ry, v: fwd, radius: r, segments: 24, view: view, into: frame)
            for dir in [ry, -ry, fwd, -fwd] {
                appendSegment(left + dir * r, right + dir * r, view: view, to: frame)
            }
            appendArc(center: left, u: ry, v: -rx, radius: r, from: 0, to: .pi, segments: 14, view: view, into: frame)
            appendArc(center: right, u: ry, v: rx, radius: r, from: 0, to: .pi, segments: 14, view: view, into: frame)
            appendArc(center: left, u: fwd, v: -rx, radius: r, from: 0, to: .pi, segments: 14, view: view, into: frame)
            appendArc(center: right, u: fwd, v: rx, radius: r, from: 0, to: .pi, segments: 14, view: view, into: frame)
        }

        stroke(frame, color: tint, width: 1.6)
        stroke(guide, color: soft, width: 1.1, dashed: true)
    }
}
#endif
