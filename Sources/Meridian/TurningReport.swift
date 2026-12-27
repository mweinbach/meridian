import Foundation

/// What resists a body turning on one collider it touches: the coefficients
/// the solver has in force for that pair, whether a physical material set
/// them or they come from the relief, loss and friction of the two.
public struct TurningReport: Encodable, Sendable, Equatable {
    /// The collider touched. The empty ID is terrain.
    public let on: String
    /// Metres. The radius the pair rolls on.
    public let radius: Double
    /// Against rolling: the tangent of the steepest slope the body stands
    /// still on. A ball rolling at `v` stops in `7 v² / (10 · rolling · g)`.
    public let rolling: Double
    /// Against a turn about the contact normal, by the same measure.
    public let spin: Double
    /// Newtons the pair bore in the latest tick, and metres of half-width of
    /// the patch that load and the relief of the two surfaces make. Both
    /// coefficients grow with it unless a physical material sets them.
    /// Absent when the `rollingLoad` correction is left out.
    public var load: Double? = nil
    public var patch: Double? = nil
}

extension Game {
    /// One entry for each collider the body touched in the latest tick, in
    /// the order the contacts were reported. Empty for a body that touches
    /// nothing, or that has only flat sides and so nothing to roll on.
    func turningReports(_ id: String) -> [TurningReport] {
        let touching = contacts.filter { !$0.trigger && ($0.participantA == id || $0.participantB == id) }
        guard !touching.isEmpty else { return [] }
        var surfaces = contactSurfaces()
        surfaces.resists = physicsWorld.changes.spin
        surfaces.grows = physicsWorld.changes.rollingLoad
        surfaces.catches = physicsWorld.changes.held
        surfaces.corners = physicsWorld.changes.corners
        surfaces.shared = physicsWorld.changes.shared
        surfaces.meshCorners = physicsWorld.changes.meshCorners
        let basins = physicsBasins()
        var reports = [TurningReport]()
        for contact in touching {
            let other = contact.participantA == id ? contact.b : contact.a
            guard !reports.contains(where: { $0.on == other }), let first = worldEntity(contact.a) else { continue }
            let second = contact.b.isEmpty ? Entity(id: "", position: .zero) : worldEntity(contact.b)
            guard let second else { continue }
            let a = rigidBody(first), b = contact.b.isEmpty ? RigidBody(second) : rigidBody(second)
            let surface = surfaces.contact(a: a, b: b, at: contact.point, basins: basins, normal: D3(contact.normal),
                                           load: Double(contact.impulse) / Self.timeStep)
            guard surface.rollingRadius > 0 else { continue }
            var report = TurningReport(on: other, radius: surface.rollingRadius,
                                       rolling: surface.rollingLimit / surface.rollingRadius,
                                       spin: surface.spinLimit / surface.rollingRadius)
            if surface.travels { (report.load, report.patch) = (surface.load, surface.width) }
            reports.append(report)
        }
        return reports
    }

    /// Whether a motor drives the mechanism this body belongs to: the
    /// joints reached from it through bodies that can move. The position
    /// pass turns such a body no further than its own weight carried it,
    /// so that the motor cannot turn it through what the sweep stopped it
    /// at. See `IslandSolver.boundDriven`.
    func drivenByMotor(_ id: String) -> Bool {
        guard physicsWorld.changes.drives, !mechanisms.joints.isEmpty else { return false }
        var touching = [String: [String]]()
        func owners(_ joint: Joint) -> [String] { [joint.a, joint.b].compactMap { $0.flatMap(dynamicOwner) } }
        for name in mechanisms.joints.keys.sorted() {
            if mechanisms.joints[name]!.separated { continue }
            for owner in owners(mechanisms.joints[name]!) { touching[owner, default: []].append(name) }
        }
        var frontier = touching[id] ?? [], seen = Set(frontier)
        while let name = frontier.popLast() {
            let joint = mechanisms.joints[name]!
            if (joint.linear + joint.angular).contains(where: { $0.motor != nil && $0.motion != .locked }) { return true }
            if physicsWorld.changes.springs, joint.drive != nil || (joint.linear + joint.angular).contains(where: {
                $0.motion != .locked && ($0.spring != nil || $0.limit?.stiffness != nil)
            }) { return true }
            for owner in owners(joint) {
                for next in touching[owner]! where seen.insert(next).inserted { frontier.append(next) }
            }
        }
        return false
    }
}
