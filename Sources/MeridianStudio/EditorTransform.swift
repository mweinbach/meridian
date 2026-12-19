#if os(macOS)
import Foundation
import Meridian

extension Editor {
    /// Unlocked top-level objects and selected lights: what a transform moves.
    var movableIDs: [String] { topLevelIDs.filter { !isLocked($0) } }

    var canTransform: Bool { !playing && tool != .sculpt && !(movableIDs.isEmpty && selectedLights.isEmpty) }

    /// The point the gizmo is drawn at and transforms turn about.
    var transformPivot: D3? {
        if let transform { return transform.pivot }
        return session(.move)?.pivot
    }

    /// The frame the gizmo draws in, matching the orientation setting.
    var transformFrame: Mat3 { transform?.frame ?? session(.move)?.frame ?? .identity }

    private func session(_ kind: TransformKind) -> TransformSession? {
        TransformSession(kind: kind, ids: movableIDs, lights: selectedLights, entities: transformEntities,
                         environment: shownEnvironment.lights, active: selection, pivot: pivot,
                         orientation: orientation, camera: game.camera, cursor: cursor3D)
    }

    /// Start a group transform as one gesture. Returns false when nothing can move.
    @discardableResult func beginTransform(_ kind: TransformKind, constraint: Constraint = .free) -> Bool {
        guard !playing, transform == nil, meshEdit == nil else { return false }
        if !canTransform {
            if tool != .sculpt && !selectedIDs.isEmpty && movableIDs.isEmpty && selectedLights.isEmpty {
                let text = selectedIDs.count == 1
                    ? "“\(selectedIDs[0])” is locked."
                    : "All \(selectedIDs.count) selected objects are locked."
                showNotice(text)
            }
            return false
        }
        if kind != .move && movableIDs.isEmpty { return false }
        guard var next = session(kind) else { return false }
        next.constraint = constraint
        finishGesture()
        beginGesture()
        guard pending != nil else { return false }
        if keyingActive, let doc = timelineDocument { timelineOrigin = (doc, timeline.selection) }
        snapCache = nil
        transform = next
        return true
    }

    /// Map a pointer drag from `start` to `current` onto the session, then apply it.
    /// Gizmo drags keep the original tool feel: turntable yaw and additive axis scale.
    func drive(from start: V2, to current: V2, view: ViewRays, invertIncrements: Bool = false, gizmo: Bool = false) {
        guard var next = transform else { return }
        let increments = snapping.increments != invertIncrements
        let frame = next.frame
        let center = view.project(next.pivot) ?? view.size / 2
        var hit: SnapHit?
        let delta: TransformDelta
        switch next.kind {
        case .move:
            var offset = view.offset(from: start, to: current, pivot: next.pivot, constraint: next.constraint, frame: frame)
            if !snapping.targets.isEmpty {
                if snapCache == nil {
                    var scene = SnapScene(game: game, excluding: Set(next.items.map(\.start.id)), pickable: pickable)
                    let game = game, aspect = view.aspect
                    scene.terrain = { uv in game.terrainPoint(uv: uv, aspect: aspect) }
                    snapCache = scene
                }
                let normal: D3 = if case .plane(let i) = next.constraint { frame[i] } else { D3(0, 1, 0) }
                hit = snapCache?.query(current, view: view, settings: snapping, plane: (next.pivot, normal))
            }
            if let hit { offset = next.constraint.project(hit.point - next.pivot, in: frame) }
            else if increments { offset = Increment.round(offset, step: snapping.move, frame: frame) }
            next.normal = snapping.alignToNormal ? hit?.normal : nil
            delta = .move(offset)
        case .rotate:
            let axis: D3 = switch next.constraint {
            case .axis(let i), .plane(let i): frame[i]
            case .free: gizmo ? D3(0, 1, 0) : -D3(view.camera.forward)
            }
            var angle = gizmo && next.constraint == .free ? -Double(current.x - start.x) * 0.012
                : view.angle(from: start, to: current, around: center, axis: axis)
            if increments { angle = Increment.round(angle, step: snapping.rotateDegrees * .pi / 180) }
            delta = .rotate(axis: axis, angle: angle)
        case .scale:
            var factor: Double
            if gizmo, case .axis(let i) = next.constraint {
                let offset = view.offset(from: start, to: current, pivot: next.pivot, constraint: next.constraint, frame: frame)
                let reference = activeItem(in: next)?.world.scale[i] ?? 1
                factor = max(0.001, 1 + (offset * frame[i]).sum() / max(0.001, reference))
            } else if gizmo {
                factor = Double(expf(min(8, max(-8, (current.x - start.x - current.y + start.y) * 0.008))))
            } else { factor = view.factor(from: start, to: current, around: center) }
            if increments { factor = max(snapping.scale, Increment.round(factor, step: snapping.scale)) }
            delta = .scale(TransformSession.factors(factor, next.constraint))
        }
        next.pointer = delta
        if next.typed.isEmpty { next.delta = delta }
        snapIndicator = hit
        applyTransform(next)
    }

    private func activeItem(in session: TransformSession) -> TransformSession.Item? {
        session.items.first { .entity($0.start.id) == selection } ?? session.items.first
    }

    /// Install an updated session and write its absolute result into the gesture.
    func applyTransform(_ next: TransformSession) {
        guard pending != nil else { transform = nil; return }
        transform = next
        let result = next.result()
        edit { game in
            let (entities, lights) = try keyTransform(result.entities, lights: result.lights)
            for item in entities where game.entities[item.id] != item { try game.upsert(item) }
            if !lights.isEmpty {
                var env = game.environment
                for light in lights { env.lights[light.index].position = light.position }
                if env != game.environment { game.environment = env }
            }
        }
        if pending == nil { transform = nil }
    }

    /// Route a key to the modal grammar. Typed values replace the pointer until cleared.
    @discardableResult func transformKey(_ text: String, shift: Bool) -> ModalOutcome {
        guard var next = transform else { return .ignored }
        let outcome = next.key(text, shift: shift, base: orientation)
        switch outcome {
        case .confirm: confirmTransform()
        case .cancel: cancelTransform()
        case .ignored: break
        case .handled:
            if next.typed.isEmpty || next.typed == "-" || next.typed == "." {
                if let pointer = next.pointer { next.delta = pointer }
                else { next.delta = TransformSession(identityFor: next).delta }
            } else { _ = next.applyTyped(view: -D3(game.camera.forward)) }
            if next.typed.isEmpty, next.kind == .move, case .move(let d) = next.delta {
                next.delta = .move(next.constraint.project(d, in: next.frame))
            }
            applyTransform(next)
        }
        return outcome
    }

    func confirmTransform() {
        guard let done = transform else { return }
        transform = nil
        snapCache = nil
        let count = done.items.count + done.lights.count
        let subject = count == 1 ? (done.items.first?.start.id ?? "light") : "\(count) objects"
        finishGesture(label: "\(done.kind.rawValue) \(subject)")
    }

    func cancelTransform() {
        guard transform != nil else { return }
        transform = nil
        snapCache = nil
        finishGesture(cancel: true)
    }

    /// Place the 3D cursor on the surface or terrain under a normalized point.
    func placeCursor(uv: V2, aspect: Float) {
        if let hit = game.surfaceHit(uv: uv, aspect: aspect) { cursor3D = hit.point }
        else if let ground = game.terrainPoint(uv: uv, aspect: aspect) { cursor3D = ground }
    }

    func cursorToSelection() { if let point = session(.move)?.pivot { cursor3D = point } }
}

extension TransformSession {
    /// The same session with a zero transform.
    init(identityFor session: TransformSession) {
        self = session
        delta = session.kind == .scale ? .scale(D3(repeating: 1)) : session.kind == .rotate ? .rotate(axis: D3(0, 1, 0), angle: 0) : .move(.zero)
    }
}
#endif
