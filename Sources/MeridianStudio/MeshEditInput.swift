#if os(macOS)
import AppKit
import Meridian

/// Routes viewport events to edit mode while it is on. Each handler says whether it took
/// the event; anything it leaves falls through to the viewport's own navigation.
@MainActor final class MeshEditInput {
    enum Kind { case pick, region, gizmo, cut, orbit }
    struct Press {
        let start: V2
        let mode: SelectMode
        let hit: Int?
        let clicks: Int
        let control: Bool
        var kind: Kind
    }

    unowned let editor: Editor
    private var press: Press?
    /// The box or lasso being dragged, for drawing.
    private(set) var region: ScreenRegion?
    private(set) var pointer: V2?
    private var wheel: CGFloat = 0

    init(editor: Editor) { self.editor = editor }

    /// Buffer pixels per point: the display's scale, dropped to one on a dense mesh.
    var backing: Float = 2

    func projection(_ session: MeshEdit, view: ViewRays) -> (MeshGeometry, MeshProjection)? {
        guard let pose = Pose.world(session.entity, in: editor.transformEntities), view.size.min() > 1 else { return nil }
        return session.views.projection(session.geometry, revision: session.revision, pose: pose, view: view,
                                        scale: session.objects.count > 1 || session.mesh.faceCount > 60_000 ? 1 : backing)
    }

    private func pick(_ p: V2, in session: MeshEdit, view: ViewRays) -> Int? {
        guard let (geometry, projection) = projection(session, view: view) else { return nil }
        return projection.nearest(session.element, to: p, in: geometry, xray: session.xray)
    }

    /// The point of the mesh under the pointer, in the mesh's own space.
    private func surface(_ p: V2, in session: MeshEdit, view: ViewRays) -> V3? {
        guard let pose = editor.meshPose else { return nil }
        let inverse = pose.rotation.transposed
        let origin = inverse(view.camera.position - pose.position) / pose.scale, direction = inverse(view.ray(p)) / pose.scale
        return session.mesh.pick(from: V3(origin), along: V3(direction), in: session.geometry.triangles)?.point
    }

    private func begin(_ tool: MeshOperation.Tool, view: ViewRays) {
        editor.beginMeshOperation(tool, at: pointer ?? view.size / 2)
    }

    /// Loop or ring through the element that was clicked, by the edge nearest the pointer.
    private func chain(_ hit: Int, at p: V2, ring: Bool, mode: SelectMode, in session: MeshEdit, view: ViewRays) {
        let near = surface(p, in: session, view: view) ?? session.mesh.position(of: session.element, hit)
        if let edge = session.edge(of: hit, near: near) { editor.meshSelectLoop(through: edge, ring: ring, mode: mode) }
    }

    func keyDown(_ event: NSEvent, view: ViewRays, flying: Bool) -> Bool {
        let key = event.keyCode, flags = event.modifierFlags
        let shift = flags.contains(.shift), control = flags.contains(.control), option = flags.contains(.option)
        guard !editor.playing, !flags.contains(.command) else { return false }
        guard let session = editor.meshSession else {
            guard key == 48, !event.isARepeat, editor.transform == nil, editor.canEnterMeshEdit || editor.entity != nil else { return false }
            editor.enterMeshEdit()
            return true
        }
        if session.operation == nil, retopologyKey(key) { return true }
        if let op = session.operation {
            if key == 125 || key == 126 { editor.stepMeshOperation(key == 126 ? 1 : -1, fine: shift); return true }
            let text = key == 53 ? "\u{1b}" : key == 36 || key == 76 ? "\r" : key == 51 ? "\u{7f}" : event.charactersIgnoringModifiers ?? ""
            let outcome = editor.meshOperationKey(text, shift: shift)
            if outcome == .confirm || outcome == .cancel { press = nil }
            else if outcome == .handled, let next = session.operation?.transform, next.constraint != op.transform?.constraint,
                    next.typed.isEmpty, let pointer {
                editor.driveMeshOperation(to: pointer, view: view)
            }
            return true
        }
        if press != nil { return true }
        let fly: Set<UInt16> = [0, 2, 12, 13, 49, 123, 124, 125, 126]
        if fly.contains(key) { return false }
        if event.isARepeat { return key != 1 && key != 14 }
        switch key {
        case 48, 53: editor.leaveMeshEdit()
        case 18, 19, 20: editor.setMeshElement([.vertex, .edge, .face][Int(key) - 18])
        case 5: begin(.move, view: view)
        case 15: begin(control ? .loopCut : .rotate, view: view)
        case 1, 14:
            // S and E also fly the camera: they act on a selection, and only when it is still.
            guard !session.selection.isEmpty, !flying else { return false }
            begin(key == 1 ? .scale : .extrude, view: view)
        case 34: if control { editor.meshInvertSelection() } else { begin(.inset, view: view) }
        case 11: if control { begin(.bevel, view: view) }
        case 40: begin(shift ? .bisect : .knife, view: view)
        case 7: editor.runMeshTool(control || option ? "dissolve" : "delete")
        case 51, 117: editor.runMeshTool("delete")
        case 3:
            guard !session.selection.isEmpty else { return false }
            editor.runMeshTool("fill")
        case 46: editor.runMeshTool("merge")
        case 37: editor.meshSelectLinked()
        case 6:
            session.xray.toggle()
            editor.meshChanged()
        case 45: editor.runMeshTool(shift ? "recalculateNormals" : "flip")
        case 9: editor.runMeshTool("rip")
        case 16: editor.runMeshTool("split")
        case 24: editor.meshGrow()
        case 27: editor.meshShrink()
        case 4, 23: break
        default: return false
        }
        return true
    }

    /// Command keys, offered before the menu bar so ⌘A selects elements and ⌘R cuts a loop.
    func keyEquivalent(_ event: NSEvent, view: ViewRays) -> Bool {
        guard !editor.playing, let session = editor.meshSession else { return false }
        let flags = event.modifierFlags
        guard flags.contains(.command) else { return false }
        if session.operation != nil || press != nil { return true }
        switch (event.charactersIgnoringModifiers ?? "").lowercased() {
        case "a": if flags.contains(.shift) { editor.meshSelectNone() } else { editor.meshSelectAll() }
        case "i" where flags.contains(.control): editor.meshInvertSelection()
        case "b": begin(.bevel, view: view)
        case "r" where !flags.contains(.shift) && !flags.contains(.option): begin(.loopCut, view: view)
        case "t" where !flags.contains(.shift): editor.runMeshTool("triangulate")
        case "=", "+": editor.meshGrow()
        case "-": editor.meshShrink()
        case "l": editor.meshSelectLinked()
        default: return false
        }
        return true
    }

    func mouseDown(_ event: NSEvent, at p: V2, view: ViewRays) -> Bool {
        guard let session = editor.meshSession else { return false }
        pointer = p
        let flags = event.modifierFlags, control = flags.contains(.control)
        let mode = SelectMode(shift: flags.contains(.shift), command: flags.contains(.command))
        func pressed(_ kind: Kind, hit: Int? = nil) { press = Press(start: p, mode: mode, hit: hit, clicks: event.clickCount, control: control, kind: kind) }
        if session.operation == nil, !flags.contains(.option), retopologyMouseDown(event, at: p, view: view) { return true }
        if let op = session.operation {
            switch op.tool {
            case .knife, .bisect:
                guard op.line == nil else { return true }
                editor.startMeshCut(at: p, view: view)
                pressed(.cut)
            case .loopCut where !op.sliding:
                aim(at: p, view: view)
                editor.advanceMeshLoopCut(at: p)
            default: if press == nil { editor.confirmMeshOperation() }
            }
            return true
        }
        // Option-drag orbits as everywhere else; a still Option-click picks a loop on release.
        if flags.contains(.option), !control {
            pressed(.orbit, hit: pick(p, in: session, view: view))
            return false
        }
        if mode == .replace, !control, !flags.contains(.option), let tool = editor.meshGizmoTool,
           let handle = editor.meshGizmo(view: view)?.hit(p), editor.beginMeshOperation(tool, at: p, constraint: handle, gizmo: true) {
            pressed(.gizmo)
            return true
        }
        // Resolve the hit in each object's local projection. Retain other masks
        // for additive picks, then route the tool and inspector to the hit stack.
        var best: (target: MeshEdit, hit: Int, depth: Float)?
        for target in session.targets {
            guard let hit = pick(p, in: target, view: view),
                  let (_, frame) = projection(target, view: view) else { continue }
            let x = Int(p.x * frame.scale), y = Int(p.y * frame.scale)
            let depth = (0..<frame.width).contains(x) && (0..<frame.height).contains(y)
                ? frame.inverse[y * frame.width + x] : 0
            if best == nil || depth > best!.depth { best = (target, hit, depth) }
        }
        if let best { editor.activateMeshTarget(best.target) }
        pressed(.pick, hit: best?.hit)
        return true
    }

    func mouseDragged(_ event: NSEvent, at p: V2, view: ViewRays) -> Bool {
        if retopologyMouseDragged(event, at: p, view: view) { return true }
        guard var current = press, let session = editor.meshSession else { return false }
        pointer = p
        let shift = event.modifierFlags.contains(.shift)
        switch current.kind {
        case .orbit: return false
        case .gizmo, .cut: editor.driveMeshOperation(to: p, view: view, invertIncrements: shift)
        case .pick:
            let gap = p - current.start
            guard abs(gap.x) >= 4 || abs(gap.y) >= 4 else { return true }
            current.kind = .region
            press = current
            region = current.control ? .lasso([current.start, p]) : .box(current.start, p)
        case .region:
            if case .lasso(var outline) = region {
                outline.append(p)
                region = .lasso(outline)
            } else { region = .box(current.start, p) }
        }
        if session.hover != nil { session.hover = nil }
        return true
    }

    func mouseUp(_ event: NSEvent, at p: V2, view: ViewRays) -> Bool {
        if retopologyMouseUp(event, at: p, view: view) { return true }
        guard let current = press else { return false }
        press = nil
        guard let session = editor.meshSession else { region = nil; return current.kind != .orbit }
        let gap = p - current.start, still = abs(gap.x) < 3 && abs(gap.y) < 3
        switch current.kind {
        case .orbit:
            if still, let hit = current.hit { chain(hit, at: p, ring: false, mode: current.mode, in: session, view: view) }
            return false
        case .gizmo: if still { editor.cancelMeshOperation() } else { editor.confirmMeshOperation() }
        case .cut: if session.operation?.edit == nil { editor.cancelMeshOperation() } else { editor.confirmMeshOperation() }
        case .region:
            if let region {
                for target in session.targets {
                    guard let (geometry, frame) = projection(target, view: view) else { continue }
                    let hits = frame.elements(target.element, in: region, of: geometry, xray: target.xray)
                    let (next, lead) = target.picking(hits, mode: current.mode, region: true)
                    target.select(next, active: lead, at: editor.token)
                }
                editor.meshChanged()
            }
            region = nil
        case .pick:
            if let hit = current.hit {
                // Double-click, or Control-Option-click for the ring.
                if current.clicks >= 2 || event.modifierFlags.contains(.option) {
                    chain(hit, at: p, ring: event.modifierFlags.contains(.option), mode: current.mode, in: session, view: view)
                } else { editor.meshSelect([hit], mode: current.mode) }
            } else if current.mode == .replace { editor.meshSelectNone() }
        }
        return true
    }

    /// Hover, and the pointer's part in a tool started from the keyboard.
    func mouseMoved(_ event: NSEvent, at p: V2, view: ViewRays) {
        pointer = p
        guard let session = editor.meshSession else { return }
        retopologyMouseMoved(at: p)
        if let op = session.operation {
            guard press == nil else { return }
            switch op.tool {
            case .loopCut where !op.sliding: aim(at: p, view: view)
            case .knife, .bisect: break
            default: editor.driveMeshOperation(to: p, view: view, invertIncrements: event.modifierFlags.contains(.shift))
            }
            return
        }
        let hover = pick(p, in: session, view: view)
        if hover != session.hover {
            session.hover = hover
            editor.viewport?.refreshGuides()
        }
    }

    /// Loop cut aims at edges of the mesh before the cut, not at the preview on show.
    private func aim(at p: V2, view: ViewRays) {
        guard let session = editor.meshEdit, let op = session.operation, let pose = editor.meshPose else { return }
        let (geometry, projection) = session.views.seed(op.base, pose: pose, view: view)
        editor.aimMeshLoopCut(at: projection.nearest(.edge, to: p, in: geometry, radius: 40, xray: editor.meshEdit?.xray ?? false))
    }

    func rightMouseDown(_ event: NSEvent, view: ViewRays) -> Bool {
        guard let op = editor.meshSession?.operation else { return false }
        press = nil
        // Right-click while sliding a loop cut leaves it centred.
        if op.tool == .loopCut, op.sliding, let origin = op.origin {
            editor.driveMeshOperation(to: origin, view: view)
            editor.confirmMeshOperation()
        } else { editor.cancelMeshOperation() }
        return true
    }

    /// The wheel sets bevel segments and loop cuts; Shift sets the bevel profile.
    func scroll(_ event: NSEvent) -> Bool {
        guard let op = editor.meshSession?.operation else { return false }
        guard op.tool == .bevel || op.tool == .loopCut else { return true }
        wheel += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
        let steps = Int(wheel / 12)
        if steps != 0 {
            wheel -= CGFloat(steps) * 12
            editor.stepMeshOperation(steps, fine: event.modifierFlags.contains(.shift))
        }
        return true
    }

    /// The viewport lost the keyboard or the pointer: end whatever was in flight.
    func cancel() {
        press = nil
        region = nil
        if editor.meshEdit?.operation != nil { editor.cancelMeshOperation() }
    }

    /// The overlay picture for the session, redrawn only when what it shows changes.
    func picture(_ session: MeshEdit, view: ViewRays) -> (CGImage, MeshProjection)? {
        guard let (geometry, projection) = projection(session, view: view) else { return nil }
        let look = MeshOverlay.Look(element: session.element, xray: session.xray,
                                    ghost: session.rollback != nil || session.operation?.live == false || session.recipe.retopology != nil)
        return session.views.picture(geometry, projection, session: session, look: look).map { ($0, projection) }
    }
}

/// The last projection and overlay picture, kept until the mesh, pose, camera or selection changes.
@MainActor struct MeshViewCache {
    private struct Frame: Equatable {
        var revision: Int
        var pose: Pose
        var camera: Camera
        var size: V2
        var scale: Float
    }
    private struct Shown: Equatable {
        var frame: Frame
        var selection: Int
        var active: Int?
        var look: MeshOverlay.Look
    }
    private var frame: (key: Frame, geometry: MeshGeometry, projection: MeshProjection)?
    private var shown: (key: Shown, image: CGImage)?
    private var base: (mesh: PolyMesh, key: Frame, geometry: MeshGeometry, projection: MeshProjection)?

    mutating func projection(_ geometry: MeshGeometry, revision: Int, pose: Pose, view: ViewRays, scale: Float) -> (MeshGeometry, MeshProjection) {
        let key = Frame(revision: revision, pose: pose, camera: view.camera, size: view.size, scale: scale)
        if let frame, frame.key == key { return (frame.geometry, frame.projection) }
        let projection = MeshProjection(geometry, pose: pose, camera: view.camera, size: view.size, scale: scale)
        frame = (key, geometry, projection)
        return (geometry, projection)
    }

    mutating func picture(_ geometry: MeshGeometry, _ projection: MeshProjection, session: MeshEdit, look: MeshOverlay.Look) -> CGImage? {
        guard let frame else { return nil }
        let key = Shown(frame: frame.key, selection: session.selectionRevision, active: session.active, look: look)
        if let shown, shown.key == key { return shown.image }
        let pixels = MeshOverlay.pixels(geometry, projection, selection: session.selection, active: session.active, look: look)
        guard let image = MeshOverlay.image(pixels, width: projection.width, height: projection.height) else { return nil }
        shown = (key, image)
        return image
    }

    /// A projection of the mesh an operation started from, at one buffer pixel per point.
    mutating func seed(_ mesh: PolyMesh, pose: Pose, view: ViewRays) -> (MeshGeometry, MeshProjection) {
        let key = Frame(revision: 0, pose: pose, camera: view.camera, size: view.size, scale: 1)
        if let base, base.key == key, base.mesh == mesh { return (base.geometry, base.projection) }
        let geometry = base.flatMap { $0.mesh == mesh ? $0.geometry : nil } ?? MeshGeometry(mesh)
        let projection = MeshProjection(geometry, pose: pose, camera: view.camera, size: view.size, scale: 1)
        base = (mesh, key, geometry, projection)
        return (geometry, projection)
    }
}
#endif
