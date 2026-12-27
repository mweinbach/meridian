import Foundation

/// Opt-in moving contacts. Clearance is extra separation in world metres.
/// The impulse budget is shared by all free samples of this wearer per tick.
public struct WearableResponse: Codable, Equatable, Sendable {
    public var clearance, friction, impulseLimit: Float

    public init(clearance: Float = 0.002, friction: Float = 1, impulseLimit: Float = 0.04) {
        self.clearance = clearance
        self.friction = friction
        self.impulseLimit = impulseLimit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        clearance = try c.decodeIfPresent(Float.self, forKey: .clearance) ?? clearance
        friction = try c.decodeIfPresent(Float.self, forKey: .friction) ?? friction
        impulseLimit = try c.decodeIfPresent(Float.self, forKey: .impulseLimit) ?? impulseLimit
    }

    public var isValid: Bool {
        (0...0.02).contains(clearance) && (0...2).contains(friction) && (0...0.25).contains(impulseLimit)
    }
}

/// Last fixed tick, in world units. Counts include constraint revisits.
public struct WearableContactReport: Sendable, Equatable {
    public internal(set) var fabric = 0, solids = 0, body = 0, sweeps = 0
    public internal(set) var faceTests = 0, truncated = 0
    public internal(set) var maxCorrection: Float = 0
    public internal(set) var impulse: Double = 0
    public internal(set) var limited = 0
}

/// Shared only for one 60 Hz step. A fixture and its parent draw on the
/// same inertia and budget. Apply the completed motion once, after all
/// wearers, so geometry sweeps always see the same end-of-rigid-step pose.
final class WearableFrame {
    final class Prop {
        let body: RigidBody
        var motion: RigidMotion
        var remaining = 0.25       // N·s, across every wearer
        var speed = 1.0            // m/s of added linear speed
        var spin = 8.0             // rad/s of added angular speed

        init(_ body: RigidBody) {
            self.body = body
            motion = body.motion
        }
    }

    let couple: Bool
    private var props = [String: Prop]()
    var reports = [String: WearableContactReport]()
    var sheetStarts = [String: [V3]]()

    init(couple: Bool = false) { self.couple = couple }

    func captureSheets(in game: Game) {
        guard !game.clothMotion.isEmpty, (game.groomIDs ?? game.orderedIDs).contains(where: {
            guard let hair = game.entities[$0]?.hair else { return false }
            return hair.clothCollisions && hair.contactResponse != nil
        }) else { return }
        for id in game.clothMotion.keys.sorted() {
            // A restore has motion but has not rebuilt the cloth grid yet.
            guard let state = game.clothMotion[id], let sheet = game.presentedEntity(id),
                  let rest = game.mesh(sheet.mesh) else { continue }
            sheetStarts[id] = state.wearableStart(at: sheet, radius: rest.radius * sheet.scale.max())
        }
    }

    func prop(_ id: String, game: Game) -> Prop? {
        guard couple, let owner = game.dynamicOwner(of: id) else { return nil }
        if let cached = props[owner] { return cached }
        guard let entity = game.entities[owner] else { return nil }
        let prop = Prop(game.rigidBody(entity))
        guard prop.body.inverseMass > 0 else { return nil }
        props[owner] = prop
        return prop
    }

    func commit(to game: Game) {
        for id in props.keys.sorted() {
            guard let prop = props[id], prop.remaining < 0.25 else { continue }
            game.setMotion(id, velocity: prop.motion.linear, angular: V3(prop.motion.angular))
        }
        game.wearableReports = reports
    }
}

/// A single representative contact per free particle. Iterative projections
/// and extra edge probes must never multiply the available momentum.
struct WearableHit {
    let normal, step: V3
    let depth, friction: Float
    var prop: WearableFrame.Prop?
    var arm = D3.zero
    var incoming = V3.zero
    var triangle = -1
    var weights = V3.zero
}

final class WearableSolve {
    let settings: WearableResponse
    let owners: [String: WearableFrame.Prop]
    let sheets: [WearableSweep]
    let origin: D3
    let band: (center: V3, up: V3)?
    var volumes = [WearableVolume]()
    var friction: Float
    var report = WearableContactReport()

    init(_ response: WearableResponse, entity: Entity, game: Game, frame: WearableFrame,
         props: [RigidBody], surfaces: [WearableSurface]) {
        settings = response
        friction = response.friction
        sheets = surfaces.map(WearableSweep.init)
        origin = entity.position
        let basis = Basis(entity)
        band = entity.garment.map { garment in
            let pin = V3(garment.center.x, garment.pinY, garment.center.y)
            return (V3(basis.rotate(D3(pin * entity.scale))), V3(basis.y))
        }
        var owners = [String: WearableFrame.Prop]()
        if response.impulseLimit > 0 {
            let carrier = game.dynamicOwner(of: entity.id) ?? entity.parent.flatMap { game.dynamicOwner(of: $0) }
            for body in props {
                if let prop = frame.prop(body.id, game: game), prop.body.id != carrier {
                    owners[body.id] = prop
                }
            }
        }
        self.owners = owners
    }

    /// Split position repair from velocity. Remove only approaching relative
    /// motion, with Coulomb slip. Solve along the combined impulse direction
    /// including the receiving body's rotational inverse mass. Both sides
    /// use the same capped impulse, even on a light or off-centre fixture.
    func velocity(_ hit: WearableHit, mass: Float) -> V3 {
        let dt = Float(Game.timeStep)
        let prop = hit.prop
        let step = prop.map { V3($0.motion.velocity(at: hit.arm)) * dt } ?? hit.step
        let relative = hit.incoming - step
        let closing = max(0, -dot(relative, hit.normal))
        guard closing > 0 else { return hit.incoming }
        let tangent = fabricSlip(relative, normal: hit.normal, limit: hit.friction * closing)
        let change = hit.normal * closing - tangent
        guard let prop, mass > 0 else { return hit.incoming + change }

        let speed = Double(length(change)) / Game.timeStep
        guard speed > 0 else { return hit.incoming }
        let axis = D3(change) / (speed * Game.timeStep)
        let torque = hit.arm.crossed(with: axis)
        let spin = prop.body.inverseInertia(torque)
        let inverse = 1 / Double(mass) + prop.body.inverseMass + spin.projected(on: torque)
        let requested = speed / inverse
        // Bound the sums of magnitudes, including opposing hits which would
        // cancel in a net vector. No overshoot for tiny moments of inertia.
        let budget = Double(settings.impulseLimit) - report.impulse
        var impulse = min(requested, max(0, budget), prop.remaining, prop.speed / prop.body.inverseMass)
        if spin.norm > 0 { impulse = min(impulse, prop.spin / spin.norm) }
        if impulse < requested { report.limited += 1 }
        guard impulse > 0 else { return hit.incoming }
        let delta = impulse * prop.body.inverseMass
        prop.motion.linear -= axis * delta
        prop.motion.angular -= spin * impulse
        prop.speed = max(0, prop.speed - delta)
        prop.spin = max(0, prop.spin - spin.norm * impulse)
        prop.remaining = max(0, prop.remaining - impulse)
        report.impulse += impulse
        return hit.incoming + V3(axis * (impulse * Game.timeStep / Double(mass)))
    }
}

extension Game {
    /// Ephemeral diagnostics. Loading a save clears them until the next step.
    public func wearableContacts(for id: String) -> WearableContactReport? { wearableReports[id] }
}
