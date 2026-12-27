import Foundation

/// An approach and withdrawal around one exact contact on a sequence's 60 Hz clock.
public struct ContactWindow: Codable, Equatable, Sendable {
    public var tick, lead, trail: Int

    public init(tick: Int, lead: Int = 6, trail: Int = 6) {
        self.tick = tick
        self.lead = lead
        self.trail = trail
    }

    public var influence: Curve {
        Curve(keys: [
            CurveKey(tick: Double(tick) - Double(lead), value: 0, interpolation: .linear, easing: .smooth),
            CurveKey(tick: Double(tick), value: 1, interpolation: .linear, easing: .smooth),
            CurveKey(tick: Double(tick) + Double(trail), value: 0, interpolation: .linear)
        ])
    }
}

/// Offset from the prop origin to the wrist pivot, in metres along the prop's
/// axes. Supply an arm root for chain IK or omit it for a translatable control.
public struct HandGrip: Codable, Equatable, Sendable {
    public var actor, joint: String
    public var root: String?
    public var offset: D3?

    public init(actor: String, joint: String, root: String? = nil, offset: D3? = nil) {
        self.actor = actor
        self.joint = joint
        self.root = root
        self.offset = offset
    }

    func pin(_ frame: ConstraintTransform, during window: ContactWindow) -> [PoseConstraint] {
        let goal = PoseTarget(offset: frame.translation, turn: frame.turn)
        var constraints = [PoseConstraint]()
        if let root {
            constraints.append(PoseConstraint(kind: .chain, joint: joint, root: root, target: goal,
                                              iterations: 48, influence: window.influence))
        }
        constraints.append(PoseConstraint(kind: .copyTransform, joint: joint, target: goal,
                                          position: root == nil, influence: window.influence))
        return constraints
    }
}

/// A single owner on either side of the transfer. Both hands can reach the
/// object, but neither ever targets the moving collider or the other skeleton.
public struct PropHandoff: Codable, Equatable, Sendable {
    public var giver, receiver: HandGrip
    public var pickUp, handOff, letGo: ContactWindow
    /// Optional world position of the prop at transfer. Defaults to the giver's motion.
    public var meeting: D3?

    public init(giver: HandGrip, receiver: HandGrip, pickUp: ContactWindow, handOff: ContactWindow,
                letGo: ContactWindow, meeting: D3? = nil) {
        self.giver = giver
        self.receiver = receiver
        self.pickUp = pickUp
        self.handOff = handOff
        self.letGo = letGo
        self.meeting = meeting
    }

    // Preserve the four wrist frames across timing edits and save/load. The
    // unconstrained giver at transfer and receiver at release need no original
    // correction. In particular a moving throw must not ease to a stop.
    struct Contacts: Codable, Equatable, Sendable {
        let rest, pick, give, take, drop: ConstraintTransform
        var pinGive, pinDrop: Bool
    }
    var contacts: Contacts?

    func pins() -> [(actor: String, constraints: [PoseConstraint])] {
        guard let contacts else { return [] }
        var a = giver.pin(contacts.pick, during: pickUp)
        if contacts.pinGive {
            a += giver.pin(contacts.give, during: handOff)
        }
        var b = receiver.pin(contacts.take, during: handOff)
        if contacts.pinDrop {
            b += receiver.pin(contacts.drop, during: letGo)
        }
        return [(giver.actor, a), (receiver.actor, b)]
    }

    func check(prop: String, duration: Int) throws {
        guard Set([prop, giver.actor, receiver.actor]).count == 3 else {
            throw TrackError("A handoff needs a separate prop, giver and receiver")
        }
        guard giver.offset?.inWorld != false, receiver.offset?.inWorld != false, meeting?.inWorld != false else {
            throw TrackError("Use finite grip offsets and a meeting point inside the world")
        }
        for window in [pickUp, handOff, letGo] {
            guard (0..<duration).contains(window.tick), window.lead > 0, window.trail > 0,
                  window.lead <= window.tick, window.trail <= duration - window.tick else {
                throw TrackError("Contact at \(window.tick) needs positive lead and trail inside ticks 0...\(duration)")
            }
        }
        guard pickUp.tick + pickUp.trail <= handOff.tick - handOff.lead,
              handOff.tick + handOff.trail <= letGo.tick - letGo.lead else {
            throw TrackError("Order pick-up, handoff and let-go without overlapping their approach and withdrawal windows")
        }
        guard letGo.tick - pickUp.tick <= (Curve.maximumKeys - 2) / 2 else {
            throw TrackError("Keep the held interval within \((Curve.maximumKeys - 2) / 2) ticks for sub-tick collider keys")
        }
    }
}

extension Cutscene {
    mutating func renameHandoffs(_ old: String, to name: String) {
        guard var records = handoffs else { return }
        if let entry = records.removeValue(forKey: old) { records[name] = entry }
        for key in records.keys.sorted() {
            if records[key]?.giver.actor == old { records[key]?.giver.actor = name }
            if records[key]?.receiver.actor == old { records[key]?.receiver.actor = name }
        }
        handoffs = records
    }

    func validateHandoffs(entities: [String: Entity]) throws {
        guard let handoffs else { return }
        var occupied = [PoseTarget: [ClosedRange<Int>]]()
        for prop in handoffs.keys.sorted() {
            let plan = handoffs[prop]!
            try plan.check(prop: prop, duration: duration)
            guard entities[prop]?.body?.kind == .dynamic, entities[plan.giver.actor] != nil,
                  entities[plan.receiver.actor] != nil, let c = plan.contacts,
                  [c.rest, c.pick, c.give, c.take, c.drop].allSatisfy(\.isValid) else {
                throw TrackError("Handoff of \(prop) needs its dynamic prop, both actors and valid world contacts")
            }
            for (grip, first, last) in [(plan.giver, plan.pickUp, plan.handOff),
                                        (plan.receiver, plan.handOff, plan.letGo)] {
                let wrist = PoseTarget(entity: grip.actor, joint: grip.joint)
                let span = (first.tick - first.lead)...(last.tick + last.trail)
                guard occupied[wrist]?.contains(where: { $0.overlaps(span) }) != true else {
                    throw TrackError("\(grip.actor).\(grip.joint) already holds another prop in this contact window")
                }
                occupied[wrist, default: []].append(span)
            }
        }
    }

    /// Leave unrelated curves, constraints, FK keys and layers in their authored order.
    @discardableResult mutating func removeHandoffKeys(_ prop: String) throws -> PropHandoff? {
        guard let previous = handoffs?.removeValue(forKey: prop) else { return nil }
        if handoffs?.isEmpty == true { handoffs = nil }
        for (actor, generated) in previous.pins() {
            guard var stack = poses?[actor], var list = stack.constraints,
                  let i = list.indices.first(where: { list[$0...].starts(with: generated) }) else {
                throw TrackError("The handoff constraints on \(actor) were edited. Detach the source to keep the edited keys.")
            }
            list.removeSubrange(i..<(i + generated.count))
            stack.constraints = list.isEmpty ? nil : list
            poses?[actor] = stack.isEmpty ? nil : stack
        }
        if poses?.isEmpty == true { poses = nil }
        tracks?.removeAll { $0.target == .entity(prop) && ["position", "rotation", AnimationRegistry.kinematic.path].contains($0.path) }
        if tracks?.isEmpty == true { tracks = nil }
        return previous
    }

    mutating func installPins(_ plan: PropHandoff) {
        var stacks = poses ?? [:]
        for (actor, pins) in plan.pins() {
            var stack = stacks[actor] ?? PoseStack()
            stack.constraints = (stack.constraints ?? []) + pins
            stacks[actor] = stack
        }
        poses = stacks
    }
}
