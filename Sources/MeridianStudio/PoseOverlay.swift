#if os(macOS)
import AppKit
import Meridian

/// Pose mode over the viewport: octahedral bones with joint points, selection
/// and hover, the hovered bone's name, the gizmo, the marquee, onion ghosts
/// and the session readout. With In Front off the skeleton is a faint
/// outline so the skinned mesh reads through it.
extension Editor {
    func drawPose(view: ViewRays, badge: (String, NSColor) -> Void) {
        guard let mode = posed, let rig = presentedRig() else { return }
        let mint = NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 1)
        let gold = NSColor(srgbRed: 1, green: 0.74, blue: 0.36, alpha: 1)
        func point(_ p: V2) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
        func stroke(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat) {
            path.lineWidth = width + 1.6
            NSColor.black.withAlphaComponent(0.42 * color.alphaComponent).setStroke()
            path.stroke()
            path.lineWidth = width
            color.setStroke()
            path.stroke()
        }
        if mode.onion && !motionPath.showOnionSkin { for (ghost, tint) in onionRigs(mode) { drawSticks(ghost, tint, view: view) } }
        let solid = mode.inFront
        for bone in rig.bones {
            if rig.groups?.group(containing: bone.name)?.visible == false { continue }
            let corners = rig.octahedron(bone).map(view.project)
            guard corners.allSatisfy({ $0 != nil }) else { continue }
            let c = corners.map { point($0!) }
            let selected = mode.bones.contains(bone.name), active = mode.active == bone.name, hover = mode.hover == bone.name
            let base: NSColor = active ? .white : selected ? mint : hover ? gold : NSColor(white: 0.82, alpha: 1)
            let alpha: CGFloat = solid || selected || hover ? 1 : 0.35
            let faces = NSBezierPath()
            for (a, b) in [(1, 2), (2, 3), (3, 4), (4, 1)] {
                for apex in [0, 5] {
                    faces.move(to: c[apex]); faces.line(to: c[a]); faces.line(to: c[b]); faces.close()
                }
            }
            if solid || selected {
                (selected ? mint : NSColor(white: 0.55, alpha: 1)).withAlphaComponent(selected ? 0.28 : 0.16).setFill()
                faces.fill()
            }
            let edges = NSBezierPath()
            for a in 1...4 {
                edges.move(to: c[0]); edges.line(to: c[a]); edges.line(to: c[5])
                edges.move(to: c[a]); edges.line(to: c[a % 4 + 1])
            }
            stroke(edges, base.withAlphaComponent(alpha), active || hover ? 1.4 : 1)
            if solid || selected {
                let r: CGFloat = active ? 3.2 : 2.4
                let dot = NSBezierPath(ovalIn: CGRect(x: c[0].x - r, y: c[0].y - r, width: r * 2, height: r * 2))
                base.withAlphaComponent(alpha).setFill()
                dot.fill()
            }
        }
        for handle in characterHandles {
            guard let screen = view.project(handle.world) else { continue }
            let p = point(screen), radius: CGFloat = handle.pole ? 5 : 8
            let box = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
            let mark = handle.pole ? NSBezierPath(rect: box) : NSBezierPath(ovalIn: box)
            let tint = handle.pole ? gold : mint
            stroke(mark, tint, 2)
            if handle.pole, let joint = rig[handle.joint], let other = view.project(joint.head) {
                let guide = NSBezierPath()
                guide.move(to: p)
                guide.line(to: point(other))
                guide.setLineDash([3, 3], count: 2, phase: 0)
                stroke(guide, tint, 1)
            }
        }
        if case .marquee(let a, let b) = mode.press {
            let rect = CGRect(x: CGFloat(min(a.x, b.x)), y: CGFloat(min(a.y, b.y)), width: CGFloat(abs(b.x - a.x)), height: CGFloat(abs(b.y - a.y)))
            mint.withAlphaComponent(0.1).setFill()
            NSBezierPath(rect: rect).fill()
            let edge = NSBezierPath(rect: rect)
            edge.setLineDash([4, 3], count: 2, phase: 0)
            stroke(edge, mint, 1)
        }
        if let session = mode.session {
            if session.chain != nil, let goal = session.goal ?? Optional(session.target(view: view)), let p = view.project(goal) {
                let cross = NSBezierPath()
                cross.move(to: point(p + V2(-8, 0))); cross.line(to: point(p + V2(8, 0)))
                cross.move(to: point(p + V2(0, -8))); cross.line(to: point(p + V2(0, 8)))
                stroke(cross, gold, 1.5)
            }
            badge(session.summary(view: view), .white)
        } else if tool != .select, let active = mode.active, let bone = rig[active] {
            drawGizmo(bone, mode: mode, view: view, stroke: stroke)
        }
        // Names go over the gizmo so its rings never cover them.
        if let name = mode.hover, let bone = rig[name], let p = view.project(bone.head) {
            label(PoseLane.short(name), at: point(p) + CGPoint(x: 9, y: -18), color: gold)
        } else if let name = mode.active, let bone = rig[name], let p = view.project(bone.head), mode.session == nil {
            label(PoseLane.short(name), at: point(p) + CGPoint(x: 9, y: -18), color: .white)
        }
    }

    private func label(_ text: String, at p: CGPoint, color: NSColor) {
        let string = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: color
        ])
        let size = string.size()
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: CGRect(x: p.x - 5, y: p.y - 2, width: size.width + 10, height: size.height + 4), xRadius: 4, yRadius: 4).fill()
        string.draw(at: p)
    }

    private func drawGizmo(_ bone: BoneRig.Bone, mode: PoseMode, view: ViewRays, stroke: (NSBezierPath, NSColor, CGFloat) -> Void) {
        guard let center = view.project(bone.head) else { return }
        let frame = BoneMath.frame(bone.info, space: mode.space, model: poseModelFrame)
        let colors = [NSColor.systemRed, .systemGreen, .systemBlue]
        for i in 0..<3 {
            let path = NSBezierPath()
            if gizmoKind == .rotate {
                let ring = BoneGizmo.ring(i, frame: frame, pivot: bone.head, view: view)
                guard let first = ring.first else { continue }
                path.move(to: CGPoint(x: CGFloat(first.x), y: CGFloat(first.y)))
                for p in ring.dropFirst() { path.line(to: CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))) }
            } else {
                let dir = BoneGizmo.direction(i, frame: frame, view: view)
                guard dir.x * dir.x + dir.y * dir.y > 0.02 else { continue }
                let start = center + dir * 10, end = center + dir * BoneGizmo.arrow
                path.move(to: CGPoint(x: CGFloat(start.x), y: CGFloat(start.y)))
                path.line(to: CGPoint(x: CGFloat(end.x), y: CGFloat(end.y)))
                if gizmoKind == .scale {
                    path.appendRect(CGRect(x: CGFloat(end.x) - 3, y: CGFloat(end.y) - 3, width: 6, height: 6))
                } else {
                    let n = dir / max(0.001, (dir.x * dir.x + dir.y * dir.y).squareRoot()), wing = V2(n.y, -n.x) * 5
                    for side in [wing, -wing] {
                        path.move(to: CGPoint(x: CGFloat(end.x - n.x * 10 + side.x), y: CGFloat(end.y - n.y * 10 + side.y)))
                        path.line(to: CGPoint(x: CGFloat(end.x), y: CGFloat(end.y)))
                    }
                }
            }
            stroke(path, colors[i].withAlphaComponent(0.9), 1.8)
        }
    }

    private func drawSticks(_ rig: BoneRig, _ tint: NSColor, view: ViewRays) {
        let path = NSBezierPath()
        for bone in rig.bones where rig.groups?.group(containing: bone.name)?.visible != false {
            guard let a = view.project(bone.head), let b = view.project(bone.tail) else { continue }
            path.move(to: CGPoint(x: CGFloat(a.x), y: CGFloat(a.y)))
            path.line(to: CGPoint(x: CGFloat(b.x), y: CGFloat(b.y)))
        }
        path.lineWidth = 2
        tint.withAlphaComponent(0.45).setStroke()
        path.stroke()
    }

    /// The pose at the keys either side of the playhead: before in gold, after in teal.
    func onionRigs(_ mode: PoseMode) -> [(BoneRig, NSColor)] {
        let ticks = poseKeyTicks(mode), now = poseTick
        var result = [(BoneRig, NSColor)]()
        for (tick, tint) in [(ticks.last { $0 < now - 1e-9 }, NSColor.systemOrange), (ticks.first { $0 > now + 1e-9 }, NSColor.systemTeal)] {
            guard let tick, let rig = rigAt(tick, mode) else { continue }
            result.append((rig, tint))
        }
        return result
    }

    /// Key ticks of the selected bones (or every bone) in the target.
    func poseKeyTicks(_ mode: PoseMode) -> [Double] {
        let joints: [(String, [[Curve]?])]
        switch mode.target {
        case .clip(let name): joints = (game.poseClips[name]?.joints ?? []).map { ($0.joint, [$0.rotation, $0.translation, $0.scale]) }
        default:
            let stack = poseStack(mode.target, of: mode.entity)
            let baked = (stack?.bakes ?? []).filter { $0.muted != true }.flatMap(\.joints)
            let tracks = (stack?.joints ?? []) + baked
            joints = tracks.map { ($0.joint, [$0.rotation, $0.translation, $0.scale]) }
        }
        let chosen = joints.filter { mode.bones.isEmpty || mode.bones.contains($0.0) }
        let curveTicks: [Double] = chosen.flatMap { item in
            item.1.compactMap { $0?.first }.flatMap { $0.keys.map(\.tick) }
        }
        let controls = poseStack(mode.target, of: mode.entity)?.controlRig?.groups ?? []
        let ticks = controls.filter { mode.bones.isEmpty || !mode.bones.isDisjoint(with: $0.joints) }
            .flatMap { $0.keys.map { Double($0.tick) } }
        return Set(curveTicks + ticks).sorted()
    }

    private func rigAt(_ tick: Double, _ mode: PoseMode) -> BoneRig? {
        let joints: [JointInfo]?
        switch mode.target {
        case .clip:
            guard let preview = posePreview?.game else { return nil }
            joints = try? preview.joints(of: mode.entity, tick: preview.tick + Int(tick.rounded()) - mode.clipTick)
        case .sequence: joints = try? game.joints(of: mode.entity, sequence: sequenceName, tick: Int(tick.rounded()))
        case .entity: joints = try? game.joints(of: mode.entity, tick: Int(tick.rounded()))
        }
        guard let joints else { return nil }
        var rig = BoneRig(joints)
        rig.groups = activeControls
        return rig
    }
}

private func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
#endif
