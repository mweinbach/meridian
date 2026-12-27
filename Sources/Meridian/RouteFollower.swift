import Foundation

/// A visual actor's origin is at its feet. The route can drive a native clip
/// or a clip from the actor's retarget source. Dynamic bodies use the solver.
public struct ActorRoute: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case moving, arrived, blocked }
    public internal(set) var path: NavigationPath
    public internal(set) var waypoint: Int
    public internal(set) var status: Status
    public let speed: Double
    public let yawOffset: Float
    public let walkClip, idleClip: String?
    /// Nil for one-shot navigation, including documents saved before autonomous routes.
    public internal(set) var agent: AgentState?
    var stride = 0.0
    var steps = 0

    func validate(_ id: String, in entities: [String: Entity], assets: Assets) throws {
        guard let actor = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist, so it cannot navigate") }
        if let reason = actor.navigationFault { throw SceneError.invalidEntity(id, reason: reason) }
        guard (0.05...12).contains(speed) else { throw SceneError.invalidEntity(id, reason: "navigate speed is \(speed) m/s; use 0.05...12") }
        guard yawOffset.isFinite else { throw SceneError.invalidEntity(id, reason: "navigate yawOffset must be finite radians") }
        guard (2...32770).contains(path.points.count), path.points.allSatisfy(\.inWorld),
              (0...1e6).contains(path.distance), (0...32768).contains(path.expanded),
              (1...path.points.count).contains(waypoint), (status == .arrived) == (waypoint == path.points.count),
              (0...2).contains(stride), (0...Int.max / 2).contains(steps)
        else { throw SceneError.invalidEntity(id, reason: "its saved route has an invalid path, waypoint or status") }
        try agent?.validate(id)
        if agent?.plan.traveler == true && (walkClip != nil || idleClip != nil) {
            throw SceneError.invalidEntity(id, reason: "the built-in traveler has its own gait; clear both clips")
        }
        for name in [walkClip, idleClip].compactMap({ $0 }) {
            try assets.validateClips([AnimationKey(tick: 0, clip: name)], on: actor)
        }
    }
}

extension Entity {
    var canNavigate: Bool { !collides && parent == nil && !moves }

    /// Why `canNavigate` is false, in words, or nil.
    var navigationFault: String? {
        let plain = "navigate moves a plain root with its visuals under it"
        if let body {
            return "has a \(body.kind.rawValue) body. \(plain); "
                + (body.kind == .dynamic ? "push a dynamic body with impulse or a joint motor instead" : "remove the body, or move a kinematic body with slide")
        }
        if solid == true { return "is solid. \(plain); set solid to false and keep colliders off the actor" }
        if let parent { return "has parent \(parent). navigate places the actor in the world, so it cannot have a parent" }
        if moves { return "has a velocity or spin. navigate sets its motion, so both must be 0" }
        return nil
    }

    func hasNavigatingParent(in entities: [String: Entity], routes: [String: ActorRoute]) -> Bool {
        var id = parent
        while let key = id {
            if routes[key] != nil { return true }
            id = entities[key]?.parent
        }
        return false
    }
}

extension Game {
    @discardableResult public func navigate(_ id: String, to goal: D3, speed: Double = 2.2,
                                            yawOffset: Float = 0, walkClip: String? = nil,
                                            idleClip: String? = nil) throws -> NavigationPath {
        let actor = try navigationActor(id)
        let path = try findPath(from: actor.position, to: goal)
        let route = ActorRoute(path: path, waypoint: 1, status: .moving, speed: speed, yawOffset: yawOffset,
                               walkClip: walkClip, idleClip: idleClip)
        try route.validate(id, in: entities, assets: assets)
        if walkClip != nil || routes[id]?.agent?.walking == true && routes[id]?.walkClip != nil {
            try playAnimation(walkClip, on: id, fadeTicks: 10)
        }
        installRoute(route, on: actor)
        return path
    }

    func navigationActor(_ id: String) throws -> Entity {
        guard avatar?.entity != id else {
            throw SceneError.invalidEntity(id, reason: "is the player's avatar, which the controller moves. Clear the avatar first")
        }
        guard let actor = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist, so it cannot navigate") }
        if let reason = actor.navigationFault { throw SceneError.invalidEntity(id, reason: reason) }
        if let child = subtree(id).dropFirst().first(where: { entities[$0]?.collides == true }) {
            throw SceneError.invalidEntity(id, reason: "has \(child), which is solid or has a body, below it. "
                + "A navigating actor carries only visual children; make \(child) visual-only or unparent it")
        }
        return actor
    }

    func installRoute(_ route: ActorRoute, on actor: Entity) {
        let id = actor.id
        setRoutePose(id, position: route.path.points[0], yaw: actor.yaw)
        if routes[id] == nil { invalidateOcean() }
        else { invalidateOceanFrame() }
        routes[id] = route
    }

    public func stopNavigation(_ id: String) {
        guard let route = routes.removeValue(forKey: id) else { return }
        invalidateOcean()
        if route.status == .moving { finishMotion(id, route) }
    }

    private func finishMotion(_ id: String, _ route: ActorRoute) {
        if route.walkClip != nil || route.idleClip != nil {
            try? playAnimation(route.idleClip, on: id, fadeTicks: 10)
        }
    }

    func advanceRoutes() {
        guard !routes.isEmpty else { return }
        let ids = routes.keys.sorted()
        var crowd = prepareAgents(in: ids)
        for id in ids {
            if activeCutscene?.actors?[id] != nil { continue }
            guard var route = routes[id], route.status == .moving, let actor = entities[id] else { continue }
            var foot = actor.position, yaw = actor.yaw
            let autonomous = route.agent != nil
            var remaining = route.speed * Game.timeStep
            while remaining > 1e-8 && route.waypoint < route.path.points.count {
                let point = route.path.points[route.waypoint], delta = point - foot
                let horizontal = hypot(delta.x, delta.z)
                if horizontal < 0.002 { route.waypoint += 1; continue }
                let distance = min(horizontal, remaining)
                var request = foot + delta * (distance / horizontal)
                if var left = route.agent?.passingLeft,
                   let step = crowd?.steer(id, from: foot, toward: request, passingLeft: &left, in: self) {
                    route.agent?.passingLeft = left
                    guard step != foot else { route.agent?.yielding = true; break }
                    request = step
                }
                guard let reached = walkSegment(from: foot, toward: request) else {
                    if autonomous {
                        // Only the scheduled planner may spend an agent's search budget.
                        route.status = .blocked
                        route.agent?.retryTicks = 0
                        route.agent?.blockage = .obstruction
                        break
                    }
                    // Replan only on an obstruction, with a shorter search
                    // budget than an explicit request. Never teleport through.
                    let goal = route.path.points.last!
                    if let detour = try? findPath(from: foot, to: goal, maxExpanded: 512) {
                        route.path = detour
                        route.waypoint = 1
                    } else { route.status = .blocked }
                    break
                }
                let travel = autonomous ? request - foot : delta
                foot = reached.point
                let heading = atan2f(Float(travel.x), Float(-travel.z)) + route.yawOffset
                yaw = interpolateAngle(yaw, heading, 0.22)
                remaining -= distance
                route.stride += distance
                let spacing = 0.78 + 0.08 * route.speed
                if route.stride >= spacing {
                    route.stride -= spacing
                    let surface = reached.support.flatMap { entities[$0] }.map(surfaceMaterial(of:))
                        ?? terrain?.footing(at: foot) ?? .stone
                    let sample = footstepSounds[surface.rawValue].map { $0[route.steps % $0.count] }
                    let wetness = surface == .water ? 1 : weather(at: foot)?.wetness ?? 0
                    emitFootfall(Footfall(tick: tick + 1, actor: id, point: foot, surface: surface,
                                          left: route.steps.isMultiple(of: 2), landing: false,
                                          force: min(1.1, 0.38 + Float(route.speed) * 0.1),
                                          wetness: wetness, sound: sample, support: reached.support),
                                 travel: D3(travel.x, 0, travel.z) * (route.speed / (autonomous ? distance : horizontal)))
                    route.steps += 1
                }
                if distance >= horizontal && (!autonomous || (request - point).norm < 0.002) { route.waypoint += 1 }
                if autonomous { crowd?.move(id, to: foot) }
            }
            if route.waypoint == route.path.points.count { route.status = .arrived }
            setRoutePose(id, position: foot, yaw: yaw)
            routes[id] = route
            if !autonomous && route.status != .moving { finishMotion(id, route) }
        }
        if let crowd { updateAgentMotion(crowd) }
    }
}
