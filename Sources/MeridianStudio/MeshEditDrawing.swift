#if os(macOS)
import AppKit
import Meridian

extension MeshEditInput {
    private static let hoverTint = NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 1)
    private static let gold = NSColor(srgbRed: 1, green: 0.74, blue: 0.36, alpha: 1)
    private static let axes = [NSColor(srgbRed: 1, green: 0.48, blue: 0.48, alpha: 1), hoverTint,
                               NSColor(srgbRed: 0.44, green: 0.7, blue: 1, alpha: 1)]

    /// Draw edit mode into the viewport's flipped guide layer. Returns false when the mode
    /// is off, so the caller draws its object markers instead.
    func draw(view: ViewRays, in bounds: CGRect, backing: CGFloat?) -> Bool {
        guard let session = editor.meshSession, let context = NSGraphicsContext.current?.cgContext else { return false }
        self.backing = Float(max(1, min(2, backing ?? 2)))
        func point(_ p: V2) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
        func stroke(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat) {
            path.lineWidth = width + 2
            path.lineCapStyle = .round
            NSColor.black.withAlphaComponent(0.48).setStroke()
            path.stroke()
            path.lineWidth = width
            color.setStroke()
            path.stroke()
        }
        func ring(_ center: V2, _ r: CGFloat, _ color: NSColor, _ width: CGFloat) {
            stroke(NSBezierPath(ovalIn: CGRect(x: CGFloat(center.x) - r, y: CGFloat(center.y) - r, width: r * 2, height: r * 2)), color, width)
        }
        func segment(_ a: V2, _ b: V2) -> NSBezierPath {
            let path = NSBezierPath()
            path.move(to: point(a))
            path.line(to: point(b))
            return path
        }
        let shown = picture(session, view: view)
        for target in session.peers + [session] {
            guard let (image, _) = target === session ? shown : picture(target, view: view) else { continue }
            // The picture's first row is the top of the view; this layer's y runs downward.
            context.saveGState()
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(origin: .zero, size: bounds.size))
            context.restoreGState()
        }
        if let projection = shown?.1, session.operation == nil, let hover = session.hover, hover < session.mesh.count(of: session.element) {
            drawHover(hover, session: session, projection: projection, stroke: stroke, ring: ring, point: point)
        }
        if let op = session.operation { drawOperation(op, view: view, bounds: bounds, stroke: stroke, ring: ring, segment: segment) }
        else if let gizmo = editor.meshGizmo(view: view) {
            for (i, tip) in gizmo.tips.enumerated() {
                guard let tip else { continue }
                stroke(segment(gizmo.center, tip), Self.axes[i], 2)
                if editor.tool == .scale {
                    stroke(NSBezierPath(rect: CGRect(x: CGFloat(tip.x) - 3.5, y: CGFloat(tip.y) - 3.5, width: 7, height: 7)), Self.axes[i], 2)
                } else { ring(tip, editor.tool == .rotate ? 4.5 : 3, Self.axes[i], 2) }
            }
            ring(gizmo.center, 5.5, .white, 1.4)
        }
        if let snap = editor.snapIndicator, let p = view.project(snap.point) { ring(p, 6, .systemOrange, 1.6) }
        drawRetopology(session, view: view)
        switch region {
        case .box(let a, let b):
            let rect = CGRect(x: CGFloat(min(a.x, b.x)), y: CGFloat(min(a.y, b.y)), width: CGFloat(abs(b.x - a.x)), height: CGFloat(abs(b.y - a.y)))
            NSColor.white.withAlphaComponent(0.08).setFill()
            NSBezierPath(rect: rect).fill()
            let outline = NSBezierPath(rect: rect)
            outline.setLineDash([4, 3], count: 2, phase: 0)
            stroke(outline, .white, 1)
        case .lasso(let outline):
            let path = NSBezierPath()
            for (i, p) in outline.enumerated() { if i == 0 { path.move(to: point(p)) } else { path.line(to: point(p)) } }
            path.close()
            NSColor.white.withAlphaComponent(0.08).setFill()
            path.fill()
            path.setLineDash([4, 3], count: 2, phase: 0)
            stroke(path, .white, 1)
        case nil: break
        }
        return true
    }

    private func drawHover(_ hover: Int, session: MeshEdit, projection: MeshProjection, stroke: (NSBezierPath, NSColor, CGFloat) -> Void,
                           ring: (V2, CGFloat, NSColor, CGFloat) -> Void, point: (V2) -> CGPoint) {
        let mesh = session.mesh
        switch session.element {
        case .vertex: if let p = projection.point(hover) { ring(p, 5, Self.hoverTint, 1.6) }
        case .edge:
            guard let (a, b) = projection.segment(session.geometry.ends[hover]) else { return }
            let path = NSBezierPath()
            path.move(to: point(projection.project(a) / projection.scale))
            path.line(to: point(projection.project(b) / projection.scale))
            stroke(path, Self.hoverTint, 2.2)
        case .face:
            let corners = mesh.face(hover).map { projection.point(mesh.corners[$0]) }
            guard corners.allSatisfy({ $0 != nil }), let first = corners.first ?? nil else { return }
            let path = NSBezierPath()
            path.move(to: point(first))
            for corner in corners.dropFirst() { path.line(to: point(corner!)) }
            path.close()
            Self.hoverTint.withAlphaComponent(0.16).setFill()
            path.fill()
            stroke(path, Self.hoverTint, 1.6)
        }
    }

    private func drawOperation(_ op: MeshOperation, view: ViewRays, bounds: CGRect, stroke: (NSBezierPath, NSColor, CGFloat) -> Void,
                               ring: (V2, CGFloat, NSColor, CGFloat) -> Void, segment: (V2, V2) -> NSBezierPath) {
        if let transform = op.transform, let center = view.project(transform.pivot) {
            // The locked axes run through the pivot, as far as the view.
            let reach = view.metres(at: transform.pivot) * Double(max(view.size.x, view.size.y)) * 2
            let locked: [Int] = switch transform.constraint {
            case .free: []
            case .axis(let i): [i]
            case .plane(let i): [0, 1, 2].filter { $0 != i }
            }
            for i in locked {
                let axis = transform.frame[i]
                if let a = view.project(transform.pivot - axis * reach) ?? view.project(transform.pivot - axis * (reach / 40)),
                   let b = view.project(transform.pivot + axis * reach) ?? view.project(transform.pivot + axis * (reach / 40)) {
                    stroke(segment(a, b), Self.axes[i].withAlphaComponent(0.85), 1.2)
                }
            }
            ring(center, 5, .white, 1.4)
            if let pointer, transform.kind != .move, !op.gizmo {
                let lead = segment(center, pointer)
                lead.setLineDash([3, 3], count: 2, phase: 0)
                stroke(lead, .white, 1)
            }
        } else if let line = op.line {
            stroke(segment(line.0, line.1), Self.gold, 1.6)
            ring(line.0, 3, Self.gold, 1.6)
            ring(line.1, 3, Self.gold, 1.6)
        } else if op.tool == .inset || op.tool == .bevel, let pointer, let center = view.project(op.anchor) {
            let lead = segment(center, pointer)
            lead.setLineDash([3, 3], count: 2, phase: 0)
            stroke(lead, .white, 1)
        }
        let hint = op.tool == .loopCut && !op.sliding ? "wheel sets cuts  ·  click places  ·  Esc cancels"
            : op.tool == .bevel ? "wheel sets segments, with Shift the profile  ·  click or Return confirms  ·  Esc cancels"
            : op.tool == .knife || op.tool == .bisect ? "release to cut  ·  Esc cancels"
            : op.gizmo ? "release to confirm  ·  right-click cancels" : "click or Return confirms  ·  Esc or right-click cancels"
        var lines = [(op.summary, NSColor.white), (hint, NSColor(white: 0.72, alpha: 1))]
        if !op.live { lines.insert(("Dense mesh: the shaded surface updates when you confirm", Self.gold), at: 1) }
        if let note = op.note { lines.insert((note, NSColor.systemOrange), at: 1) }
        badge(lines, bounds: bounds)
    }

    /// Text lines in a dark plate at the lower left, like the viewport's own badges.
    private func badge(_ lines: [(String, NSColor)], bounds: CGRect) {
        let labels = lines.map { NSAttributedString(string: $0.0, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium), .foregroundColor: $0.1]) }
        let width = min(bounds.width - 48, labels.map { $0.size().width }.max() ?? 0), height = labels.reduce(0) { $0 + $1.size().height + 3 } - 3
        let box = CGRect(x: 14, y: bounds.maxY - height - 26, width: width + 20, height: height + 12)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        var y = box.minY + 6
        for label in labels {
            label.draw(with: CGRect(x: box.minX + 10, y: y, width: width, height: label.size().height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            y += label.size().height + 3
        }
    }
}

extension StageView {
    /// Command keys reach edit mode before the menu bar, so ⌘A selects elements, not objects.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.contains(.command),
           meshInput.keyEquivalent(event, view: ViewRays(camera: meshInput.editor.game.camera, size: V2(Float(bounds.width), Float(bounds.height)))) {
            refreshGuides()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
#endif
