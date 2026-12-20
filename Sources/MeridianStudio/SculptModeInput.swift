#if os(macOS)
import AppKit
import Meridian

/// Key codes of the keys the sculpt palette names.
private let paletteCodes: [String: UInt16] = [
    "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29,
    "g": 5, "k": 40, "n": 45, "t": 17, "r": 15, "m": 46, "b": 11, "l": 37, "p": 35, "i": 34, "o": 31,
]

extension SculptToolEntry {
    var keyCode: UInt16 { paletteCodes[key]! }
}

/// The length of a step on the screen.
func screenLength(_ v: V2) -> Float { (v * v).sum().squareRoot() }

extension Editor {
    // MARK: Pointer events from the viewport

    func sculptKeys(_ event: NSEvent) -> SculptKeys {
        let flags = event.modifierFlags
        var keys: SculptKeys = []
        if flags.contains(.shift) { keys.insert(.shift) }
        if flags.contains(.command) { keys.insert(.command) }
        if flags.contains(.option) { keys.insert(.option) }
        if flags.contains(.control) { keys.insert(.control) }
        if sculptBench?.eraser == true { keys.insert(.eraser) }
        return keys
    }

    /// The pen's pressure, or nil for a mouse or a trackpad.
    func sculptPressure(_ event: NSEvent) -> Float? {
        guard event.type == .leftMouseDown || event.type == .leftMouseDragged, event.subtype == .tabletPoint else { return nil }
        return event.pressure
    }

    /// The pen's tilt in `-1...1` (screen right and up), or nil for a mouse or a trackpad.
    func sculptTilt(_ event: NSEvent) -> V2? {
        guard event.type == .leftMouseDown || event.type == .leftMouseDragged, event.subtype == .tabletPoint else { return nil }
        let t = V2(Float(event.tilt.x), Float(event.tilt.y))
        return t == .zero ? nil : t
    }

    /// The pen's barrel rotation in radians (counterclockwise), or nil for a mouse or a trackpad.
    func sculptRotation(_ event: NSEvent) -> Float? {
        guard event.type == .leftMouseDown || event.type == .leftMouseDragged, event.subtype == .tabletPoint else { return nil }
        let r = -event.rotation * .pi / 180
        return r == 0 || !r.isFinite ? nil : r
    }

    /// Project screen-space tablet tilt and barrel rotation into the canonical
    /// object-space tangent frame so recorded strokes replay identically without a camera.
    func sculptPenPose(_ screenTilt: V2?, rotation screenRotation: Float?, normal: V3, view: ViewRays) -> (tilt: V2?, rotation: Float?) {
        guard screenTilt != nil || screenRotation != nil else { return (nil, nil) }
        let tilt: V2? = screenTilt.map { raw in
            let clamped = V2(max(-1, min(1, raw.x)), max(-1, min(1, raw.y)))
            let camR = sculptPose.map { V3($0.rotation.transposed(D3(view.camera.right))) } ?? view.camera.right
            let camU = sculptPose.map { V3($0.rotation.transposed(D3(view.camera.up))) } ?? view.camera.up
            let v = camR * clamped.x + camU * clamped.y
            let basis = BrushSample.tangentFrame(normal: normal)
            return V2(max(-1, min(1, dot(v, basis.right))), max(-1, min(1, dot(v, basis.up))))
        }
        let rot = screenRotation.flatMap { $0.isFinite ? max(-1000, min(1000, $0)) : nil }
        return (tilt, rot)
    }

    // MARK: Pointer

    /// The pointer's ray in the sculpted object's space.
    func sculptRay(_ p: V2, view: ViewRays) -> (origin: V3, direction: V3) {
        (sculptObjectPoint(view.camera.position), sculptObjectDirection(view.ray(p)))
    }

    /// The surface under a pixel, past hidden groups.
    func sculptHit(_ p: V2, view: ViewRays) -> Sculpt.Hit? {
        guard let bench = sculptBench else { return nil }
        let ray = sculptRay(p, view: view)
        return bench.hit(from: ray.origin, direction: ray.direction)
    }

    /// Where a pixel's ray meets a plane in the object's space.
    func sculptPlanePoint(_ p: V2, view: ViewRays, plane: (point: V3, normal: V3)) -> V3? {
        let ray = sculptRay(p, view: view), along = dot(ray.direction, plane.normal)
        guard abs(along) > 1e-6 else { return nil }
        let t = dot(plane.point - ray.origin, plane.normal) / along
        return t > 0 ? ray.origin + ray.direction * t : nil
    }

    /// How many pixels a unit-object-space length at `point` covers on average across the view plane.
    func sculptPixels(_ length: Float, at point: V3, view: ViewRays) -> Float {
        let world = sculptWorldPoint(point), camera = view.camera
        let depth = dot(V3(world - camera.position), camera.forward)
        guard depth > camera.near else { return 8 }
        let avgScale: Float
        if let pose = sculptPose {
            let r = sculptObjectDirection(D3(camera.right)), u = sculptObjectDirection(D3(camera.up))
            let rx = V3(pose.rotation(D3(r) * pose.scale)), ux = V3(pose.rotation(D3(u) * pose.scale))
            avgScale = 0.5 * (sqrtf(dot(rx, rx)) + sqrtf(dot(ux, ux)))
        } else {
            avgScale = 1
        }
        let focal = 0.5 * view.size.y / tanf(camera.fovY * 0.5)
        return length * avgScale * focal / depth
    }

    func sculptPointerMoved(_ p: V2, view: ViewRays) -> Bool {
        guard let bench = sculptBench, sculptMode != nil else { return false }
        bench.cursor = p
        if case .adjust(let strength, let from, let value) = bench.gesture {
            adjustSculptBrush(strength: strength, from: from, value: value, to: p)
            return true
        }
        bench.hover = sculptHit(p, view: view).map { ($0.position, $0.normal) }
        if sculptMode?.tool == .measure { updateSculptMeasureHover(p, view: view) }
        else if sculptMode?.tool == .landmark { updateSculptLandmarkHover(p, view: view) }
        invalidate()
        return true
    }

    func sculptPointerDown(_ p: V2, view: ViewRays, keys: SculptKeys, pressure: Float? = nil,
                           tilt: V2? = nil, rotation: Float? = nil) -> Bool {
        guard let mode = sculptMode, let bench = sculptBench, !playing, !keys.contains(.option) else { return false }
        bench.cursor = p
        if case .adjust = bench.gesture { bench.gesture = nil; saveSculptModeFile(); return true }
        guard bench.session == nil, bench.gesture == nil else { return true }
        let erase = keys.contains(.command) || keys.contains(.eraser)
        if keys.contains(.control) {
            if let hit = sculptHit(p, view: view) {
                let group = bench.shown.group(hit.face)
                if keys.contains(.shift) { isolateSculptGroup(group) } else { maskSculptGroup(group) }
            }
            return true
        }
        switch mode.tool {
        case .boxMask: bench.gesture = .box(start: p, end: p, erase: erase)
        case .lassoMask: bench.gesture = .lasso([p], erase: erase)
        case .gradientMask:
            let facing = sculptObjectNormal(-D3(view.camera.forward))
            let mid = (bench.shown.bounds.low + bench.shown.bounds.high) * 0.5
            let startPoint = sculptHit(p, view: view)?.position ?? sculptPlanePoint(p, view: view, plane: (mid, facing)) ?? mid
            bench.gesture = .gradientMask(start: p, end: p, startPoint: startPoint, erase: erase)
        case .boxTrim: bench.gesture = .trimBox(start: p, end: p, keep: erase)
        case .lassoTrim: bench.gesture = .trimLasso([p], keep: erase)
        case .transform:
            if let handle = sculptHandle(at: p, view: view) { bench.gesture = .gizmo(handle, from: p, transform: nil) }
        case .form:
            if let handles = sculptFormHandles(view: view), let handle = sculptHandle(at: p, in: handles) {
                bench.gesture = .formGizmo(handle, from: p, start: mode.form)
            }
        case .landmark: beginSculptLandmark(at: p, view: view)
        case .measure: pickSculptMeasurePoint(at: p, view: view)
        case .brush(let brush):
            if !allSculptGroupsHidden { beginSculptStroke(brush, at: p, view: view, keys: keys, pressure: pressure, tilt: tilt, rotation: rotation) }
        }
        invalidate()
        return true
    }

    func sculptPointerDragged(_ p: V2, view: ViewRays, pressure: Float? = nil,
                              tilt: V2? = nil, rotation: Float? = nil) -> Bool {
        guard let mode = sculptMode, let bench = sculptBench else { return false }
        bench.cursor = p
        switch bench.gesture {
        case .box(let start, _, let erase): bench.gesture = .box(start: start, end: p, erase: erase)
        case .lasso(var points, let erase):
            if let last = points.last, screenLength(p - last) >= 2 { points.append(p) }
            bench.gesture = .lasso(points, erase: erase)
        case .gradientMask(let start, _, let startPoint, let erase):
            bench.gesture = .gradientMask(start: start, end: p, startPoint: startPoint, erase: erase)
        case .trimBox(let start, _, let keep): bench.gesture = .trimBox(start: start, end: p, keep: keep)
        case .trimLasso(var points, let keep):
            if let last = points.last, screenLength(p - last) >= 2 { points.append(p) }
            bench.gesture = .trimLasso(points, keep: keep)
        case .gizmo(let handle, let from, _):
            let transform = gizmoTransform(handle, from: from, to: p, view: view)
            bench.gesture = .gizmo(handle, from: from, transform: transform)
            previewSculpt(.transform(transform))
        case .formGizmo(let handle, let from, let start):
            dragSculptFormGizmo(handle, from: from, to: p, start: start, view: view)
        case .landmark(let name, let original, _):
            dragSculptLandmark(to: p, name: name, original: original, view: view)
        case .adjust(let strength, let from, let value): adjustSculptBrush(strength: strength, from: from, value: value, to: p)
        case nil:
            continueSculptStroke(to: p, view: view, pressure: pressure, tilt: tilt, rotation: rotation, mode: mode)
            if bench.session != nil { bench.hover = sculptHit(p, view: view).map { ($0.position, $0.normal) } }
        }
        invalidate()
        return bench.session != nil || bench.gesture != nil
    }

    func sculptPointerUp(_ p: V2, view: ViewRays) -> Bool {
        guard sculptMode != nil, let bench = sculptBench, bench.session != nil || bench.gesture != nil else { return false }
        bench.cursor = p
        switch bench.gesture {
        case .box(let start, let end, let erase):
            bench.gesture = nil
            let low = pointwiseMin(start, end), high = pointwiseMax(start, end)
            if high.x - low.x >= 3, high.y - low.y >= 3 {
                maskSculptOutline([low, V2(high.x, low.y), high, V2(low.x, high.y)], view: view, erase: erase)
            }
        case .lasso(let points, let erase):
            bench.gesture = nil
            if points.count >= 3 { maskSculptOutline(points, view: view, erase: erase) }
        case .gradientMask(let start, let end, let startPoint, let erase):
            bench.gesture = nil
            if screenLength(end - start) >= 3 {
                let facing = sculptObjectNormal(-D3(view.camera.forward))
                if let endPoint = sculptPlanePoint(end, view: view, plane: (startPoint, facing)) ?? sculptHit(end, view: view)?.position {
                    maskSculptGradient(from: startPoint, to: endPoint, erase: erase)
                }
            }
        case .trimBox(let start, let end, let keep):
            bench.gesture = nil
            let low = pointwiseMin(start, end), high = pointwiseMax(start, end)
            if high.x - low.x >= 3, high.y - low.y >= 3 {
                trimSculptOutline([low, V2(high.x, low.y), high, V2(low.x, high.y)], view: view, keep: keep)
            }
        case .trimLasso(let points, let keep):
            bench.gesture = nil
            if points.count >= 3 { trimSculptOutline(points, view: view, keep: keep) }
        case .gizmo(_, _, let transform):
            bench.gesture = nil
            if let transform { endSculptPreview(apply: true, .transform(transform), label: "Transform sculpt") } else { endSculptPreview(apply: false) }
        case .formGizmo:
            bench.gesture = nil
        case .landmark(let name, let original, let current):
            bench.gesture = nil
            endSculptLandmark(name: name, original: original, current: current)
        case .adjust: return true
        case nil: endSculptStroke()
        }
        invalidate()
        return true
    }

    // MARK: Strokes

    /// The stroke a press starts: the brush in hand, or smooth with Shift;
    /// Command or the pen's eraser end inverts it.
    func sculptStroke(_ brush: SculptBrush, keys: SculptKeys) -> (stroke: SculptStroke, method: SculptStrokeMethod, trail: Float)? {
        guard let mode = sculptMode else { return nil }
        let smooth = keys.contains(.shift) && !brush.isPainting
        let used = smooth ? SculptBrush.smooth : brush, settings = mode.settings(used)
        let method = used.isCaptured || used == .snakeHook ? SculptStrokeMethod.free : settings.method
        let shape = BrushStroke(radius: mode.radius, strength: settings.strength, falloff: settings.falloff, hardness: settings.hardness,
                                spacing: method == .dots ? 2 : settings.spacing, pressureRadius: settings.pressureRadius,
                                pressureStrength: settings.pressureStrength, symmetry: mode.symmetry, curve: settings.curve)
        var stroke = SculptStroke(used, shape, invert: keys.contains(.command) || keys.contains(.eraser),
                                  depth: settings.depth, pinch: settings.pinch, autosmooth: settings.autosmooth,
                                  accumulate: settings.accumulate, frontOnly: settings.frontOnly, connected: settings.connected,
                                  group: used == .group ? mode.paintGroup : nil, alpha: settings.alpha)
        stroke.volume = settings.volume
        stroke.turn = settings.turn
        stroke.sameGroup = settings.sameGroup
        stroke.holdBorders = settings.holdBorders
        stroke.tiltStrength = settings.tiltStrength
        stroke.groups = sculptVisibleGroups
        // A sculpt with subdivision levels keeps its faces: no detail, and the simplify brush is refused when pressed.
        if (mode.detail.enabled || used == .simplify) && !used.isPainting && game.multires(mode.name) == nil {
            stroke.detail = mode.detail.engine(fallbackMeters: mode.detail.meters(radius: mode.radius, pixelsPerMeter: nil))
        }
        return (stroke, method, settings.trail)
    }

    private func beginSculptStroke(_ brush: SculptBrush, at p: V2, view: ViewRays, keys: SculptKeys,
                                   pressure: Float?, tilt: V2?, rotation: Float?) {
        guard let mode = sculptMode, let bench = sculptBench, let made = sculptStroke(brush, keys: keys) else { return }
        if made.stroke.brush == .simplify, game.multires(mode.name) != nil {
            report(StudioError.message("Sculpt \(mode.name) has subdivision levels, and the simplify brush rebuilds its faces. Export a level first."))
            return
        }
        endSculptPreview(apply: false)
        guard let hit = sculptHit(p, view: view) else { return }
        let settings = mode.settings(made.stroke.brush)
        let pen = sculptPenPose(tilt, rotation: rotation, normal: hit.normal, view: view)
        let sample = BrushSample(hit.position, pressure: settings.pressure(pressure ?? 1), tilt: pen.tilt, rotation: pen.rotation)
        let facing = sculptObjectNormal(-D3(view.camera.forward))
        let trail = made.trail * sculptPixels(mode.radius, at: hit.position, view: view)
        let perDabMeters: Float? = (made.stroke.detail?.sizing == .perDab)
            ? mode.detail.meters(radius: mode.radius, pixelsPerMeter: sculptPixels(1, at: hit.position, view: view))
            : nil
        var initialStroke = made.stroke
        if let perDabMeters { initialStroke.detail?.size = perDabMeters }
        do {
            let session = try SculptSession(bench.shown, stroke: initialStroke, alphas: sculptAlphas)
            try bench.refresh(try session.add(sample, detail: perDabMeters), in: session.sculpt)
            bench.session = session
            bench.stroke = SculptPointerStroke(template: initialStroke, method: made.method, start: p, first: sample,
                                               plane: (hit.position, facing), tip: p, last: sample, trail: trail)
        } catch { report(error) }
    }

    /// One pointer position of a stroke, by the stroke's method.
    private func continueSculptStroke(to p: V2, view: ViewRays, pressure: Float?, tilt: V2?, rotation: Float?, mode: SculptMode) {
        guard let bench = sculptBench, var draft = bench.stroke, let session = bench.session else { return }
        let settings = mode.settings(draft.template.brush), weight = settings.pressure(pressure ?? 1)
        let brush = draft.template.brush, pulls = brush.isCaptured || brush == .snakeHook
        func sample(_ at: V2) -> BrushSample? {
            if pulls {
                return sculptPlanePoint(at, view: view, plane: draft.plane).map {
                    let pen = sculptPenPose(tilt, rotation: rotation, normal: draft.plane.normal, view: view)
                    return BrushSample($0, pressure: weight, tilt: pen.tilt, rotation: pen.rotation)
                }
            }
            return sculptHit(at, view: view).map {
                let pen = sculptPenPose(tilt, rotation: rotation, normal: $0.normal, view: view)
                return BrushSample($0.position, pressure: weight, tilt: pen.tilt, rotation: pen.rotation)
            }
        }
        func detailFor(_ pos: V3) -> Float? {
            guard draft.template.detail?.sizing == .perDab else { return nil }
            return mode.detail.meters(radius: mode.radius, pixelsPerMeter: sculptPixels(1, at: pos, view: view))
        }
        do {
            switch draft.method {
            case .free, .dots:
                guard let next = sample(p) else { return }
                try bench.refresh(try session.add(next, detail: detailFor(next.position)), in: session.sculpt)
                draft.last = next
            case .stabilized:
                let offset = p - draft.tip, distance = screenLength(offset)
                guard distance > draft.trail else { return }
                draft.tip = p - offset / distance * draft.trail
                guard let next = sample(draft.tip) else { break }
                try bench.refresh(try session.add(next, detail: detailFor(next.position)), in: session.sculpt)
                draft.last = next
            case .anchored:
                guard let edge = sculptPlanePoint(p, view: view, plane: draft.plane) else { return }
                var stroke = draft.template
                stroke.stroke.radius = max(mode.radius * 0.02, length(edge - draft.first.position))
                stroke.stroke.samples = [draft.first]
                try restartSculptStroke(stroke, from: session)
            case .line:
                let pen = sculptPenPose(tilt, rotation: rotation, normal: draft.plane.normal, view: view)
                guard let end = sample(p) ?? sculptPlanePoint(p, view: view, plane: draft.plane).map({ BrushSample($0, pressure: weight, tilt: pen.tilt, rotation: pen.rotation) })
                else { return }
                var stroke = draft.template
                stroke.stroke.samples = [draft.first, end]
                try restartSculptStroke(stroke, from: session)
                draft.last = end
            }
            bench.stroke = draft
        } catch {
            cancelSculptStroke()
            report(error)
        }
    }

    /// Draw the stroke again from the surface before it, for methods whose whole stroke changes as the pointer moves.
    private func restartSculptStroke(_ stroke: SculptStroke, from session: SculptSession) throws {
        guard let bench = sculptBench else { return }
        let fresh = try SculptSession(session.start, stroke: stroke, alphas: sculptAlphas)
        try bench.show(fresh.sculpt)
        bench.session = fresh
    }

    /// Finish the stroke under way and keep it as one undo step.
    func endSculptStroke() {
        guard let mode = sculptMode, let bench = sculptBench, let session = bench.session else { return }
        do { try bench.refresh(session.end(), in: session.sculpt) } catch { report(error) }
        bench.lastPoint = session.stroke.stroke.samples.last?.position ?? bench.lastPoint
        bench.session = nil
        bench.stroke = nil
        commitSculptStroke(session, name: mode.name)
        bench.settle()
        syncSculptBench()
    }

    /// Drop the stroke under way; the surface is as before it.
    func cancelSculptStroke() {
        guard let bench = sculptBench, bench.session != nil else { return }
        bench.session = nil
        bench.stroke = nil
        syncSculptBench()
    }

    // MARK: Gestures

    private func adjustSculptBrush(strength: Bool, from: V2, value: Float, to p: V2) {
        let dx = p.x - from.x
        if strength {
            guard let mode = sculptMode else { return }
            let brush = mode.tool.brush ?? .mask
            var settings = mode.settings(brush)
            settings.strength = max(0, min(1, value + dx / 250))
            changeSculptMode(store: false) { $0.brushes[brush] = settings }
        } else {
            let limit = sculptBench.map { max(1e-3, ($0.shown.bounds.high - $0.shown.bounds.low).max()) } ?? 1
            let next = max(1e-5, min(limit, value * powf(2, dx / 100)))
            changeSculptMode(store: false) { $0.radius = next }
        }
    }

    /// Mask what an outline drawn on the view covers, in pixels; Command or the eraser takes the mask away.
    func maskSculptOutline(_ points: [V2], view: ViewRays, erase: Bool) {
        let lens = sculptLens(for: view)
        let outline = points.map { $0 / view.size }
        sculptEdit(erase ? "Unmask outline" : "Mask outline",
                   .mask(SculptMask(.lasso, combine: erase ? .subtract : .add, outline: outline, lens: lens, frontOnly: true)))
    }

    /// Where a transform gizmo stands at `pivot` (in object space), and the object's axes on screen.
    func sculptHandles(at pivot: V3, view: ViewRays) -> (center: V2, axes: [V2])? {
        guard let pose = sculptPose else { return nil }
        let world = sculptWorldPoint(pivot)
        guard let center = view.project(world) else { return nil }
        let axes = [pose.rotation.x, pose.rotation.y, pose.rotation.z].map { axis -> V2 in
            let tip = view.project(world + axis * 1e-3) ?? center
            let d = tip - center, size = screenLength(d)
            return size > 1e-6 ? d / size : .zero
        }
        return (center, axes)
    }

    /// Where the transform handles stand, in pixels, and the object's axes on screen.
    func sculptHandles(view: ViewRays) -> (center: V2, axes: [V2])? {
        guard let mode = sculptMode, mode.tool == .transform else { return nil }
        return sculptHandles(at: sculptPivot(mode.transform.pivot), view: view)
    }

    func sculptHandle(at p: V2, in handles: (center: V2, axes: [V2])) -> SculptHandle? {
        let offset = p - handles.center, distance = screenLength(offset)
        if abs(offset.x) <= 9 && abs(offset.y) <= 9 { return .scale }
        for (i, axis) in handles.axes.enumerated() where axis != .zero {
            let t = (offset * axis).sum()
            if t >= 14 && t <= 78 && screenLength(offset - axis * t) <= 7 { return .move(i) }
        }
        if abs(distance - 96) <= 7 { return .turn }
        return nil
    }

    func sculptHandle(at p: V2, view: ViewRays) -> SculptHandle? {
        guard let handles = sculptHandles(view: view) else { return nil }
        return sculptHandle(at: p, in: handles)
    }

    /// The transform a handle drag makes.
    func gizmoTransform(_ handle: SculptHandle, from: V2, to p: V2, view: ViewRays) -> SculptTransform {
        guard let mode = sculptMode, let pose = sculptPose, let handles = sculptHandles(view: view) else { return SculptTransform() }
        let pivot = sculptPivot(mode.transform.pivot), groups = sculptVisibleGroups
        switch handle {
        case .move(let i):
            let world = view.offset(from: from, to: p, pivot: sculptWorldPoint(pivot), constraint: .axis(i), frame: pose.rotation)
            let move = V3(pose.rotation.transposed(world) / pose.scale)
            return SculptTransform(move: move, pivot: pivot, groups: groups)
        case .turn:
            let a = from - handles.center, b = p - handles.center
            let angle = atan2f(b.y, b.x) - atan2f(a.y, a.x)
            let axis = V3(pose.rotation.transposed(-D3(view.camera.forward)))
            let scale = V3(pose.scale)
            return SculptTransform(axis: axis, angle: -angle, pivot: pivot, groups: groups,
                                   spaceScale: scale == V3(repeating: 1) ? nil : scale)
        case .scale:
            let a = max(4, screenLength(from - handles.center)), b = max(1, screenLength(p - handles.center))
            let factor = max(0.001, min(1000, b / a))
            return SculptTransform(scale: V3(repeating: factor), pivot: pivot, groups: groups)
        }
    }

    // MARK: Keys

    /// Keys of sculpt mode, and Shift-Tab to enter it. Returns false for keys it leaves to the viewport.
    func sculptKey(code: UInt16, keys: SculptKeys, repeating: Bool, view: ViewRays) -> Bool {
        let plain = keys.subtracting([.shift, .eraser]).isEmpty
        guard let mode = sculptMode, let bench = sculptBench else {
            guard code == 48, keys.contains(.shift), meshEdit == nil, canSculpt else { return false }
            toggleSculptMode()
            return true
        }
        let control = keys.contains(.control), shift = keys.contains(.shift)
        switch code {
        case 53:
            if bench.session != nil { cancelSculptStroke() }
            else if bench.gesture != nil {
                switch bench.gesture {
                case .gizmo: endSculptPreview(apply: false)
                case .formGizmo(_, _, let start): changeSculptMode(store: false) { $0.form = start }
                default: break
                }
                bench.gesture = nil
            } else if mode.tool == .measure, !bench.measures.isEmpty { clearSculptMeasures() }
            else { leaveSculptMode() }
        case 48: leaveSculptMode()
        case 1, 51, 117: break
        case 3 where plain && !repeating:
            guard let cursor = bench.cursor else { return true }
            let value = shift ? mode.current.strength : mode.radius
            bench.gesture = .adjust(strength: shift, from: cursor, value: value)
        case 33 where plain, 30 where plain:
            let up = code == 30
            if shift {
                let brush = mode.tool.brush ?? .mask
                var settings = mode.settings(brush)
                settings.strength = max(0, min(1, settings.strength + (up ? 0.05 : -0.05)))
                changeSculptMode { $0.brushes[brush] = settings }
            } else { changeSculptMode { $0.radius = max(1e-5, $0.radius * (up ? 1.15 : 1 / 1.15)) } }
        case 7 where keys.isEmpty, 16 where keys.isEmpty, 6 where keys.isEmpty:
            let axis = code == 7 ? "x" : code == 16 ? "y" : "z"
            changeSculptMode { mode in
                if let i = mode.symmetry.mirror.firstIndex(of: axis) { mode.symmetry.mirror.remove(at: i) }
                else { mode.symmetry.mirror = ["x", "y", "z"].filter { mode.symmetry.mirror.contains($0) || $0 == axis } }
            }
        case 47 where keys.isEmpty: frameSculptCursor()
        case 46 where keys == [.option]: sculptMask(.clear, label: "Clear mask")
        case 34 where control: sculptMask(.invert, label: "Invert mask")
        case 11 where control: sculptMask(shift ? .sharpen : .blur, label: shift ? "Sharpen mask" : "Blur mask")
        case 24 where control: sculptMask(.grow, label: "Grow mask")
        case 27 where control: sculptMask(.shrink, label: "Shrink mask")
        case 4 where keys == [.option]: setSculptHidden([])
        case 4 where plain:
            guard let cursor = bench.cursor, let hit = sculptHit(cursor, view: view) else { return true }
            let group = bench.shown.group(hit.face)
            if shift { isolateSculptGroup(group) } else { setSculptHidden(mode.hidden.union([group])) }
        case 116 where plain && game.multires(mode.name) != nil: stepMultiresLevel(1)
        case 121 where plain && game.multires(mode.name) != nil: stepMultiresLevel(-1)
        case 2 where control && !repeating && game.multires(mode.name) != nil: subdivideMultires()
        case 2 where plain && game.multires(mode.name) != nil: stepMultiresLevel(shift ? -1 : 1)
        default:
            guard plain, let entry = SculptToolEntry.all.first(where: { $0.keyCode == code && $0.shift == shift }) else { return false }
            selectSculptTool(entry.tool)
        }
        invalidate()
        return true
    }

    /// Key releases: letting go of F ends the radius or strength drag.
    func sculptKeyUp(code: UInt16) -> Bool {
        guard code == 3, let bench = sculptBench, case .adjust = bench.gesture else { return false }
        bench.gesture = nil
        saveSculptModeFile()
        invalidate()
        return true
    }

    /// Turn the view to center the surface point under the pointer.
    func frameSculptCursor() {
        guard let hover = sculptBench?.hover else { return }
        var camera = game.camera
        let target = sculptWorldPoint(hover.point)
        let distance = Double(length(V3(target - camera.position)))
        camera.position = target - D3(camera.forward) * distance
        navigate(camera)
    }
}
#endif
