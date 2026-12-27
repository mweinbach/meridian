import Foundation

/// Reactive priorities above a repeating patrol, expressed in world metres and 60 Hz ticks.
/// A nil target selects the playable character. Named targets are tracked by ID, so
/// removing a target loses sight and respawning it can reacquire the same identity.
public struct AgentPlan: Codable, Equatable, Sendable {
    public enum Reaction: String, Codable, Sendable, CaseIterable {
        case ignore, look, follow, investigate, flee
    }

    public var patrol: [D3]
    public var waitTicks: Int
    public var lookAt: D3?
    public var target: String?
    public var reaction: Reaction
    public var sightRange, fieldOfView: Double
    public var memoryTicks: Int
    public var followDistance: Double
    public var traveler: Bool

    public init(patrol: [D3] = [], waitTicks: Int = 60, lookAt: D3? = nil,
                target: String? = nil, reaction: Reaction = .look, sightRange: Double = 14,
                fieldOfView: Double = 120, memoryTicks: Int = 240,
                followDistance: Double = 1.4, traveler: Bool = false) {
        self.patrol = patrol
        self.waitTicks = waitTicks
        self.lookAt = lookAt
        self.target = target
        self.reaction = reaction
        self.sightRange = sightRange
        self.fieldOfView = fieldOfView
        self.memoryTicks = memoryTicks
        self.followDistance = followDistance
        self.traveler = traveler
    }
}

/// This is part of ActorRoute, including in undo snapshots, saved games and replay forks.
public struct AgentState: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case patrol, wait, look, follow, investigate, flee }
    public enum Blockage: String, Codable, Sendable {
        case obstruction, noSupport, noEscape, unreachable, searchLimit, outOfRange, congestion
    }
    public internal(set) var plan: AgentPlan
    public internal(set) var action: Action = .wait
    public internal(set) var patrolIndex = 0
    public internal(set) var waitRemaining = 0
    public internal(set) var visible = false
    public internal(set) var lastKnown: D3?
    public internal(set) var memoryRemaining = 0
    public internal(set) var goal: D3?
    public internal(set) var yielding = false
    public internal(set) var walking = false
    public internal(set) var retryTicks = 0
    public internal(set) var blockage: Blockage?
    public internal(set) var lastSenseTick: Int?
    public internal(set) var lastPlanTick: Int?
    var stalledTicks = 0
    var heard = false
    /// Persist the chosen shoulder until the encounter ends, including across a checkpoint.
    var passingLeft = false

    func validate(_ id: String) throws {
        func fault(_ reason: String) -> SceneError { .invalidEntity(id, reason: reason) }
        guard plan.patrol.count <= 64, plan.patrol.allSatisfy(\.inWorld), plan.lookAt?.inWorld != false else {
            throw fault("agent patrol needs at most 64 points and all destinations must be in the world")
        }
        guard (0...36000).contains(plan.waitTicks), (0...36000).contains(plan.memoryTicks),
              (0.1...100).contains(plan.sightRange), (1...360).contains(plan.fieldOfView),
              (0.7...50).contains(plan.followDistance) else {
            throw fault("agent wait and memory use 0...36000 ticks, sight 0.1...100 m, cone 1...360°, follow distance 0.7...50 m")
        }
        if let target = plan.target, target == id || target.isEmpty || target.count > 256 {
            throw fault("agent target must name another entity or be omitted to watch the player")
        }
        guard (0..<max(1, plan.patrol.count)).contains(patrolIndex), (0...plan.waitTicks).contains(waitRemaining),
              (0...plan.memoryTicks).contains(memoryRemaining), (0...60).contains(retryTicks),
              (0..<60).contains(stalledTicks), lastKnown?.inWorld != false, goal?.inWorld != false,
              (!visible && !heard && memoryRemaining == 0) || lastKnown != nil,
              (lastSenseTick ?? 0) >= 0, (lastPlanTick ?? 0) >= 0
        else { throw fault("its saved agent has an invalid patrol cursor, memory, timer or goal") }
    }
}

extension Game {
    /// Studio renames by copying the visual hierarchy, then removing the old ID.
    /// Transfer the existing cursor, memory and search slots along with the name.
    package func renameAgentReferences(from old: String, to new: String) throws {
        if let route = routes[old], route.agent != nil {
            _ = try navigationActor(new)
            try route.validate(new, in: entities, assets: assets)
            routes[old] = nil
            routes[new] = route
        }
        for key in routes.keys.filter({ routes[$0]?.agent?.plan.target == old }) {
            routes[key]?.agent?.plan.target = new
        }
    }

    /// Install or replace a plan without doing any unbudgeted path searches.
    public func setAgent(_ plan: AgentPlan, on id: String, speed: Double = 2.2, yawOffset: Float = 0,
                         walkClip: String? = nil, idleClip: String? = nil) throws {
        let actor = try navigationActor(id)
        if let target = plan.target, entities[target] == nil {
            throw SceneError.invalidEntity(id, reason: "agent target \(target) does not exist")
        }
        guard routes[id]?.agent != nil || routes.values.lazy.filter({ $0.agent != nil }).count < Self.agentLimit else {
            throw SceneError.invalidEntity(id, reason: "a scene supports at most \(Self.agentLimit) autonomous actors")
        }
        guard let foot = walkSurface(actor.position, horizontal: 0)?.point else { throw NavigationError.noSupport }
        let route = ActorRoute(path: .rest(at: foot), waypoint: 2, status: .arrived, speed: speed,
                               yawOffset: yawOffset, walkClip: walkClip, idleClip: idleClip, agent: AgentState(plan: plan))
        try route.validate(id, in: entities, assets: assets)
        if idleClip != nil || walkClip != nil || routes[id]?.walkClip != nil || routes[id]?.idleClip != nil {
            try playAnimation(idleClip, on: id, fadeTicks: 10)
        }
        installRoute(route, on: actor)
    }

    /// Feed a positional cue (for example a bell strike) to nearby actors. Sight
    /// takes precedence. No sound clip or audio device is needed for simulation.
    @discardableResult public func signalAgents(at point: D3, radius: Double) throws -> [String] {
        guard point.inWorld, (0...512).contains(radius) else { throw NavigationError.invalidQuery }
        var heard = [String]()
        for id in routes.keys.sorted() {
            guard var state = routes[id]?.agent, !state.visible, state.plan.memoryTicks > 0,
                  let actor = entities[id], (actor.position - point).norm <= radius else { continue }
            state.heard = true
            state.lastKnown = point
            state.memoryRemaining = state.plan.memoryTicks
            routes[id]?.agent = state
            heard.append(id)
        }
        return heard
    }
}

extension NavigationPath {
    static func rest(at point: D3) -> Self {
        NavigationPath(points: [point, point], distance: 0, expanded: 0)
    }
}

extension ActorRoute {
    /// Use the same meter-driven gait and boot probes as the playable traveler.
    /// Rendering only samples the saved distance. Drawing twice advances no clocks.
    func travelerDraws(for actor: Entity, eye: D3, in game: Game) -> [Draw] {
        let yaw = actor.yaw - yawOffset
        let right = V3(cosf(yaw), 0, sinf(yaw)), forward = V3(right.z, 0, -right.x)
        let phase = stride / (0.78 + 0.08 * speed)
        let cycle = Float((steps.isMultiple(of: 2) ? 0.0 : 1.0) + phase) * Float.pi
        let effort = agent?.walking == true ? min(1, Float(speed / 2.2)) : 0
        func sole(_ side: Float) -> SolePose {
            let travel = cosf(cycle) * effort * side * 0.35
            let point = actor.position + D3(right * (side * 0.126) + forward * travel)
            guard let hit = game.footSupport(at: point) else { return SolePose() }
            let pitch = min(0.72, max(-0.72, atan2f(-dot(hit.normal, forward), hit.normal.y)))
            return SolePose(height: Float(hit.point.y - actor.position.y), pitch: pitch)
        }
        return Traveler.draws(offset: V3(actor.position - eye), yaw: yaw, cycle: cycle, stride: effort,
                              breath: Float(game.tick) * 0.04, swimming: false, airborne: false,
                              placement: (left: sole(-1), right: sole(1)))
    }
}
