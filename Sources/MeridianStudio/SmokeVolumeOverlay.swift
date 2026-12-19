#if os(macOS)
import AppKit
import Meridian

/// Lightweight 2D wireframe viewport guides for selected smoke domains and emitters.
@MainActor enum SmokeVolumeOverlay {
    static func draw(_ editor: Editor, view: ViewRays) {
        for id in editor.selectedIDs {
            guard let raw = editor.game.entities[id],
                  raw.smokeVolume != nil || raw.smokeEmitter != nil,
                  let world = editor.game.presentedEntity(id) ?? editor.game.worldEntity(id) else { continue }
            if let vol = world.smokeVolume ?? raw.smokeVolume {
                drawDomain(vol, world: world, view: view)
            }
            if let em = world.smokeEmitter ?? raw.smokeEmitter {
                drawEmitter(em, world: world, view: view)
            }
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
        let head = min(0.35, len * 0.25)
        let base = end - unit * head
        appendSegment(end, base + side * (head * 0.5), view: view, to: path)
        appendSegment(end, base - side * (head * 0.5), view: view, to: path)
    }

    private static func appendCircle(center: D3, u: D3, v: D3, segments: Int = 32,
                                     view: ViewRays, to path: NSBezierPath) {
        var prev: D3?
        for i in 0...segments {
            let a = Double(i) * (2.0 * .pi / Double(segments))
            let p = center + u * cos(a) + v * sin(a)
            if let prev { appendSegment(prev, p, view: view, to: path) }
            prev = p
        }
    }

    private static func appendBox(origin: D3, rx: D3, ry: D3, rz: D3, hx: Double, hy: Double, hz: Double,
                                  view: ViewRays, to path: NSBezierPath) {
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
        for (a, b) in edges { appendSegment(corners[a], corners[b], view: view, to: path) }
    }

    private static func drawDomain(_ vol: SmokeVolume, world: Entity, view: ViewRays) {
        let origin = world.position
        let turn = world.rotation
        let rx = turn.rotate(D3(1, 0, 0))
        let ry = turn.rotate(D3(0, 1, 0))
        let rz = turn.rotate(D3(0, 0, 1))
        let hx = abs(Double(world.scale.x)) * 0.5
        let hy = abs(Double(world.scale.y)) * 0.5
        let hz = abs(Double(world.scale.z)) * 0.5
        let alpha: CGFloat = vol.isEnabled ? 0.9 : 0.35
        let tint: NSColor = vol.kind == .smoke ? .systemTeal : .systemOrange

        let box = NSBezierPath()
        appendBox(origin: origin, rx: rx, ry: ry, rz: rz, hx: hx, hy: hy, hz: hz, view: view, to: box)
        stroke(box, color: tint.withAlphaComponent(alpha), width: 1.4)

        // Subtle grid-tick marks on the floor face (-Y) reflecting domain subdivision.
        let floor = NSBezierPath()
        let floorCenter = origin - ry * hy
        let ticksX = min(16, max(2, vol.nx / 4))
        let ticksZ = min(16, max(2, vol.nz / 4))
        for i in 1..<ticksX {
            let f = (Double(i) / Double(ticksX) - 0.5) * 2.0 * hx
            appendSegment(floorCenter + rx * f - rz * hz, floorCenter + rx * f + rz * hz, view: view, to: floor)
        }
        for k in 1..<ticksZ {
            let f = (Double(k) / Double(ticksZ) - 0.5) * 2.0 * hz
            appendSegment(floorCenter - rx * hx + rz * f, floorCenter + rx * hx + rz * f, view: view, to: floor)
        }
        stroke(floor, color: tint.withAlphaComponent(alpha * 0.35), width: 0.9)
    }

    private static func drawEmitter(_ em: SmokeEmitter, world: Entity, view: ViewRays) {
        let origin = world.position
        let turn = world.rotation
        let rx = turn.rotate(D3(1, 0, 0))
        let ry = turn.rotate(D3(0, 1, 0))
        let rz = turn.rotate(D3(0, 0, 1))
        let hx = abs(Double(world.scale.x)) * 0.5
        let hy = abs(Double(world.scale.y)) * 0.5
        let hz = abs(Double(world.scale.z)) * 0.5
        let alpha: CGFloat = em.isEnabled ? 0.95 : 0.35
        let tint: NSColor = em.fuel > 0 || em.temperature > 0.5 ? .systemOrange : .systemGray

        let shape = NSBezierPath()
        switch em.shape {
        case .sphere:
            appendCircle(center: origin, u: rx * hx, v: ry * hy, view: view, to: shape)
            appendCircle(center: origin, u: ry * hy, v: rz * hz, view: view, to: shape)
            appendCircle(center: origin, u: rz * hz, v: rx * hx, view: view, to: shape)
        case .box:
            appendBox(origin: origin, rx: rx, ry: ry, rz: rz, hx: hx, hy: hy, hz: hz, view: view, to: shape)
        case .cylinder:
            let top = origin + ry * hy
            let bot = origin - ry * hy
            appendCircle(center: top, u: rx * hx, v: rz * hz, view: view, to: shape)
            appendCircle(center: bot, u: rx * hx, v: rz * hz, view: view, to: shape)
            appendSegment(top + rx * hx, bot + rx * hx, view: view, to: shape)
            appendSegment(top - rx * hx, bot - rx * hx, view: view, to: shape)
            appendSegment(top + rz * hz, bot + rz * hz, view: view, to: shape)
            appendSegment(top - rz * hz, bot - rz * hz, view: view, to: shape)
        }
        stroke(shape, color: tint.withAlphaComponent(alpha), width: 1.3, dashed: true)

        let worldVel = turn.rotate(D3(em.velocity))
        let speed = (worldVel.x * worldVel.x + worldVel.y * worldVel.y + worldVel.z * worldVel.z).squareRoot()
        if speed > 0.05 {
            let arrowLen = min(3.0, max(0.4, speed * 0.5))
            let dir = worldVel / speed
            let side = abs(dir.y) < 0.9 ? D3(0, 1, 0) : D3(1, 0, 0)
            let arrow = NSBezierPath()
            appendArrow(origin, origin + dir * arrowLen, side: side, view: view, to: arrow)
            stroke(arrow, color: NSColor.systemYellow.withAlphaComponent(alpha), width: 1.5)
        }
    }
}
#endif
