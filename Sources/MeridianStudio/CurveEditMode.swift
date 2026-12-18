#if os(macOS)
import AppKit
import Meridian
import simd

/// Curve edit mode on a curve, text or loft shape: its splines drawn in the
/// viewport with their points and handles. Every change goes through
/// `Game.editCurve`, the same function the agent's `curveEdit` calls, and
/// each click or drag is one undo step. Never part of the saved scene.
struct CurveEditing: Equatable {
    enum Tool: String, CaseIterable {
        /// Pick and drag points and handles.
        case move
        /// Click on the curve to insert a point, elsewhere to add one at the end.
        case add
        /// Drag a point sideways to change its radius, or its tilt.
        case radius, tilt

        var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    enum Grab: Equatable {
        case point(start: V3)
        case handle(SplineEdit.Side, start: V3)
        case value(start: Float)
    }

    let entity: String
    let key: String
    var target: SplineTarget
    var tool = Tool.move
    var spline = 0
    var point: Int?
    /// What the pointer holds during a drag, and where the drag began in view points.
    var grab: Grab?
    var from: V2 = .zero
}

extension Editor {
    /// The mode while its object still draws a curve-made shape.
    var curveEditing: CurveEditing? {
        guard let mode = curveEdit, !playing, meshEdit == nil, entity?.id == mode.entity, game.entities[mode.entity]?.mesh == mode.key,
              let recipe = game.shapes[mode.key], ShapeRecipe.generatedKinds.contains(recipe.kind) else { return nil }
        return mode
    }

    /// Whether the selected object can enter curve edit mode.
    var canEditCurves: Bool {
        guard let item = entity, let recipe = game.shapes[item.mesh] else { return false }
        return ShapeRecipe.generatedKinds.contains(recipe.kind)
    }

    func enterCurveEdit() {
        guard !playing, let item = entity, let recipe = game.shapes[item.mesh],
              let target = SplineTarget.default(for: recipe.kind) else { return }
        focusViewport()
        finishGesture()
        leaveMeshEdit()
        if weightPaint != nil { leaveWeightPaint() }
        if poseMode != nil { exitPoseMode() }
        curveEdit = CurveEditing(entity: item.id, key: item.mesh, target: target)
    }

    func leaveCurveEdit() {
        finishGesture()
        curveEdit = nil
    }

    func toggleCurveEdit() { if curveEditing == nil { enterCurveEdit() } else { leaveCurveEdit() } }

    /// The splines the mode edits, in the shape's own coordinates.
    var editedSplines: [Spline] {
        guard let mode = curveEditing, let recipe = game.shapes[mode.key] else { return [] }
        return (try? mode.target.splines(in: recipe)) ?? []
    }

    /// Apply one edit as one undo step; the mode keeps a valid point selected.
    func applyCurveEdit(_ edit: SplineEdit, label: String) {
        guard let mode = curveEditing else { return }
        self.edit(label) { try $0.editCurve(mode.key, edit, target: mode.target) }
        clampCurveSelection()
    }

    func clampCurveSelection() {
        guard var mode = curveEdit else { return }
        let splines = editedSplines
        if splines.isEmpty { mode.spline = 0; mode.point = nil }
        else {
            mode.spline = min(mode.spline, splines.count - 1)
            if let p = mode.point { mode.point = min(p, splines[mode.spline].points.count - 1) }
        }
        curveEdit = mode
    }

    /// An edit aimed at the selected point.
    func selectedCurveEdit(_ action: SplineEdit.Action) -> SplineEdit? {
        guard let mode = curveEditing, let point = mode.point else { return nil }
        return SplineEdit(action, spline: mode.spline, point: point)
    }

    /// Keys in the mode: Delete removes the selected point, C closes or opens its spline,
    /// V steps its handle kind, Escape leaves. Other keys pass through.
    func curveKey(code: UInt16, text: String) -> Bool {
        guard let mode = curveEditing, mode.grab == nil else { return false }
        switch (code, text.lowercased()) {
        case (53, _): leaveCurveEdit()
        case (51, _), (117, _):
            guard let edit = selectedCurveEdit(.remove) else { return true }
            applyCurveEdit(edit, label: "Delete curve point")
        case (_, "c"):
            guard let spline = editedSplines[safe: mode.spline] else { return true }
            applyCurveEdit(SplineEdit(spline.isClosed ? .open : .close, spline: mode.spline), label: spline.isClosed ? "Open spline" : "Close spline")
        case (_, "v"):
            guard var edit = selectedCurveEdit(.handle), let spline = editedSplines[safe: mode.spline], spline.type == .bezier,
                  let point = mode.point else { return true }
            let kinds = SplineHandle.allCases, now = spline.points[point].kind
            edit.kind = kinds[(kinds.firstIndex(of: now)! + 1) % kinds.count]
            applyCurveEdit(edit, label: "Set handle kind")
        default: return false
        }
        return true
    }

    // MARK: Viewport

    private var curvePose: Pose? { curveEditing.flatMap { Pose.world($0.entity, in: game.entities) } }

    private func world(_ local: V3, _ pose: Pose) -> D3 { pose.position + pose.rotation(D3(local) * pose.scale) }

    private func local(_ world: D3, _ pose: Pose) -> V3 { V3(pose.rotation.transposed(world - pose.position) / pose.scale) }

    /// Where the pixel's ray meets the plane through `local` facing the camera, in the shape's coordinates.
    private func dragPoint(_ p: V2, through local: V3, view: ViewRays, pose: Pose) -> V3? {
        let anchor = world(local, pose), normal = D3(view.camera.forward), d = view.ray(p)
        let denominator = (d * normal).sum()
        guard abs(denominator) > 1e-6 else { return nil }
        let t = ((anchor - view.camera.position) * normal).sum() / denominator
        guard t > 0 else { return nil }
        return self.local(view.camera.position + d * t, pose)
    }

    /// The nearest drawn point within a few pixels, with its spline.
    private func pickPoint(_ p: V2, view: ViewRays, pose: Pose) -> (spline: Int, point: Int)? {
        var best: (Int, Int, Float)?
        for (s, spline) in editedSplines.enumerated() {
            for (i, point) in spline.points.enumerated() {
                guard let q = view.project(world(point.position, pose)) else { continue }
                let d = simd_length(q - p)
                if d < 9, d < best?.2 ?? .infinity { best = (s, i, d) }
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    private func handleTips(_ spline: Spline, _ i: Int) -> [(SplineEdit.Side, V3)] {
        guard spline.type == .bezier else { return [] }
        let h = spline.handles(at: i), p = spline.points[i].position
        return [(.in, p + h.in), (.out, p + h.out)]
    }

    func curvePointerDown(_ p: V2, view: ViewRays, shift: Bool, option: Bool) -> Bool {
        guard var mode = curveEditing, !option, let pose = curvePose else { return false }
        let splines = editedSplines
        mode.from = p
        // A handle of the selected point first, then any point.
        if mode.tool == .move, let i = mode.point, splines.indices.contains(mode.spline), splines[mode.spline].points.indices.contains(i) {
            for (side, tip) in handleTips(splines[mode.spline], i) {
                if let q = view.project(world(tip, pose)), simd_length(q - p) < 8 {
                    mode.grab = .handle(side, start: tip)
                    curveEdit = mode
                    beginGesture()
                    return true
                }
            }
        }
        if let hit = pickPoint(p, view: view, pose: pose) {
            mode.spline = hit.spline
            mode.point = hit.point
            let point = splines[hit.spline].points[hit.point]
            switch mode.tool {
            case .move, .add: mode.grab = .point(start: point.position)
            case .radius: mode.grab = .value(start: point.radius ?? 1)
            case .tilt: mode.grab = .value(start: point.tilt ?? 0)
            }
            curveEdit = mode
            beginGesture()
            return true
        }
        guard mode.tool == .add else {
            mode.point = nil
            curveEdit = mode
            return true
        }
        // Add: on the curve, insert there; elsewhere, extend the selected spline from its nearer end.
        if !splines.isEmpty, let s = splines.indices.min(by: { screenDistance(p, splines[$0], view, pose) < screenDistance(p, splines[$1], view, pose) }),
           screenDistance(p, splines[s], view, pose) < 7 {
            let target = splines[s]
            var nearest = (t: 0.0, d: Float.infinity)
            for sample in target.samples(SplineResolution(segments: 48)) {
                if let q = view.project(world(V3(sample.position), pose)), simd_length(q - p) < nearest.d { nearest = (sample.t, simd_length(q - p)) }
            }
            var insert = SplineEdit(.insert, spline: s)
            insert.t = nearest.t
            let before = target.points.count
            applyCurveEdit(insert, label: "Insert curve point")
            let after = editedSplines
            if after.indices.contains(s), after[s].points.count == before + 1 {
                mode.spline = s
                mode.point = after[s].points.indices.first { !target.points.map(\.position).contains(after[s].points[$0].position) }
            }
            curveEdit = mode
            return true
        }
        let s = splines.indices.contains(mode.spline) ? mode.spline : 0
        if splines.isEmpty {
            // The first spline starts at the click, on the plane through the shape's origin facing the camera.
            guard let at = dragPoint(p, through: .zero, view: view, pose: pose) else { return true }
            var add = SplineEdit(.addSpline)
            add.points = [SplinePoint(at), SplinePoint(at + V3(0.25, 0, 0))]
            applyCurveEdit(add, label: "Add spline")
            mode.spline = 0
            mode.point = 1
            curveEdit = mode
            return true
        }
        let spline = splines[s], atStart = mode.point == 0 && !spline.isClosed && spline.points.count > 1
        let anchor = atStart ? spline.points[0].position : spline.points[spline.points.count - 1].position
        guard let at = dragPoint(p, through: anchor, view: view, pose: pose) else { return true }
        var add = SplineEdit(.add, spline: s, position: at)
        add.point = atStart ? 0 : nil
        applyCurveEdit(add, label: "Add curve point")
        mode.spline = s
        mode.point = atStart ? 0 : (editedSplines[safe: s]?.points.count ?? 1) - 1
        curveEdit = mode
        return true
    }

    private func screenDistance(_ p: V2, _ spline: Spline, _ view: ViewRays, _ pose: Pose) -> Float {
        let points = spline.samples(SplineResolution(segments: 24)).compactMap { view.project(world(V3($0.position), pose)) }
        var best = Float.infinity
        for (a, b) in zip(points, points.dropFirst()) {
            let d = b - a, l = simd_dot(d, d)
            let t = l > 0 ? min(max(simd_dot(p - a, d) / l, 0), 1) : 0
            best = min(best, simd_length(a + d * t - p))
        }
        return best
    }

    func curvePointerDragged(_ p: V2, view: ViewRays) -> Bool {
        guard let mode = curveEditing, let grab = mode.grab, let point = mode.point, let pose = curvePose else { return false }
        guard pending != nil else { return true }
        switch grab {
        case .point(let start):
            guard let at = dragPoint(p, through: start, view: view, pose: pose) else { return true }
            let moved = at - (dragPoint(mode.from, through: start, view: view, pose: pose) ?? at) + start
            edit { try $0.editCurve(mode.key, SplineEdit(.move, spline: mode.spline, point: point, position: moved), target: mode.target) }
        case .handle(let side, let start):
            guard let at = dragPoint(p, through: start, view: view, pose: pose),
                  let origin = editedSplines[safe: mode.spline]?.points[safe: point]?.position else { return true }
            var change = SplineEdit(.handle, spline: mode.spline, point: point)
            change.side = side
            change.offset = at - (dragPoint(mode.from, through: start, view: view, pose: pose) ?? at) + start - origin
            edit { try $0.editCurve(mode.key, change, target: mode.target) }
        case .value(let start):
            var change = SplineEdit(mode.tool == .tilt ? .tilt : .radius, spline: mode.spline, point: point)
            let dx = p.x - mode.from.x
            change.value = mode.tool == .tilt ? start + dx * 0.01 : min(max(start * exp(dx / 120), 0), 1_000_000)
            edit { try $0.editCurve(mode.key, change, target: mode.target) }
        }
        return true
    }

    func curvePointerUp() -> Bool {
        guard var mode = curveEditing, let grab = mode.grab else { return curveEditing != nil }
        mode.grab = nil
        curveEdit = mode
        let label: String
        switch grab {
        case .point: label = "Move curve point"
        case .handle: label = "Move curve handle"
        case .value: label = mode.tool == .tilt ? "Tilt curve point" : "Change curve radius"
        }
        finishGesture(label: label)
        clampCurveSelection()
        return true
    }

    /// Draw the splines, their points and the selected point's handles into the guide layer.
    func drawCurves(view: ViewRays) -> Bool {
        guard let mode = curveEditing, let pose = curvePose else { return false }
        func stroke(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat) {
            path.lineWidth = width + 1.6
            NSColor.black.withAlphaComponent(0.45).setStroke()
            path.stroke()
            path.lineWidth = width
            color.setStroke()
            path.stroke()
        }
        func cg(_ v: V2) -> CGPoint { CGPoint(x: CGFloat(v.x), y: CGFloat(v.y)) }
        let mint = NSColor(red: 0.35, green: 0.91, blue: 0.78, alpha: 1)
        for (s, spline) in editedSplines.enumerated() {
            let line = NSBezierPath()
            var drawing = false
            for sample in spline.samples(SplineResolution(segments: 24)) {
                guard let q = view.project(world(V3(sample.position), pose)) else { drawing = false; continue }
                if drawing { line.line(to: cg(q)) } else { line.move(to: cg(q)); drawing = true }
            }
            stroke(line, s == mode.spline ? .white : NSColor(white: 0.85, alpha: 0.75), s == mode.spline ? 1.6 : 1.1)
            if s == mode.spline, let i = mode.point, spline.points.indices.contains(i), let center = view.project(world(spline.points[i].position, pose)) {
                for (_, tip) in handleTips(spline, i) {
                    guard let q = view.project(world(tip, pose)) else { continue }
                    let arm = NSBezierPath()
                    arm.move(to: cg(center))
                    arm.line(to: cg(q))
                    stroke(arm, NSColor.systemOrange, 1)
                    stroke(NSBezierPath(ovalIn: CGRect(x: CGFloat(q.x) - 3.5, y: CGFloat(q.y) - 3.5, width: 7, height: 7)), .systemOrange, 1.4)
                }
            }
            for (i, point) in spline.points.enumerated() {
                guard let q = view.project(world(point.position, pose)) else { continue }
                let selected = s == mode.spline && i == mode.point
                let r: CGFloat = selected ? 4.5 : 3.2
                let box = NSBezierPath(rect: CGRect(x: CGFloat(q.x) - r, y: CGFloat(q.y) - r, width: 2 * r, height: 2 * r))
                (selected ? mint : NSColor.white).setFill()
                box.fill()
                stroke(box, selected ? mint : .white, 1)
            }
        }
        return true
    }
}
#endif
