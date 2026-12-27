#if os(macOS)
import AppKit
import Meridian

/// Viewport drawing for cameras: gizmos with names, the selected camera's focus
/// plane, the move path preview, and while looking through a camera its mask,
/// safe areas, thirds and lens readout, plus the picture-in-picture.
@MainActor enum CameraOverlay {
    static func draw(_ editor: Editor, size: CGSize) {
        guard !editor.playing else { return }
        let eye = editor.game.camera, source = editor.stagedGame() ?? editor.game
        func project(_ p: D3) -> CGPoint? { CameraGuides.project(p, eye: eye, size: size) }
        let selected = editor.cameraEntity?.id
        for id in editor.game.cameraIDs where id != editor.steeredCamera {
            guard let view = source.cameraView(id), let item = editor.game.entities[id] else { continue }
            let tint: NSColor = id == selected ? .systemOrange : NSColor.white.withAlphaComponent(0.75)
            let corners = CameraGuides.frustum(view, aspect: editor.shots.guides.aspect, distance: CameraGuides.gizmoDistance(item.scale))
            guard let apex = project(view.position) else { continue }
            let points = corners.compactMap(project)
            guard points.count == 4 else { continue }
            let path = NSBezierPath()
            if view.isOrthographic {
                let back = CameraGuides.frustum(view, aspect: editor.shots.guides.aspect, distance: 0).compactMap(project)
                guard back.count == 4 else { continue }
                path.move(to: back[3])
                for p in back { path.line(to: p) }
                for i in points.indices { path.move(to: back[i]); path.line(to: points[i]) }
            } else {
                for corner in points { path.move(to: apex); path.line(to: corner) }
            }
            path.move(to: points[3])
            for corner in points { path.line(to: corner) }
            // The up marker: a small triangle over the top edge.
            let top = CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)
            let lift = CGPoint(x: (points[0].x - points[3].x) * 0.25, y: (points[0].y - points[3].y) * 0.25)
            path.move(to: CGPoint(x: top.x * 0.8 + points[0].x * 0.2, y: top.y * 0.8 + points[0].y * 0.2))
            path.line(to: CGPoint(x: top.x + lift.x, y: top.y + lift.y))
            path.line(to: CGPoint(x: top.x * 0.8 + points[1].x * 0.2, y: top.y * 0.8 + points[1].y * 0.2))
            stroke(path, tint, id == selected ? 1.5 : 1)
            label(id, at: CGPoint(x: apex.x + 6, y: apex.y + 4), tint: tint)
            if id == selected, let focus = view.lens?.focusDistance ?? item.camera?.focusDistance, focus > 0 {
                let plane = CameraGuides.frustum(view, aspect: editor.shots.guides.aspect, distance: Double(focus)).compactMap(project)
                if plane.count == 4 {
                    let outline = NSBezierPath()
                    outline.move(to: plane[3])
                    for corner in plane { outline.line(to: corner) }
                    outline.setLineDash([5, 4], count: 2, phase: 0)
                    stroke(outline, .systemTeal, 1)
                    label(String(format: "focus %.2f m", focus), at: CGPoint(x: plane[0].x + 4, y: plane[0].y + 4), tint: .systemTeal)
                }
            }
        }
        if editor.shots.previewMove, let points = editor.shotCache.path?.points, points.count > 1 {
            let path = NSBezierPath()
            var connected = false
            for point in points {
                guard let p = project(point) else { connected = false; continue }
                if connected { path.line(to: p) } else { path.move(to: p) }
                connected = true
            }
            stroke(path, .systemPink, 1.5)
            for (point, color) in [(points.first!, NSColor.systemGreen), (points.last!, NSColor.systemRed)] {
                if let p = project(point) { stroke(NSBezierPath(ovalIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), color, 1.5) }
            }
        }
        if editor.lookingThrough { drawFrame(editor, size: size) }
        if let pip = editor.shotCache.pip, editor.pictureCamera == pip.camera { drawPicture(pip.image, name: pip.camera, size: size) }
        if let id = editor.shots.pickingFocus { badge("Click what \(id) focuses on  ·  Esc to cancel", size: size) }
    }

    /// Draw the passepartout mask, output gate border, safe areas, and composition guides
    /// inside a flipped top-left-origin `NSGraphicsContext`.
    static func drawCompositionFrame(guides: ShotSession.Guides, frame: CGRect, in size: CGSize) {
        let comp = guides.composition
        let opacity = comp.clampedPassepartoutOpacity
        if guides.mask && opacity > 0 {
            let mask = NSBezierPath(rect: CGRect(origin: .zero, size: size))
            mask.append(NSBezierPath(rect: frame))
            mask.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(opacity).setFill()
            mask.fill()
        }
        stroke(NSBezierPath(rect: frame), NSColor.white.withAlphaComponent(0.6), 1)
        if comp.actionSafe {
            let path = NSBezierPath(rect: CameraGuides.inset(frame, keeping: CameraGuides.actionSafe))
            path.setLineDash([4, 3], count: 2, phase: 0)
            stroke(path, NSColor.white.withAlphaComponent(0.48), 0.85)
        }
        if comp.titleSafe {
            let path = NSBezierPath(rect: CameraGuides.inset(frame, keeping: CameraGuides.titleSafe))
            path.setLineDash([2, 3], count: 2, phase: 0)
            stroke(path, NSColor.white.withAlphaComponent(0.36), 0.8)
        }
        if comp.thirds {
            let path = NSBezierPath()
            for (a, b) in CameraGuides.thirds(frame) { path.move(to: a); path.line(to: b) }
            stroke(path, NSColor.white.withAlphaComponent(0.38), 0.75)
        }
        if comp.goldenRatio {
            let path = NSBezierPath()
            for (a, b) in CameraGuides.goldenRatio(frame) { path.move(to: a); path.line(to: b) }
            stroke(path, NSColor(srgbRed: 1.0, green: 0.78, blue: 0.36, alpha: 0.52), 0.75)
        }
        if comp.diagonal {
            let segments = CameraGuides.diagonals(frame)
            if segments.count >= 2 {
                let main = NSBezierPath()
                for (a, b) in segments.prefix(2) { main.move(to: a); main.line(to: b) }
                stroke(main, NSColor(srgbRed: 0.62, green: 0.82, blue: 1.0, alpha: 0.36), 0.7)
            }
            if segments.count > 2 {
                let recip = NSBezierPath()
                for (a, b) in segments.dropFirst(2) { recip.move(to: a); recip.line(to: b) }
                recip.setLineDash([4, 4], count: 2, phase: 0)
                stroke(recip, NSColor(srgbRed: 0.62, green: 0.82, blue: 1.0, alpha: 0.28), 0.65)
            }
        }
        if comp.portraitCrop {
            let path = NSBezierPath(rect: CameraGuides.portraitCrop(frame))
            path.setLineDash([6, 3], count: 2, phase: 0)
            stroke(path, .systemOrange, 1)
        }
        if comp.centerCross {
            let path = NSBezierPath()
            for (a, b) in CameraGuides.centerCross(frame) { path.move(to: a); path.line(to: b) }
            stroke(path, NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 0.88), 1.1)
        }
    }

    private static func drawFrame(_ editor: Editor, size: CGSize) {
        let guides = editor.shots.guides, frame = editor.outputFrame(in: size)
        drawCompositionFrame(guides: guides, frame: frame, in: size)
        guard guides.focus else { return }
        let source = editor.stagedGame() ?? editor.game
        var parts: [String] = []
        if let edit = editor.previewedEdit, let timeline = editor.openEditTimeline {
            let fps = edit.edit.pictureRate
            parts.append(edit.name)
            if let span = timeline.span(at: editor.shots.editTick) { parts.append(span.clip.label) }
            parts.append(EditExport.record(editor.shots.editTick, rate: fps))
        } else if let id = editor.steeredCamera, let rig = source.presentedEntity(id)?.camera {
            parts.append(id + (editor.shots.lockToView ? "  ·  locked" : ""))
            if let target = rig.focusTarget { parts.append("on \(target)") }
        } else {
            parts.append("Sequence camera" + (editor.shots.lockToView ? "  ·  locked" : ""))
        }
        let eye = editor.shots.camera.flatMap { source.cameraView($0) } ?? source.viewCamera
        let optics = eye.metadata(aspect: guides.aspect)
        if let span = optics.orthographicHeight {
            parts.append(String(format: "parallel · %.3g m", span))
        } else if let focal = optics.focalLengthMM, let gate = optics.sensorHeightMM {
            parts.append(String(format: "%.1f mm · %.1f mm gate", focal, gate))
            if let stop = optics.fStop { parts.append(String(format: "f/%.1f", stop)) }
            if let focus = optics.focusDistance { parts.append(String(format: "focus %.2f m", focus)) }
        }
        parts.append(String(format: "roll %+.1f°", optics.roll * 180 / .pi))
        label(parts.joined(separator: "   "), at: CGPoint(x: frame.minX + 6, y: frame.maxY + 6), tint: .white)
    }

    private static func drawPicture(_ image: CGImage, name: String, size: CGSize) {
        let width = min(288.0, size.width * 0.3), height = width * Double(image.height) / Double(max(1, image.width))
        let rect = CGRect(x: size.width - width - 14, y: size.height - height - 14, width: width, height: height)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        // The view is flipped; CGImage draws bottom up.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        context.restoreGState()
        stroke(NSBezierPath(rect: rect), .systemOrange, 1)
        label(name, at: CGPoint(x: rect.minX + 4, y: rect.minY - 16), tint: .systemOrange)
    }

    private static func stroke(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat) {
        path.lineWidth = width + 2
        NSColor.black.withAlphaComponent(0.45).setStroke()
        path.stroke()
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }

    private static func label(_ text: String, at point: CGPoint, tint: NSColor) {
        let shadow = NSShadow()
        shadow.shadowColor = .black
        shadow.shadowBlurRadius = 2
        NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium), .foregroundColor: tint, .shadow: shadow,
        ]).draw(at: point)
    }

    private static func badge(_ message: String, size: CGSize) {
        let text = NSAttributedString(string: message, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white,
        ])
        let box = CGRect(x: 14, y: size.height - text.size().height - 26, width: text.size().width + 20, height: text.size().height + 12)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        text.draw(at: CGPoint(x: box.minX + 10, y: box.minY + 6))
    }
}
#endif
