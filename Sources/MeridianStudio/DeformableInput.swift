#if os(macOS)
import AppKit
import Meridian

/// The viewport's deformable layer. In pin mode it draws the selected cloth,
/// rope or soft body's particles, free and held ones apart, and a click or a
/// dragged box picks them. Outside pin mode a selected rope shows a ring at
/// each point of its path; dragging one moves that point in the plane that
/// faces the camera, as a joint's anchor moves, as one undo step.
@MainActor final class DeformableInput {
    enum Drag {
        case box(start: V2, end: V2, mode: SelectMode)
        case point(index: Int, plane: D3)
    }
    private let editor: Editor
    private(set) var drag: Drag?
    /// Pixels from a particle or a path point that still grab it.
    static let reach: Float = 9
    /// Particles drawn in pin mode. A denser cloth shows every n-th.
    static let pointBudget = 20_000

    init(editor: Editor) { self.editor = editor }

    /// The selected rope's path in the world, when its points can be dragged.
    private var ropePath: (id: String, points: [D3])? {
        guard !editor.playing, editor.pinTarget == nil, editor.meshEdit == nil, editor.selectedIDs.count == 1,
              let item = editor.entity, item.deformable?.kind == .rope, let world = editor.game.worldEntity(item.id)
        else { return nil }
        return (item.id, RopeRules.points(world))
    }

    func draw(view: ViewRays) {
        DeformableOverlay.draw(editor, view: view)
        func point(_ p: V2) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
        if let id = editor.pinTarget, let points = editor.game.deformableParticles(id) {
            let settings = editor.entity?.deformable
            let holds = settings.flatMap { s in editor.game.deformableLayout(id).map { PinRules.holds(s, layout: $0) } } ?? [:]
            let picked = editor.physicsTools.picked
            let free = NSBezierPath(), pinned = NSBezierPath(), attached = NSBezierPath(), chosen = NSBezierPath()
            let stride = max(1, (points.count + Self.pointBudget - 1) / Self.pointBudget)
            for i in Swift.stride(from: 0, to: points.count, by: stride) {
                guard let q = view.project(points[i]) else { continue }
                let c = point(q)
                switch holds[i] {
                case .pinned?: pinned.appendRect(CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7))
                case .attached?: attached.appendRect(CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7))
                case nil: free.appendOval(in: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4))
                }
                if picked.contains(i) { chosen.appendOval(in: CGRect(x: c.x - 5.5, y: c.y - 5.5, width: 11, height: 11)) }
            }
            NSColor.white.withAlphaComponent(0.75).setFill()
            free.fill()
            NSColor.systemOrange.setFill()
            pinned.fill()
            NSColor.systemTeal.setFill()
            attached.fill()
            chosen.lineWidth = 1.6
            NSColor.systemYellow.setStroke()
            chosen.stroke()
            if case .box(let a, let b, _)? = drag {
                let low = pointwiseMin(a, b), high = pointwiseMax(a, b)
                let box = NSBezierPath(rect: CGRect(x: CGFloat(low.x), y: CGFloat(low.y),
                                                    width: CGFloat(high.x - low.x), height: CGFloat(high.y - low.y)))
                NSColor.systemYellow.withAlphaComponent(0.12).setFill()
                box.fill()
                box.lineWidth = 1
                NSColor.systemYellow.setStroke()
                box.stroke()
            }
        } else if let rope = ropePath {
            let line = NSBezierPath()
            var rings = [CGPoint]()
            for p in rope.points {
                guard let q = view.project(p) else { continue }
                if rings.isEmpty { line.move(to: point(q)) } else { line.line(to: point(q)) }
                rings.append(point(q))
            }
            line.setLineDash([4, 3], count: 2, phase: 0)
            line.lineWidth = 1
            NSColor.white.withAlphaComponent(0.6).setStroke()
            line.stroke()
            for (k, c) in rings.enumerated() {
                let ring = NSBezierPath(ovalIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12))
                let grabbed: Bool = if case .point(let index, _)? = drag { index == k } else { false }
                ring.lineWidth = grabbed ? 2.5 : 1.6
                NSColor.black.withAlphaComponent(0.45).setStroke()
                ring.stroke()
                NSColor.systemYellow.setStroke()
                ring.lineWidth = grabbed ? 2 : 1.2
                ring.stroke()
            }
        }
    }

    /// The path point under the pointer, if any.
    func pathPoint(at p: V2, view: ViewRays) -> Int? {
        guard let rope = ropePath else { return nil }
        return PinRules.nearest(rope.points, at: p, view: view, reach: Self.reach)
    }

    func mouseDown(_ p: V2, view: ViewRays, mode: SelectMode) -> Bool {
        if editor.pinTarget != nil {
            drag = .box(start: p, end: p, mode: mode)
            return true
        }
        guard let rope = ropePath, let index = pathPoint(at: p, view: view) else { return false }
        editor.beginGesture()
        drag = .point(index: index, plane: rope.points[index])
        return true
    }

    func mouseDragged(_ p: V2, view: ViewRays) -> Bool {
        switch drag {
        case .box(let start, _, let mode)?:
            drag = .box(start: start, end: p, mode: mode)
        case .point(let index, let plane)?:
            let eye = view.camera.position, ray = view.ray(p), normal = D3(view.camera.forward)
            let denominator = (ray * normal).sum()
            guard abs(denominator) > 1e-4 else { return true }
            let t = ((plane - eye) * normal).sum() / denominator
            guard t > 0, let id = editor.entity?.id, let world = editor.game.worldEntity(id) else { return true }
            editor.changeRope { RopeRules.moving($0, world: world, point: index, to: RopeRules.millimetres(eye + ray * t)) }
        case nil: return false
        }
        return true
    }

    func mouseUp(view: ViewRays) -> Bool {
        guard let finished = drag else { return false }
        drag = nil
        switch finished {
        case .box(let start, let end, let mode):
            guard let id = editor.pinTarget, let points = editor.game.deformableParticles(id) else { return true }
            let extent = end - start
            if abs(extent.x) < 4 && abs(extent.y) < 4 {
                let hit = PinRules.nearest(points, at: end, view: view, reach: Self.reach)
                editor.pickParticles(hit.map { [$0] } ?? [], mode: mode)
            } else {
                editor.pickParticles(PinRules.inside(points, from: start, to: end, view: view), mode: mode)
            }
        case .point:
            editor.finishGesture(label: "Move rope point")
        }
        return true
    }

    func cancel() {
        if case .point? = drag { editor.finishGesture(cancel: true) }
        drag = nil
    }
}
#endif
