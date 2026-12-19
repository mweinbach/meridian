#if os(macOS)
import AppKit
import Meridian

extension Editor {
    /// Stage the live tinted heatmap mesh, mirror planes and 3D brush ring on
    /// `shown` (the world game or the staged sequence copy).
    func showWeightPaint(in shown: Game) {
        guard let mode = weightPainting, let bench = syncWeightBench(in: shown) else { return }
        var display = shown.modelingDisplay(for: mode.entity) ?? ModelingDisplay()
        display.planes = []
        display.rings = []
        display.addPlanes(of: mode.symmetry)
        if mode.mode != .select, let hover = bench.hover {
            display.addRing(at: hover.point, normal: hover.normal, radius: mode.radius,
                            symmetry: mode.symmetry, objectSpace: true)
        }
        bench.present(in: shown, display: display)
    }

    /// The cage point under the pointer: in the shape's rest space, with the
    /// nearest cage vertex and its view depth, using the cached `SurfaceTree`.
    func weightHit(_ p: V2, view: ViewRays) -> (point: V3, vertex: Int, depth: Float)? {
        guard let mode = weightPainting, let bench = syncWeightBench(),
              let item = presented.game.worldEntity(mode.entity),
              let hit = bench.raycast(screen: p, view: view, entityPose: Pose(item)) else { return nil }
        bench.hover = (hit.posedPoint, hit.normal, hit.depth)
        return (hit.point, hit.vertex, hit.depth)
    }

    func weightPointerDown(_ p: V2, view: ViewRays, shift: Bool, option: Bool) -> Bool {
        guard let mode = weightPainting, !option else { return false }
        guard let hit = weightHit(p, view: view) else { return true }
        if mode.mode == .select { pickWeightVertex(hit.vertex, extend: shift) } else { beginWeightStroke(at: hit.point) }
        return true
    }

    func weightPointerDragged(_ p: V2, view: ViewRays) -> Bool {
        guard var mode = weightPainting, mode.last != nil else { return false }
        mode.cursor = p
        weightPaint = mode
        if let hit = weightHit(p, view: view) { continueWeightStroke(to: hit.point) }
        return true
    }

    func weightPointerUp() -> Bool {
        guard weightPainting != nil else { return false }
        endWeightStroke()
        return true
    }

    func weightPointerMoved(_ p: V2, view: ViewRays? = nil) -> Bool {
        guard var mode = weightPainting else { return false }
        mode.cursor = p
        weightPaint = mode
        if let view, let bench = weightBench, let item = presented.game.worldEntity(mode.entity) {
            if let hit = bench.raycast(screen: p, view: view, entityPose: Pose(item)) {
                bench.hover = (hit.posedPoint, hit.normal, hit.depth)
            } else {
                bench.hover = nil
            }
            invalidate()
        }
        return true
    }

    /// Draw skeleton sticks, picked vertex dots and the screen-space brush ring
    /// into the viewport's flipped guide layer. The per-vertex heatmap itself
    /// is streamed through `LiveMesh` tints in `showWeightPaint(in:)`.
    func drawWeights(view: ViewRays, in bounds: CGRect) -> Bool {
        guard let mode = weightPainting, NSGraphicsContext.current?.cgContext != nil else { return false }
        let bench = syncWeightBench()
        func stroke(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat) {
            path.lineWidth = width + 1.6
            NSColor.black.withAlphaComponent(0.45).setStroke()
            path.stroke()
            path.lineWidth = width
            color.setStroke()
            path.stroke()
        }
        // Picked vertices in Select mode (and kept visible while painting).
        if !mode.selected.isEmpty, let bench, let item = presented.game.worldEntity(mode.entity) {
            let pose = Pose(item)
            let gold = NSColor(srgbRed: 1, green: 0.74, blue: 0.36, alpha: 1)
            for v in mode.selected where v < bench.posedPositions.count {
                let world = pose.position + pose.rotation(D3(bench.posedPositions[v]) * pose.scale)
                guard let screen = view.project(world) else { continue }
                let r: CGFloat = 3.2
                let dot = NSBezierPath(ovalIn: CGRect(x: CGFloat(screen.x) - r, y: CGFloat(screen.y) - r, width: r * 2, height: r * 2))
                gold.setFill()
                dot.fill()
                stroke(dot, .white, 0.8)
            }
        }
        // Bones as sticks, the painted joint in white.
        if let joints = try? presented.game.joints(of: mode.entity) {
            let heads = Dictionary(uniqueKeysWithValues: joints.map { ($0.name, BoneMath.point($0.world.translation)) })
            for joint in joints {
                guard let head = view.project(heads[joint.name]!) else { continue }
                let active = joint.name == mode.joint, tint: NSColor = active ? .white : NSColor(white: 0.8, alpha: 0.7)
                if let parent = joint.parent.flatMap({ heads[$0] }).flatMap(view.project) {
                    let stick = NSBezierPath()
                    stick.move(to: CGPoint(x: CGFloat(parent.x), y: CGFloat(parent.y)))
                    stick.line(to: CGPoint(x: CGFloat(head.x), y: CGFloat(head.y)))
                    stroke(stick, joint.parent == mode.joint ? .white : NSColor(white: 0.8, alpha: 0.7), joint.parent == mode.joint ? 2 : 1)
                }
                let r: CGFloat = active ? 4.5 : 2.5
                stroke(NSBezierPath(ovalIn: CGRect(x: CGFloat(head.x) - r, y: CGFloat(head.y) - r, width: r * 2, height: r * 2)), tint, 1.4)
            }
        }
        // Screen-space brush ring sized from the hit depth under the pointer.
        if let cursor = mode.cursor, mode.mode != .select {
            var r: CGFloat = 8
            if let hit = weightHit(cursor, view: view), hit.depth > view.camera.near,
               let item = presented.game.worldEntity(mode.entity) {
                let focal = 0.5 * view.size.y / tanf(view.camera.fovY * 0.5)
                r = CGFloat(mode.radius * abs(item.scale.x) * focal / hit.depth)
            }
            stroke(NSBezierPath(ovalIn: CGRect(x: CGFloat(cursor.x) - r, y: CGFloat(cursor.y) - r, width: r * 2, height: r * 2)), .white, 1.2)
        }
        return true
    }
}
#endif
