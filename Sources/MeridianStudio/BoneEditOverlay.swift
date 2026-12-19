#if os(macOS)
import AppKit
import Meridian

/// Viewport overlay for bone edit mode: octahedral/tapered bones, joint spheres,
/// active local-axis triad showing roll, optional joint name labels, axis lock
/// guide lines, marquee selection rectangle and modal gesture readout.
extension Editor {
    @discardableResult
    func drawBoneEdit(view: ViewRays, badge: (String, NSColor) -> Void) -> Bool {
        guard let mode = boneEditing, let rig = boneEditRig() else { return false }
        let mint = NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 1)
        let gold = NSColor(srgbRed: 1, green: 0.74, blue: 0.36, alpha: 1)
        let amber = NSColor(srgbRed: 1, green: 0.62, blue: 0.22, alpha: 1)
        let slate = NSColor(srgbRed: 0.78, green: 0.83, blue: 0.9, alpha: 1)
        let parentTint = NSColor(srgbRed: 0.62, green: 0.76, blue: 1, alpha: 0.9)
        let activeParent = mode.active.flatMap { rig[$0]?.parent }

        func pt(_ p: V2) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
        func stroke(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat) {
            path.lineWidth = width + 1.8
            NSColor.black.withAlphaComponent(0.5 * color.alphaComponent).setStroke()
            path.stroke()
            path.lineWidth = width
            color.setStroke()
            path.stroke()
        }

        // Draw subtle dashed parent links when a child does not sit directly at its parent's tail.
        for node in rig.nodes {
            guard let parentName = node.parent, let parent = rig[parentName] else { continue }
            let gap = node.head - parent.tail
            guard (gap * gap).sum() > 1e-6 else { continue }
            guard let a = view.project(parent.tail), let b = view.project(node.head) else { continue }
            let link = NSBezierPath()
            link.move(to: pt(a))
            link.line(to: pt(b))
            link.setLineDash([4, 3], count: 2, phase: 0)
            stroke(link, NSColor(white: 0.7, alpha: mode.inFront ? 0.55 : 0.25), 0.9)
        }

        let solid = mode.inFront
        // Draw octahedral bones.
        for node in rig.nodes {
            let projected = rig.octahedron(node).map(view.project)
            guard projected.allSatisfy({ $0 != nil }) else { continue }
            let c = projected.map { pt($0!) }
            let isSelected = mode.joints.contains(node.name)
            let isActive = mode.active == node.name
            let isHover = mode.hover == node.name
            let isParent = activeParent == node.name
            let wireColor: NSColor = isActive ? .white : isSelected ? mint : isHover ? gold : isParent ? parentTint : slate
            let alpha: CGFloat = solid || isSelected || isHover || isActive ? 1 : 0.35

            if solid || isSelected || isActive {
                let faces = NSBezierPath()
                for (a, b) in [(1, 2), (2, 3), (3, 4), (4, 1)] {
                    for apex in [0, 5] {
                        faces.move(to: c[apex])
                        faces.line(to: c[a])
                        faces.line(to: c[b])
                        faces.close()
                    }
                }
                let fillColor = isActive ? amber.withAlphaComponent(0.32)
                    : isSelected ? mint.withAlphaComponent(0.26)
                    : isHover ? gold.withAlphaComponent(0.22)
                    : NSColor(white: 0.55, alpha: 0.16)
                fillColor.setFill()
                faces.fill()
            }

            let edges = NSBezierPath()
            for a in 1...4 {
                edges.move(to: c[0])
                edges.line(to: c[a])
                edges.line(to: c[5])
                edges.move(to: c[a])
                edges.line(to: c[a % 4 + 1])
            }
            stroke(edges, wireColor.withAlphaComponent(alpha), isActive ? 1.8 : (isSelected || isHover ? 1.4 : 1.05))
        }

        // Draw crisp joint spheres at heads (and smaller tips on leaf bones).
        for node in rig.nodes {
            let isSelected = mode.joints.contains(node.name)
            let isActive = mode.active == node.name
            let isHover = mode.hover == node.name
            let isParent = activeParent == node.name
            let alpha: CGFloat = solid || isSelected || isHover || isActive ? 1 : 0.4
            let ringColor: NSColor = isActive ? .white : isSelected ? mint : isHover ? gold : isParent ? parentTint : slate
            let fillColor: NSColor = isActive ? amber : isSelected ? mint : isHover ? gold : NSColor(white: 0.25, alpha: 0.9)

            if let head = view.project(node.head) {
                let p = pt(head)
                let r: CGFloat = isActive ? 5.2 : isSelected ? 4.2 : isHover ? 4.0 : 3.2
                let sphere = NSBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                fillColor.withAlphaComponent(alpha).setFill()
                sphere.fill()
                stroke(sphere, ringColor.withAlphaComponent(alpha), isActive ? 1.6 : 1.1)
            }
            if node.isLeaf, let tail = view.project(node.tail) {
                let p = pt(tail)
                let r: CGFloat = isActive ? 3.2 : 2.4
                let tip = NSBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                ringColor.withAlphaComponent(alpha * 0.85).setFill()
                tip.fill()
                stroke(tip, ringColor.withAlphaComponent(alpha), 0.9)
            }
        }

        // Draw local-axis triad (X red, Y green, Z blue) for the active bone to show roll clearly.
        if mode.showAxes, let activeName = mode.active, let activeNode = rig[activeName],
           let origin = view.project(activeNode.head) {
            let depth = max(0.05, Double(dot(V3(activeNode.head - view.camera.position), view.camera.forward)))
            let focal = 0.5 * Double(view.size.y) / Double(tanf(view.camera.fovY * 0.5))
            let armWorld = 46.0 * depth / max(1, focal)
            let axisColors: [NSColor] = [
                NSColor(srgbRed: 1, green: 0.34, blue: 0.32, alpha: 1),
                NSColor(srgbRed: 0.28, green: 0.92, blue: 0.48, alpha: 1),
                NSColor(srgbRed: 0.34, green: 0.62, blue: 1, alpha: 1)
            ]
            let axisNames = ["X", "Y", "Z"]
            for i in 0..<3 {
                let tipWorld = activeNode.head + activeNode.frame[i] * armWorld
                guard let tip = view.project(tipWorld) else { continue }
                let seg = NSBezierPath()
                seg.move(to: pt(origin))
                seg.line(to: pt(tip))
                stroke(seg, axisColors[i], 2.0)
                let tag = NSAttributedString(string: axisNames[i], attributes: [
                    .font: NSFont.systemFont(ofSize: 9.5, weight: .bold),
                    .foregroundColor: axisColors[i]
                ])
                let dir = tip - origin
                let len = max(1, (dir.x * dir.x + dir.y * dir.y).squareRoot())
                let labelPos = pt(tip + (dir / len) * 9)
                let tagSize = tag.size()
                let tagBg = CGRect(x: labelPos.x - tagSize.width * 0.5 - 2.5, y: labelPos.y - tagSize.height * 0.5 - 1,
                                   width: tagSize.width + 5, height: tagSize.height + 2)
                NSColor.black.withAlphaComponent(0.68).setFill()
                NSBezierPath(roundedRect: tagBg, xRadius: 3, yRadius: 3).fill()
                tag.draw(at: CGPoint(x: labelPos.x - tagSize.width * 0.5, y: labelPos.y - tagSize.height * 0.5))
            }
        }

        // Draw axis guide line during an axis-locked move or extrude gesture.
        if let session = mode.session, case .axis(let axisIndex) = session.constraint {
            let dir = session.entityPose.rotation[axisIndex]
            let depth = max(0.25, Double(dot(V3(session.pivot - view.camera.position), view.camera.forward)))
            let span = min(50.0, depth * 0.9)
            let aWorld = session.pivot - dir * span
            let bWorld = session.pivot + dir * span
            if let a = view.project(aWorld), let b = view.project(bWorld) {
                let guide = NSBezierPath()
                guide.move(to: pt(a))
                guide.line(to: pt(b))
                let colors: [NSColor] = [.systemRed, .systemGreen, .systemBlue]
                stroke(guide, colors[axisIndex].withAlphaComponent(0.75), 1.2)
            }
        }

        // Marquee rectangle.
        if case .marquee(let a, let b) = mode.press {
            let rect = CGRect(x: CGFloat(min(a.x, b.x)), y: CGFloat(min(a.y, b.y)),
                              width: CGFloat(abs(b.x - a.x)), height: CGFloat(abs(b.y - a.y)))
            mint.withAlphaComponent(0.1).setFill()
            NSBezierPath(rect: rect).fill()
            let edge = NSBezierPath(rect: rect)
            edge.setLineDash([4, 3], count: 2, phase: 0)
            stroke(edge, mint, 1)
        }

        // Joint name labels.
        func drawPill(_ text: String, at p: CGPoint, color: NSColor) {
            let attributed = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: color
            ])
            let size = attributed.size()
            let bg = CGRect(x: p.x - 5, y: p.y - 2, width: size.width + 10, height: size.height + 4)
            NSColor.black.withAlphaComponent(0.72).setFill()
            NSBezierPath(roundedRect: bg, xRadius: 4, yRadius: 4).fill()
            attributed.draw(at: p)
        }

        if mode.showNames {
            for node in rig.nodes where node.name != mode.active && node.name != mode.hover {
                guard let head = view.project(node.head) else { continue }
                let color: NSColor = mode.joints.contains(node.name) ? mint : slate
                drawPill(PoseLane.short(node.name), at: CGPoint(x: CGFloat(head.x) + 9, y: CGFloat(head.y) - 16), color: color)
            }
        }
        if let active = mode.active, active != mode.hover, let node = rig[active], let head = view.project(node.head),
           mode.showNames || (mode.hover == nil && mode.session == nil) {
            drawPill(PoseLane.short(active), at: CGPoint(x: CGFloat(head.x) + 9, y: CGFloat(head.y) + 8), color: .white)
        }
        if let hover = mode.hover, let node = rig[hover], let head = view.project(node.head) {
            drawPill(PoseLane.short(hover), at: CGPoint(x: CGFloat(head.x) + 9, y: CGFloat(head.y) - 18), color: gold)
        }

        if let session = mode.session {
            badge(session.summary(view: view), .white)
        } else if mode.mirror {
            badge("Edit skeleton  ·  X-Mirror on", amber)
        }
        return true
    }
}
#endif
