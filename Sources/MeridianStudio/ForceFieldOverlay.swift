#if os(macOS)
import AppKit
import Meridian

/// Lightweight 2D wireframe viewport guides for selected force field entities.
@MainActor enum ForceFieldOverlay {
    static func draw(_ editor: Editor, view: ViewRays) {
        for id in editor.selectedIDs {
            guard let raw = editor.game.entities[id], raw.forceField != nil,
                  let world = editor.game.presentedEntity(id) ?? editor.game.worldEntity(id),
                  let field = world.forceField ?? raw.forceField else { continue }
            drawField(field, world: world, view: view)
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

    private static func appendCircle(center: D3, u: D3, v: D3, radius: Double, segments: Int = 36,
                                     view: ViewRays, to path: NSBezierPath) {
        var prev: D3?
        for i in 0...segments {
            let angle = Double(i) * (2.0 * .pi / Double(segments))
            let p = center + u * (cos(angle) * radius) + v * (sin(angle) * radius)
            if let prev { appendSegment(prev, p, view: view, to: path) }
            prev = p
        }
    }

    private static func drawField(_ field: ForceField, world: Entity, view: ViewRays) {
        let origin = world.position
        let turn = world.rotation
        let rx = turn.rotate(D3(1, 0, 0))
        let ry = turn.rotate(D3(0, 1, 0))
        let rz = turn.rotate(D3(0, 0, 1))
        let forward = -rz
        let sign: Double = field.strength >= 0 ? 1 : -1
        let activeAlpha: CGFloat = field.isEnabled ? 0.9 : 0.35

        let tint: NSColor
        switch field.kind {
        case .wind: tint = .systemCyan
        case .point: tint = field.strength >= 0 ? .systemOrange : .systemIndigo
        case .vortex: tint = .systemTeal
        case .turbulence: tint = .systemPurple
        case .drag: tint = .systemYellow
        }

        let guide = NSBezierPath()
        let guideRadius = max(0.6, min(2.0, field.maxDistance.map { $0 * 0.4 } ?? 1.2))

        switch field.kind {
        case .wind:
            let offsets: [(Double, Double)] = [(0, 0), (0.6, 0), (-0.6, 0), (0, 0.6), (0, -0.6)]
            let span = guideRadius * 1.6
            for (ox, oy) in offsets {
                let c = origin + rx * (ox * guideRadius) + ry * (oy * guideRadius)
                let a = c - forward * (span * 0.5 * sign)
                let b = c + forward * (span * 0.5 * sign)
                appendArrow(a, b, side: ry, view: view, to: guide)
            }

        case .point:
            let dirs: [D3] = [
                rx, -rx, ry, -ry, rz, -rz,
                (rx + ry) * 0.707, (rx - ry) * 0.707, (-rx + ry) * 0.707, (-rx - ry) * 0.707,
                (rz + ry) * 0.707, (rz - ry) * 0.707, (-rz + ry) * 0.707, (-rz - ry) * 0.707
            ]
            for d in dirs {
                let inner = origin + d * (guideRadius * 0.25)
                let outer = origin + d * guideRadius
                let side = abs(d.y) < 0.9 ? ry : rx
                if sign >= 0 {
                    appendArrow(inner, outer, side: side, view: view, to: guide)
                } else {
                    appendArrow(outer, inner, side: side, view: view, to: guide)
                }
            }

        case .vortex:
            let heights: [Double] = [-0.6, 0, 0.6]
            let radii: [Double] = [0.65, 1.0, 1.35]
            for (h, rFrac) in zip(heights, radii) {
                let r = guideRadius * rFrac
                let c = origin + ry * (h * guideRadius)
                appendCircle(center: c, u: rx, v: rz, radius: r, segments: 28, view: view, to: guide)
                // Add two tangential arrowheads.
                for a0 in [0.0, Double.pi] {
                    let p0 = c + rx * (cos(a0) * r) + rz * (sin(a0) * r)
                    let tang = (-rx * sin(a0) + rz * cos(a0)) * (-sign)
                    let radial = rx * cos(a0) + rz * sin(a0)
                    appendArrow(p0, p0 + tang * (r * 0.35), side: radial, view: view, to: guide)
                }
            }
            let lift = Double(field.resolvedLift)
            if abs(lift) > 0.05 {
                let ls: Double = lift * sign >= 0 ? 1 : -1
                appendArrow(origin - ry * (guideRadius * 0.9 * ls), origin + ry * (guideRadius * 0.9 * ls),
                            side: rx, view: view, to: guide)
            }

        case .turbulence:
            for (u, v) in [(rx, ry), (ry, rz), (rz, rx)] {
                var prev: D3?
                for i in 0...32 {
                    let t = Double(i) * (2.0 * .pi / 32.0)
                    let wobble = 1.0 + 0.18 * sin(t * 4.0)
                    let p = origin + u * (cos(t) * guideRadius * wobble) + v * (sin(t) * guideRadius * wobble)
                    if let prev { appendSegment(prev, p, view: view, to: guide) }
                    prev = p
                }
            }

        case .drag:
            let dirs: [D3] = [rx, -rx, ry, -ry, rz, -rz]
            for d in dirs {
                let outer = origin + d * guideRadius
                let inner = origin + d * (guideRadius * 0.35)
                let side = abs(d.y) < 0.9 ? ry : rx
                appendArrow(outer, inner, side: side, view: view, to: guide)
            }
        }

        stroke(guide, color: tint.withAlphaComponent(activeAlpha), width: 1.4,
               dashed: field.kind == .turbulence || field.kind == .drag)

        // Draw shape / falloff boundary outline.
        let boundsPath = NSBezierPath()
        switch field.shape {
        case .sphere:
            let r = field.resolvedSphereRadius
            appendCircle(center: origin, u: rx, v: ry, radius: r, view: view, to: boundsPath)
            appendCircle(center: origin, u: ry, v: rz, radius: r, view: view, to: boundsPath)
            appendCircle(center: origin, u: rz, v: rx, radius: r, view: view, to: boundsPath)
        case .box:
            let hx = Double(world.scale.x) * 0.5
            let hy = Double(world.scale.y) * 0.5
            let hz = Double(world.scale.z) * 0.5
            let corners: [D3] = [
                origin - rx * hx - ry * hy - rz * hz,
                origin + rx * hx - ry * hy - rz * hz,
                origin + rx * hx + ry * hy - rz * hz,
                origin - rx * hx + ry * hy - rz * hz,
                origin - rx * hx - ry * hy + rz * hz,
                origin + rx * hx - ry * hy + rz * hz,
                origin + rx * hx + ry * hy + rz * hz,
                origin - rx * hx + ry * hy + rz * hz
            ]
            let edges = [(0,1),(1,2),(2,3),(3,0),(4,5),(5,6),(6,7),(7,4),(0,4),(1,5),(2,6),(3,7)]
            for (a, b) in edges { appendSegment(corners[a], corners[b], view: view, to: boundsPath) }
        case .infinite:
            if let r = field.maxDistance {
                appendCircle(center: origin, u: rx, v: ry, radius: r, view: view, to: boundsPath)
                appendCircle(center: origin, u: ry, v: rz, radius: r, view: view, to: boundsPath)
                appendCircle(center: origin, u: rz, v: rx, radius: r, view: view, to: boundsPath)
            }
        }
        if !boundsPath.isEmpty {
            stroke(boundsPath, color: tint.withAlphaComponent(activeAlpha * 0.6), width: 1.0, dashed: true)
        }
    }
}
#endif
