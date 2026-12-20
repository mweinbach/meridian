#if os(macOS)
import AppKit
import Meridian

/// Reference pictures read once per path.
@MainActor private var referencePictures: [String: CGImage?] = [:]

/// Draw a stroked path with a dark halo so guides read cleanly on dark and bright clay.
@MainActor func sculptStrokePath(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat, dashed: Bool = false) {
    if dashed { path.setLineDash([5, 4], count: 2, phase: 0) }
    path.lineWidth = width + 1.6
    NSColor.black.withAlphaComponent(0.45).setStroke()
    path.stroke()
    path.lineWidth = width
    color.setStroke()
    path.stroke()
}

/// Draw crisp shadowed text in the flipped guide layer.
@MainActor func sculptDrawLabel(_ text: String, at p: CGPoint, color: NSColor = .white, size: CGFloat = 11) {
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.8)
    shadow.shadowBlurRadius = 2
    NSAttributedString(string: text, attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold), .foregroundColor: color, .shadow: shadow,
    ]).draw(at: p)
}

/// Size of the pill badge drawn by `sculptDrawBadge`.
@MainActor func sculptBadgeSize(_ text: String, size: CGFloat = 10.5) -> CGSize {
    let attributed = NSAttributedString(string: text, attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
    ])
    let textSize = attributed.size()
    return CGSize(width: ceil(textSize.width) + 8, height: ceil(textSize.height) + 4)
}

/// Draw a dark translucent pill badge behind text for readable viewport callouts.
@MainActor func sculptDrawBadge(_ text: String, at p: CGPoint, color: NSColor = .white,
                                background: NSColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.86),
                                size: CGFloat = 10.5) {
    let attributed = NSAttributedString(string: text, attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold), .foregroundColor: color,
    ])
    let textSize = attributed.size()
    let rect = CGRect(x: p.x - 4, y: p.y - 2, width: ceil(textSize.width) + 8, height: ceil(textSize.height) + 4)
    let pill = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
    background.setFill()
    pill.fill()
    NSColor.white.withAlphaComponent(0.14).setStroke()
    pill.lineWidth = 0.8
    pill.stroke()
    attributed.draw(at: p)
}

/// Draw the 3-axis move, turn ring and uniform scale gizmo.
@MainActor func sculptDrawGizmo(_ handles: (center: V2, axes: [V2])) {
    func point(_ p: V2) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
    let c = point(handles.center)
    for (i, axis) in handles.axes.enumerated() where axis != .zero {
        let shaft = NSBezierPath()
        shaft.move(to: point(handles.center + axis * 14))
        shaft.line(to: point(handles.center + axis * 78))
        sculptStrokePath(shaft, NSColor(Ink.axes[i]), 2)
        let tip = handles.center + axis * 78, r: CGFloat = 4
        sculptStrokePath(NSBezierPath(ovalIn: CGRect(x: CGFloat(tip.x) - r, y: CGFloat(tip.y) - r, width: 2 * r, height: 2 * r)),
                         NSColor(Ink.axes[i]), 2)
    }
    sculptStrokePath(NSBezierPath(ovalIn: CGRect(x: c.x - 96, y: c.y - 96, width: 192, height: 192)), .white, 1.2)
    sculptStrokePath(NSBezierPath(rect: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)), .white, 1.4)
}

extension Editor {
    /// Put the live sculpt, the brush rings and the symmetry planes on the
    /// game about to be drawn. Edits made outside the viewport, such as an
    /// agent's, show here on the next frame.
    func showSculptMode(in shown: Game) {
        syncSculptBench()
        guard let mode = sculptMode, let bench = sculptBench else { return }
        if bench.partLives.isEmpty {
            shown.present([0: bench.live.mesh], for: mode.entity)
        } else {
            shown.present(bench.partLives.mapValues(\.mesh), for: mode.entity)
        }
        var display = shown.modelingDisplay(for: mode.entity) ?? ModelingDisplay()
        display.view = playing ? ModelingView() : modelingView
        display.rings = []
        display.planes = []
        if !playing {
            if mode.tool.brush != nil, bench.gesture == nil, let hover = bench.hover {
                display.addRing(at: hover.point, normal: hover.normal, radius: mode.radius, symmetry: mode.symmetry, objectSpace: true)
            }
            display.addPlanes(of: mode.symmetry)
        }
        shown.display(display.view.isScene && display.rings.isEmpty && display.planes.isEmpty ? nil : display, for: mode.entity)
    }

    /// Draw sculpt mode's marks into the viewport's guide layer, whose y runs
    /// downward. Returns false when the mode is off.
    func drawSculptMode(view: ViewRays, in bounds: CGRect) -> Bool {
        guard let mode = sculptMode, let bench = sculptBench, let context = NSGraphicsContext.current?.cgContext else { return false }
        func point(_ p: V2) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
        func stroke(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat, dashed: Bool = false) {
            sculptStrokePath(path, color, width, dashed: dashed)
        }
        drawReferences(mode, view: view, context: context)
        drawSculptComparison(mode, view: view, context: context)
        let erase = NSColor(srgbRed: 1, green: 0.45, blue: 0.4, alpha: 1), tint = NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 1)
        switch bench.gesture {
        case .box(let start, let end, let erasing):
            let low = pointwiseMin(start, end), high = pointwiseMax(start, end)
            stroke(NSBezierPath(rect: CGRect(x: CGFloat(low.x), y: CGFloat(low.y), width: CGFloat(high.x - low.x), height: CGFloat(high.y - low.y))),
                   erasing ? erase : .white, 1.2, dashed: true)
        case .lasso(let points, let erasing):
            let path = NSBezierPath()
            if let first = points.first {
                path.move(to: point(first))
                for p in points.dropFirst() { path.line(to: point(p)) }
                path.close()
            }
            stroke(path, erasing ? erase : .white, 1.2, dashed: true)
        case .gradientMask(let start, let end, _, let erasing):
            let color = erasing ? erase : .white
            let line = NSBezierPath()
            line.move(to: point(start))
            line.line(to: point(end))
            let delta = end - start, len = screenLength(delta)
            if len >= 2 {
                let perp = V2(-delta.y, delta.x) * (6 / len)
                line.move(to: point(start - perp))
                line.line(to: point(start + perp))
                line.move(to: point(end - perp))
                line.line(to: point(end + perp))
            }
            stroke(line, color, 1.5, dashed: false)
            let r: CGFloat = 3.5
            let sPt = point(start), ePt = point(end)
            stroke(NSBezierPath(ovalIn: CGRect(x: sPt.x - r, y: sPt.y - r, width: 2 * r, height: 2 * r)), color, 1.5)
            let endDot = NSBezierPath(ovalIn: CGRect(x: ePt.x - r, y: ePt.y - r, width: 2 * r, height: 2 * r))
            color.setFill()
            endDot.fill()
            stroke(endDot, color, 1.2)
            sculptDrawLabel("0", at: CGPoint(x: sPt.x + 6, y: sPt.y - 14), color: color, size: 10)
            sculptDrawLabel(erasing ? "-" : "1", at: CGPoint(x: ePt.x + 6, y: ePt.y - 14), color: color, size: 10)
        case .trimBox(let start, let end, let keep):
            let low = pointwiseMin(start, end), high = pointwiseMax(start, end)
            let trimColor = keep ? tint : NSColor(srgbRed: 1, green: 0.72, blue: 0.28, alpha: 1)
            stroke(NSBezierPath(rect: CGRect(x: CGFloat(low.x), y: CGFloat(low.y), width: CGFloat(high.x - low.x), height: CGFloat(high.y - low.y))),
                   trimColor, 1.4, dashed: true)
        case .trimLasso(let points, let keep):
            let path = NSBezierPath()
            if let first = points.first {
                path.move(to: point(first))
                for p in points.dropFirst() { path.line(to: point(p)) }
                path.close()
            }
            let trimColor = keep ? tint : NSColor(srgbRed: 1, green: 0.72, blue: 0.28, alpha: 1)
            stroke(path, trimColor, 1.4, dashed: true)
        case .adjust(let strength, let from, _):
            let value = strength ? mode.current.strength : mode.radius
            if !strength, let hover = bench.hover {
                let n = normalized(hover.normal)
                let ref = abs(n.y) < 0.9 ? V3(0, 1, 0) : V3(0, 0, -1)
                let up = normalized(ref - n * dot(ref, n)), right = cross(up, n)
                let steps = 64, path = NSBezierPath()
                var started = false
                for i in 0...steps {
                    let a = Float(i) * (2 * .pi / Float(steps))
                    let pObj = hover.point + (right * cosf(a) + up * sinf(a)) * mode.radius
                    guard let projected = view.project(sculptWorldPoint(pObj)) else { started = false; continue }
                    if !started { path.move(to: point(projected)); started = true } else { path.line(to: point(projected)) }
                }
                if started { path.close() }
                if !path.isEmpty {
                    stroke(path, tint, 1.4, dashed: false)
                } else {
                    let r = CGFloat(sculptPixels(mode.radius, at: hover.point, view: view))
                    stroke(NSBezierPath(ovalIn: CGRect(x: CGFloat(from.x) - r, y: CGFloat(from.y) - r, width: 2 * r, height: 2 * r)), tint, 1.4, dashed: false)
                }
            }
            sculptDrawLabel(strength ? "Strength \(SculptFormat.number(Double(value)))" : "Radius \(SculptFormat.length(value))",
                            at: CGPoint(x: CGFloat(from.x) + 12, y: CGFloat(from.y) - 22), color: tint)
        default: break
        }
        if let handles = sculptHandles(view: view) { sculptDrawGizmo(handles) }
        drawSculptFormGhost(mode, view: view)
        drawSculptLandmarks(mode, view: view)
        drawSculptMeasure(mode, view: view)
        if let draft = bench.stroke, let cursor = bench.cursor {
            if draft.method == .stabilized {
                let path = NSBezierPath()
                path.move(to: point(draft.tip))
                path.line(to: point(cursor))
                stroke(path, NSColor.white.withAlphaComponent(0.7), 1, dashed: true)
            } else if draft.method == .line || draft.method == .anchored {
                let path = NSBezierPath()
                path.move(to: point(draft.start))
                path.line(to: point(cursor))
                stroke(path, NSColor.white.withAlphaComponent(0.7), 1, dashed: true)
            }
        }
        if mode.remesh.plan != nil, let hover = bench.hover { drawCells(mode, at: hover.point, view: view, stroke: stroke) }
        if (mode.detail.enabled || mode.tool == .brush(.simplify)), bench.gesture == nil, !playing, let hover = bench.hover {
            drawDetailPreview(mode, at: hover.point, view: view, stroke: stroke)
        }
        // The tool in hand beside the pointer.
        if let cursor = bench.cursor, bench.gesture == nil, !playing {
            let entry = SculptToolEntry.entry(mode.tool)
            let at = CGPoint(x: CGFloat(cursor.x) + 14, y: CGFloat(cursor.y) + 10)
            if let symbol = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: entry.title)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold).applying(.init(paletteColors: [.white]))) {
                symbol.draw(in: CGRect(origin: at, size: symbol.size), from: .zero, operation: .sourceOver, fraction: 0.95,
                            respectFlipped: true, hints: nil)
            }
            sculptDrawLabel(entry.title, at: CGPoint(x: at.x + 18, y: at.y - 1))
        }
        return true
    }

    /// A few voxels of the remesh's size, laid out in object space at the surface point under the pointer.
    private func drawCells(_ mode: SculptMode, at point: V3, view: ViewRays, stroke: (NSBezierPath, NSColor, CGFloat, Bool) -> Void) {
        let size = mode.remesh.size ?? proposedVoxelSize
        let n = sculptObjectNormal(-D3(view.camera.forward))
        let ref = sculptObjectDirection(D3(view.camera.right))
        let across = ref - n * dot(ref, n)
        let right = dot(across, across) > 1e-8 ? normalized(across) : normalized(cross(abs(n.y) < 0.9 ? V3(0, 1, 0) : V3(0, 0, -1), n))
        let up = cross(n, right)
        let path = NSBezierPath(), cells = 4
        for i in 0...cells {
            let t = Float(i) - Float(cells) / 2
            let pairs = [(point + right * (t * size) - up * (2 * size), point + right * (t * size) + up * (2 * size)),
                         (point + up * (t * size) - right * (2 * size), point + up * (t * size) + right * (2 * size))]
            for (a, b) in pairs {
                guard let p = view.project(sculptWorldPoint(a)), let q = view.project(sculptWorldPoint(b)) else { continue }
                path.move(to: CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)))
                path.line(to: CGPoint(x: CGFloat(q.x), y: CGFloat(q.y)))
            }
        }
        stroke(path, NSColor(srgbRed: 1, green: 0.74, blue: 0.36, alpha: 1), 1, false)
    }

    /// A small equilateral-triangle patch of the dynamic topology detail size in object space at the cursor.
    private func drawDetailPreview(_ mode: SculptMode, at point: V3, view: ViewRays, stroke: (NSBezierPath, NSColor, CGFloat, Bool) -> Void) {
        let ppm = sculptPixels(1, at: point, view: view)
        let size = mode.detail.meters(radius: mode.radius, pixelsPerMeter: ppm)
        let h = size * 0.8660254
        let n = sculptObjectNormal(-D3(view.camera.forward))
        let ref = sculptObjectDirection(D3(view.camera.right))
        let across = ref - n * dot(ref, n)
        let right = dot(across, across) > 1e-8 ? normalized(across) : normalized(cross(abs(n.y) < 0.9 ? V3(0, 1, 0) : V3(0, 0, -1), n))
        let up = cross(n, right)
        let path = NSBezierPath()
        func proj(_ x: Float, _ y: Float) -> CGPoint? {
            view.project(sculptWorldPoint(point + right * x + up * y)).map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
        }
        // Two-row hexagonal cluster of equilateral triangles centered at the cursor.
        let rings: [[(Float, Float)]] = [
            [(-size, 0), (-size * 0.5, h), (0, 0)],
            [(-size * 0.5, h), (size * 0.5, h), (0, 0)],
            [(size * 0.5, h), (size, 0), (0, 0)],
            [(size, 0), (size * 0.5, -h), (0, 0)],
            [(size * 0.5, -h), (-size * 0.5, -h), (0, 0)],
            [(-size * 0.5, -h), (-size, 0), (0, 0)],
        ]
        for tri in rings {
            guard let a = proj(tri[0].0, tri[0].1), let b = proj(tri[1].0, tri[1].1), let c = proj(tri[2].0, tri[2].1) else { continue }
            path.move(to: a); path.line(to: b); path.line(to: c); path.close()
        }
        stroke(path, NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 0.9), 0.9, false)
    }

    /// Reference pictures standing behind the object, each shown while the eye looks along its side.
    private func drawReferences(_ mode: SculptMode, view: ViewRays, context: CGContext) {
        guard !mode.references.isEmpty, let bench = sculptBench else { return }
        let box = bench.shown.bounds, center = (box.low + box.high) * 0.5, extent = box.high - box.low
        let toward = -sculptObjectDirection(D3(view.camera.forward))
        for reference in mode.references {
            if bench.comparison?.side == reference.side { continue }
            guard dot(toward, reference.side.normal) > 0.866, let image = referencePicture(reference.path) else { continue }
            let axes = reference.side.axes
            let height = abs(dot(extent, axes.up)) * reference.scale
            let width = height * Float(image.width) / Float(max(1, image.height))
            let back = center - reference.side.normal * abs(dot(extent, reference.side.normal)) * 0.5
            func corner(_ x: Float, _ y: Float) -> V2? { view.project(sculptWorldPoint(back + axes.right * (x * width) + axes.up * (y * height))) }
            guard let origin = corner(-0.5, -0.5), let across = corner(0.5, -0.5), let upward = corner(-0.5, 0.5) else { continue }
            let x = across - origin, y = upward - origin
            context.saveGState()
            context.concatenate(CGAffineTransform(a: CGFloat(x.x), b: CGFloat(x.y), c: CGFloat(y.x), d: CGFloat(y.y),
                                                  tx: CGFloat(origin.x), ty: CGFloat(origin.y)))
            context.setAlpha(CGFloat(reference.opacity))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            context.restoreGState()
        }
    }

    /// The picture at a reference's path, relative to the project unless absolute.
    func referencePicture(_ path: String) -> CGImage? {
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
        if let kept = referencePictures[url.path] { return kept }
        let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        referencePictures[url.path] = image
        return image
    }
}
#endif
