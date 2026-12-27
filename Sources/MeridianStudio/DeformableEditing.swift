#if os(macOS)
import Foundation
import Meridian

extension Editor {
    /// Store a changed cloth, rope or soft body as one undo step. Returns the
    /// reason, in plain words, when the engine would refuse it; nothing changes then.
    /// Repeated changes with the same `coalesce` key in quick succession merge.
    @discardableResult func applyDeformable(_ next: Entity, label: String, coalesce: String? = nil) -> String? {
        guard let item = game.entities[next.id], item != next else { return nil }
        if let reason = RopeRules.refusal(next) ?? DeformableRules.refusal(next, in: game) { return reason }
        // The checks above match the engine's; a refusal they missed is shown beside the control, not as an alert.
        let shown = message
        message = nil
        edit(label, coalesce: coalesce.map { "deformable:\(next.id):\($0)" }) { try $0.upsert(next) }
        defer { message = shown }
        if let refused = message { return refused }
        return nil
    }

    /// Make the selected object a cloth or a soft body, or a plain object again.
    @discardableResult func setDeformableKind(_ kind: Deformable.Kind?) -> String? {
        guard let item = entity else { return nil }
        if kind == nil, physicsTools.pinning == item.id { physicsTools.pinning = nil }
        let label = kind == nil ? "Make \(item.id) a plain object" : "Make \(item.id) a \(DeformableRules.title(kind).lowercased())"
        var next = DeformableRules.changing(item, to: kind)
        // A plain mesh has no inspector fields yet. On conversion, opt in
        // to exactly the welded count and let the inspector raise it for tears.
        if item.deformable == nil, kind != nil,
           case .tooManyParticles(let count)? = game.deformableFault(for: next),
           count <= Deformable.maximumParticles {
            next.deformable?.particleBudget = count
        }
        return applyDeformable(next, label: label)
    }

    /// Change one number setting; nil returns it to its default.
    @discardableResult func setDeformableField(_ field: DeformableRules.Field, _ value: Double?) -> String? {
        guard let item = entity, let settings = item.deformable else { return nil }
        if let value, let reason = DeformableRules.check(field, value) { return reason }
        var next = item
        next.deformable = field.setting(settings, to: value)
        return applyDeformable(next, label: "Edit \(item.id)", coalesce: field.key)
    }

    @discardableResult func setDeformableSwitch(_ change: (inout Deformable) -> Void) -> String? {
        guard let item = entity, var settings = item.deformable else { return nil }
        change(&settings)
        if settings.collisions == true { settings.collisions = nil }
        if settings.selfCollision == false { settings.selfCollision = nil }
        if settings.collideOthers == false { settings.collideOthers = nil }
        var next = item
        next.deformable = settings
        return applyDeformable(next, label: "Edit \(item.id)")
    }

    /// Change the selected rope's path or segments as one undo step. A drag
    /// in the viewport passes the same key each time, so it stays one step.
    @discardableResult func changeRope(_ coalesce: String? = nil, _ change: (Entity) -> Entity) -> String? {
        guard let item = entity, item.deformable?.kind == .rope else { return nil }
        return applyDeformable(change(item), label: "Edit \(item.id)", coalesce: coalesce)
    }

    /// A rope between two points in front of the camera, selected and ready to pin.
    func addRope() {
        focusViewport()
        let rope = RopeRules.make(name("Rope"), camera: game.camera)
        edit("Add \(rope.id)") { game in
            try game.upsert(rope)
            showingMission = false
            choose(.entity(rope.id))
            tool = .select
        }
    }

    /// Back to the rest shape. In the physics preview this acts on the
    /// preview only; otherwise it clears the saved particles as one undo step.
    func resetDeformableShape() {
        guard let id = entity?.id, entity?.deformable != nil else { return }
        if testingPhysics {
            game.resetDeformable(id)
            objectWillChange.send()
            invalidate()
            return
        }
        edit("Reset \(id) to its rest shape") { $0.resetDeformable(id) }
    }

    // MARK: Pins

    /// The deformable whose particles the viewport picks, when it is the selection.
    var pinTarget: String? {
        guard !playing, let id = physicsTools.pinning, entity?.id == id, entity?.deformable != nil else { return nil }
        return id
    }

    func togglePinMode() {
        guard let id = entity?.id, entity?.deformable != nil else { return }
        let entering = physicsTools.pinning != id
        physicsTools.pinning = entering ? id : nil
        physicsTools.picked = []
        if entering { tool = .select }
        focusViewport()
    }

    /// Pick particles of the deformable in pin mode.
    func pickParticles(_ found: Set<Int>, mode: SelectMode) {
        guard pinTarget != nil else { return }
        physicsTools.picked = PinRules.combine(physicsTools.picked, found, mode: mode)
    }

    /// Pin the picked particles in place, to an object (or one of its joints),
    /// or attach them to a dynamic body. Returns the reason when refused.
    @discardableResult func pinPicked(to target: String? = nil, joint: String? = nil, attach: Bool = false) -> String? {
        guard let item = entity, let settings = item.deformable, let layout = game.deformableLayout(item.id) else { return nil }
        let picked = physicsTools.picked
        guard !picked.isEmpty else { return "Pick points first: click them, or drag a box around them." }
        var next = item
        next.deformable = PinRules.pinning(settings, picked, layout: layout, to: target, joint: joint, attach: attach)
        let words = target.map { "to \($0)" } ?? "in place"
        return applyDeformable(next, label: (attach ? "Attach " : "Pin ") + "\(item.id) \(words)")
    }

    @discardableResult func releasePicked() -> String? {
        guard let item = entity, let settings = item.deformable, let layout = game.deformableLayout(item.id) else { return nil }
        var next = item
        next.deformable = PinRules.releasing(settings, physicsTools.picked, layout: layout)
        return applyDeformable(next, label: "Release \(item.id)")
    }

    @discardableResult func removePin(_ index: Int) -> String? {
        guard let item = entity, let settings = item.deformable else { return nil }
        var next = item
        next.deformable = PinRules.removing(settings, pin: index)
        return applyDeformable(next, label: "Remove pin of \(item.id)")
    }
}
#endif
