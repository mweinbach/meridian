#if os(macOS)
import Foundation
import Meridian

extension Editor {
    /// World pivot for transforming the selected elements, by the pivot setting.
    func meshPivot(_ session: MeshEdit, pose: Pose) -> D3? {
        if !session.peers.isEmpty, pivot == .median || pivot == .bounds {
            var sum = D3.zero, count = 0
            var low = D3(repeating: .infinity), high = -low
            for target in session.targets {
                guard let world = Pose.world(target.entity, in: transformEntities) else { continue }
                let selected = target.mesh.converting(target.selection, to: .vertex).indices
                for index in selected {
                    let p = world.position + world.rotation(D3(target.mesh.positions[index]) * world.scale)
                    sum += p
                    low = pointwiseMin(low, p)
                    high = pointwiseMax(high, p)
                }
                count += selected.count
            }
            guard count > 0 else { return nil }
            return pivot == .bounds ? (low + high) / 2 : sum / Double(count)
        }
        let mesh = session.mesh
        let points = mesh.converting(session.selection, to: .vertex).indices.map { mesh.positions[$0] }
        guard let first = points.first else { return nil }
        let mean = points.reduce(V3.zero, +) / Float(points.count)
        let local: V3
        switch pivot {
        case .cursor: return cursor3D
        case .bounds: local = (points.reduce(first) { pointwiseMin($0, $1) } + points.reduce(first) { pointwiseMax($0, $1) }) / 2
        case .active: local = session.active.map { mesh.position(of: session.element, $0) } ?? mean
        case .median, .individual: local = mean
        }
        return pose.position + pose.rotation(D3(local) * pose.scale)
    }

    /// Start a tool on the selection as one gesture. Returns false, with a reason when one helps.
    @discardableResult func beginMeshOperation(_ tool: MeshOperation.Tool, at pointer: V2? = nil,
                                               constraint: Constraint = .free, gizmo: Bool = false) -> Bool {
        guard let session = meshSession, session.operation == nil, let pose = meshPose else { return false }
        let mesh = session.mesh, selected = !session.selection.isEmpty
        switch tool {
        case .move, .rotate, .scale: guard selected else { return false }
        case .extrude, .inset, .bevel, .slide:
            guard selected else { message = "Select part of the mesh to \(tool.rawValue.lowercased())."; return false }
        case .loopCut, .knife, .bisect: break
        }
        guard session.edits.count < PolyEdit.maximumStack else {
            message = "This shape already has \(PolyEdit.maximumStack) edits. Apply the stack to keep editing."
            return false
        }
        finishGesture()
        beginGesture()
        guard pending != nil else { return false }
        var op = MeshOperation(tool: tool, base: mesh, before: session.selection, lead: session.active, index: session.shown,
                               pose: pose, live: session.peers.isEmpty && mesh.faceCount <= MeshEdit.liveFaces)
        op.select = tool == .loopCut ? nil : session.selector
        if tool.transform != nil || tool == .extrude || tool == .inset || tool == .bevel {
            for peer in session.peers where !peer.selection.isEmpty {
                op.companions.append((peer, peer.mesh, peer.selection, peer.active))
            }
        }
        op.gizmo = gizmo
        op.origin = pointer
        if let pivot = meshPivot(session, pose: pose) { op.anchor = pivot }
        if let kind = tool.transform {
            var next = TransformSession(elements: kind, pivot: op.anchor, local: pose.rotation, camera: game.camera, orientation: orientation)
            next.constraint = constraint
            op.transform = next
        }
        if tool == .extrude || tool == .inset || tool == .bevel {
            let faces = mesh.converting(session.selection, to: .face).indices
            let normal = faces.reduce(V3.zero) { $0 + mesh.faceNormal($1) * mesh.faceArea($1) }
            let world = pose.rotation(D3(normalized(normal)) * pose.scale), size = (world * world).sum().squareRoot()
            if tool == .extrude, length(normal) > 1e-9, size > 1e-9 {
                op.axis = world / size
                op.stretch = size
            } else { op.stretch = max(1e-9, (pose.scale.x + pose.scale.y + pose.scale.z) / 3) }
        }
        session.operation = op
        snapCache = nil
        if tool.transform == nil, tool != .loopCut, tool != .knife, tool != .bisect { refreshMeshOperation() }
        meshChanged()
        return true
    }

    /// Apply the operation's current proposal as the preview, keeping the last good one on failure.
    func refreshMeshOperation(_ edit: PolyEdit?? = nil) {
        guard let session = meshEdit, var op = session.operation else { return }
        let next = edit ?? op.proposal
        do {
            let result = try next.map { try op.base.applying($0) } ?? op.base
            if !op.companions.isEmpty { try previewMeshPeers(op, proposal: next) }
            if op.live {
                let recipe = next.map { meshRecipe(session, placing: $0, at: op.index) } ?? session.recipe
                if game.shapes[session.key] != recipe { try game.modelShape(recipe, as: session.key) }
            }
            op.edit = next
            op.note = nil
            session.preview(result, keep: MeshEdit.settled(op.before, from: op.base, to: result, as: session.element))
        } catch {
            op.note = DeformableRules.explain(error, in: game)
                ?? (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
        session.operation = op
        meshChanged()
    }

    /// Follow the pointer: a transform under its constraint and snapping, or a tool's value.
    func driveMeshOperation(to pointer: V2, view: ViewRays, invertIncrements: Bool = false) {
        guard let session = meshEdit, var op = session.operation else { return }
        let start = op.origin ?? pointer
        op.origin = start
        if var next = op.transform {
            let (delta, hit) = elementDelta(next, gizmo: op.gizmo, from: start, to: pointer, view: view,
                                            increments: snapping.increments != invertIncrements, excluding: session.entity)
            next.pointer = delta
            if next.typed.isEmpty { next.delta = delta }
            op.transform = next
            snapIndicator = hit
            session.operation = op
            refreshMeshOperation(.some(ElementTransform.edit(next.delta, pivot: next.pivot, pose: op.pose, select: op.select)))
            return
        }
        switch op.tool {
        case .knife, .bisect:
            guard op.line != nil else { return }
            op.line?.1 = pointer
            op.cameraAtLine = view
        case .loopCut where !op.sliding: break
        default:
            var value = op.measure(pointer, from: start, view: view)
            if snapping.increments != invertIncrements, op.tool != .slide, op.tool != .loopCut {
                value = Float(Increment.round(Double(value), step: snapping.move))
            }
            op.value = value
        }
        session.operation = op
        refreshMeshOperation()
    }

    /// The same mapping the object transform uses, about the element pivot.
    private func elementDelta(_ next: TransformSession, gizmo: Bool, from start: V2, to current: V2, view: ViewRays,
                              increments: Bool, excluding id: String) -> (TransformDelta, SnapHit?) {
        let frame = next.frame, center = view.project(next.pivot) ?? view.size / 2
        switch next.kind {
        case .move:
            var offset = view.offset(from: start, to: current, pivot: next.pivot, constraint: next.constraint, frame: frame)
            var hit: SnapHit?
            if !snapping.targets.isEmpty {
                if snapCache == nil {
                    var scene = SnapScene(game: game, excluding: [id], pickable: pickable)
                    let game = game, aspect = view.aspect
                    scene.terrain = { uv in game.terrainPoint(uv: uv, aspect: aspect) }
                    snapCache = scene
                }
                let normal: D3 = if case .plane(let i) = next.constraint { frame[i] } else { D3(0, 1, 0) }
                hit = snapCache?.query(current, view: view, settings: snapping, plane: (next.pivot, normal))
            }
            if let hit { offset = next.constraint.project(hit.point - next.pivot, in: frame) }
            else if increments { offset = Increment.round(offset, step: snapping.move, frame: frame) }
            return (.move(offset), hit)
        case .rotate:
            let axis: D3 = switch next.constraint {
            case .axis(let i), .plane(let i): frame[i]
            case .free: -D3(view.camera.forward)
            }
            var angle = view.angle(from: start, to: current, around: center, axis: axis)
            if increments { angle = Increment.round(angle, step: snapping.rotateDegrees * .pi / 180) }
            return (.rotate(axis: axis, angle: angle), nil)
        case .scale:
            var factor: Double
            if gizmo, case .axis(let i) = next.constraint {
                let offset = view.offset(from: start, to: current, pivot: next.pivot, constraint: next.constraint, frame: frame)
                factor = max(0.001, 1 + (offset * frame[i]).sum() / max(0.001, view.metres(at: next.pivot) * 70))
            } else { factor = view.factor(from: start, to: current, around: center) }
            if increments { factor = max(snapping.scale, Increment.round(factor, step: snapping.scale)) }
            return (.scale(TransformSession.factors(factor, next.constraint)), nil)
        }
    }

    /// Route a key to the running operation: the transform grammar, or digits for a tool's value.
    @discardableResult func meshOperationKey(_ text: String, shift: Bool) -> ModalOutcome {
        guard let session = meshEdit, var op = session.operation else { return .ignored }
        let key = text.lowercased()
        if key == "g", op.tool == .move, session.element != .face {
            cancelMeshOperation()
            beginMeshOperation(.slide, at: op.origin)
            return .handled
        }
        if var next = op.transform {
            let outcome = next.key(text, shift: shift, base: orientation)
            switch outcome {
            case .confirm: confirmMeshOperation()
            case .cancel: cancelMeshOperation()
            case .ignored: break
            case .handled:
                if next.typed.isEmpty || next.typed == "-" || next.typed == "." {
                    next.delta = next.pointer ?? TransformSession(identityFor: next).delta
                } else { _ = next.applyTyped(view: -D3(game.camera.forward)) }
                if next.typed.isEmpty, case .move(let d) = next.delta { next.delta = .move(next.constraint.project(d, in: next.frame)) }
                op.transform = next
                session.operation = op
                refreshMeshOperation(.some(ElementTransform.edit(next.delta, pivot: next.pivot, pose: op.pose, select: op.select)))
            }
            return outcome
        }
        switch key {
        case "\u{1b}": cancelMeshOperation(); return .cancel
        case "\r", "\u{3}", " ":
            if op.tool == .loopCut, !op.sliding { advanceMeshLoopCut(at: nil) } else { confirmMeshOperation() }
            return .confirm
        case "\u{7f}", "\u{8}":
            guard !op.typed.isEmpty else { return .ignored }
            op.typed.removeLast()
        case "-": op.typed = op.typed.hasPrefix("-") ? String(op.typed.dropFirst()) : "-" + op.typed
        case let digit where digit.count == 1 && ((digit.first!.isASCII && digit.first!.isNumber) || digit == "."):
            guard op.tool != .knife, op.tool != .bisect, !(digit == "." && op.typed.contains(".")) else { return .handled }
            op.typed += digit
        default: return .ignored
        }
        session.operation = op
        refreshMeshOperation()
        return .handled
    }

    /// Scroll: bevel segments or loop cuts. With Shift, the bevel profile.
    func stepMeshOperation(_ steps: Int, fine: Bool = false) {
        guard let session = meshEdit, var op = session.operation, steps != 0 else { return }
        switch op.tool {
        case .bevel where fine: op.profile = max(0, min(1, op.profile + Float(steps) * 0.05))
        case .bevel: op.count = max(1, min(16, op.count + steps))
        case .loopCut: op.count = max(1, min(64, op.count + steps))
        default: return
        }
        session.operation = op
        refreshMeshOperation()
    }

    /// Loop cut, before the click: preview the cut through the ring that crosses `edge`.
    func aimMeshLoopCut(at edge: Int?) {
        guard let session = meshEdit, var op = session.operation, op.tool == .loopCut, !op.sliding, op.seed != edge else { return }
        op.seed = edge
        op.select = edge.map { PolySelector(kind: "index", element: .edge, indices: [$0]) }
        session.operation = op
        refreshMeshOperation()
    }

    /// Loop cut, the click: fix the ring, save it as a selector and start sliding.
    func advanceMeshLoopCut(at pointer: V2?) {
        guard let session = meshEdit, var op = session.operation, op.tool == .loopCut, !op.sliding else { return }
        guard let seed = op.seed, op.edit != nil else { cancelMeshOperation(); return }
        var mask = [Bool](repeating: false, count: op.base.edgeCount)
        mask[seed] = true
        op.select = op.base.selector(for: PolySelection(.edge, mask))
        op.sliding = true
        op.origin = pointer
        op.value = 0
        session.operation = op
        refreshMeshOperation()
    }

    /// Knife and bisect: the press that starts the line.
    func startMeshCut(at pointer: V2, view: ViewRays) {
        guard let session = meshEdit, var op = session.operation, op.tool == .knife || op.tool == .bisect else { return }
        op.line = (pointer, pointer)
        op.cameraAtLine = view
        session.operation = op
        meshChanged()
    }

    func confirmMeshOperation() {
        guard let session = meshEdit, let op = session.operation else { return }
        session.operation = nil
        snapCache = nil
        guard let edit = op.edit else {
            settleMeshOperation(op, in: session)
            if let note = op.note { message = note }
            return
        }
        let recipe = meshRecipe(session, placing: edit, at: op.index), result = session.mesh, kept = session.selection
        if !op.companions.isEmpty {
            if let note = op.note {
                settleMeshOperation(op, in: session)
                message = note
                return
            }
            // Multi-object previews only touch overlay geometry. Restore the active
            // selection before deriving each mesh's own selector and world transform.
            settleMeshOperation(op, in: session)
            applyMeshGroup(edit, in: session, label: edit.label, transform: op.transform)
            return
        }
        do { if game.shapes[session.key] != recipe { try game.modelShape(recipe, as: session.key) } }
        catch {
            settleMeshOperation(op, in: session)
            report(error)
            return
        }
        finishGesture(label: edit.label)
        session.show(result, recipe: recipe, rollback: session.rollback.map { $0 + 1 }, token: token, keep: kept,
                     active: op.tool.transform == nil ? nil : op.lead)
        session.last = MeshAdjustment(label: edit.label, index: op.index, base: op.base, before: op.before, edit: edit, token: token)
        meshChanged()
    }

    func cancelMeshOperation() {
        guard let session = meshEdit, let op = session.operation else { return }
        session.operation = nil
        snapCache = nil
        settleMeshOperation(op, in: session)
    }

    /// Put the scene and the session back where the operation found them.
    private func settleMeshOperation(_ op: MeshOperation, in session: MeshEdit) {
        for peer in op.companions {
            peer.mode.show(peer.base, recipe: peer.mode.recipe, rollback: peer.mode.rollback, token: token,
                           keep: peer.before, active: peer.lead)
        }
        // Restoring the recipe first lets the gesture cancel in place instead of reloading the scene.
        if game.shapes[session.key] != session.recipe { try? game.modelShape(session.recipe, as: session.key) }
        finishGesture(cancel: true)
        session.show(op.base, recipe: session.recipe, rollback: session.rollback, token: token, keep: op.before, active: op.lead)
        meshChanged()
    }

    /// The gesture ended elsewhere (undo, a scene load): drop the operation and follow the scene.
    func abandonMeshOperation(_ session: MeshEdit) {
        session.operation = nil
        for peer in session.peers { refreshMesh(peer, rollback: peer.rollback) }
        snapCache = nil
        refreshMesh(session, rollback: session.rollback)
    }
}
#endif
