import Foundation

extension Game {
    // Sorted slots, rather than wall time, give identical work after a fork.
    // Each search gets at most 384 expansions and each eye ray at most 200 terrain samples.
    static let agentLimit = 128
    static let searchesPerTick = 2
    static let sightingsPerTick = 8
    static let searchNodes = 384

    func prepareAgents(in ids: [String]) -> AgentCrowd? {
        let agents = ids.filter { routes[$0]?.agent != nil }
        guard !agents.isEmpty else { return nil }
        let period = max(5, (agents.count + Self.sightingsPerTick - 1) / Self.sightingsPerTick)
        let first = (tick % agents.count) * Self.searchesPerTick % agents.count
        var crowd = AgentCrowd(ids: agents)
        for (index, id) in agents.enumerated() {
            guard let actor = entities[id], var route = routes[id], var state = route.agent else { continue }
            crowd.move(id, to: actor.position)
            if activeCutscene?.actors?[id] != nil { continue }
            if tick % period == index % period {
                state.lastSenseTick = tick
                state.observe(visibleTarget(from: actor, offset: route.yawOffset, plan: state.plan))
            }
            let slot = (index + agents.count - first) % agents.count
            let facing = state.decide(for: actor, route: &route, game: self, mayPlan: slot < Self.searchesPerTick)
            route.agent = state
            routes[id] = route
            if let facing {
                let delta = facing - actor.position
                if hypot(delta.x, delta.z) > 0.002 {
                    let yaw = atan2f(Float(delta.x), Float(-delta.z)) + route.yawOffset
                    setRoutePose(id, position: actor.position, yaw: interpolateAngle(actor.yaw, yaw, 0.18))
                }
            }
        }
        return crowd
    }

    private func visibleTarget(from actor: Entity, offset: Float, plan: AgentPlan) -> D3? {
        guard plan.reaction != .ignore else { return nil }
        let feet: D3
        if let id = plan.target {
            guard let other = worldEntity(id), other.hidden != true else { return nil }
            feet = other.position
        } else {
            guard let player else { return nil }
            feet = player.feet
        }
        let delta = feet - actor.position
        guard delta.norm <= plan.sightRange else { return nil }
        let yaw = Double(actor.yaw - offset), horizontal = hypot(delta.x, delta.z)
        let forward = delta.x * sin(yaw) - delta.z * cos(yaw)
        guard plan.fieldOfView == 360 || forward >= horizontal * cos(plan.fieldOfView * .pi / 360) else { return nil }
        let eye = actor.position + D3(0, 1.55, 0), chest = feet + D3(0, 1.35, 0)
        guard eye.inWorld, chest.inWorld else { return nil }
        if let hit = castSegment(from: eye, to: chest), hit.id != plan.target { return nil }
        if terrainEnabled {
            let samples = Int(ceil(horizontal * 2))
            for i in 0..<samples {
                let p = eye + (chest - eye) * (Double(i) / Double(samples))
                if let ground = groundHeight(x: p.x, z: p.z), ground >= p.y { return nil }
            }
        }
        return feet
    }

    func updateAgentMotion(_ crowd: AgentCrowd) {
        for id in crowd.ids where activeCutscene?.actors?[id] == nil {
            guard let route = routes[id], let agent = route.agent else { continue }
            let moving = route.status == .moving && !agent.yielding
            guard moving != agent.walking else { continue }
            routes[id]?.agent?.walking = moving
            if route.walkClip != nil || route.idleClip != nil {
                try? playAnimation(moving ? route.walkClip : route.idleClip, on: id, fadeTicks: 10)
            }
        }
    }
}

private extension AgentState {
    mutating func observe(_ point: D3?) {
        visible = point != nil
        guard let point else { return }
        heard = false
        lastKnown = point
        memoryRemaining = plan.memoryTicks
    }

    /// The first applicable response interrupts the patrol. Its cursor and
    /// dwell clock resume after the stimulus expires, even across a save.
    mutating func select(from foot: D3) -> (action: Action, goal: D3?, face: D3?) {
        if let point = lastKnown {
            let range = (point - foot).norm
            if heard { return (.investigate, range > 0.75 ? point : nil, point) }
            switch plan.reaction {
            case .ignore: break
            case .look: return (.look, nil, point)
            case .follow where visible:
                return (.follow, range > plan.followDistance ? point : nil, point)
            case .follow, .investigate:
                return (.investigate, range > 0.75 ? point : nil, point)
            case .flee: return (.flee, range < plan.sightRange ? point : nil, nil)
            }
        }
        if waitRemaining > 0 {
            waitRemaining -= 1
        } else if !plan.patrol.isEmpty {
            let next = plan.patrol[patrolIndex]
            let gap = next - foot
            if hypot(gap.x, gap.z) > 0.12 || abs(gap.y) > 0.48 { return (.patrol, next, nil) }
            patrolIndex = (patrolIndex + 1) % plan.patrol.count
            // This arrival tick is the first idle tick.
            waitRemaining = max(0, plan.waitTicks - 1)
        }
        return (plan.lookAt == nil ? .wait : .look, nil, plan.lookAt)
    }

    mutating func decide(for actor: Entity, route: inout ActorRoute, game: Game, mayPlan: Bool) -> D3? {
        let foot = actor.position
        if !visible && memoryRemaining == 0 { lastKnown = nil; heard = false }
        if !visible && memoryRemaining > 0 { memoryRemaining -= 1 }
        let next = select(from: foot)
        if action != next.action || (next.goal == nil) != (goal == nil) {
            route.rest(at: foot)
            retryTicks = 0
            stalledTicks = 0
            goal = nil
            blockage = nil
            passingLeft = false
        }
        action = next.action
        stalledTicks = yielding ? stalledTicks + 1 : 0
        yielding = false
        if stalledTicks == 60 {
            route.rest(at: foot, blocked: true)
            blockage = .congestion
            retryTicks = 20
            stalledTicks = 0
        }
        guard let destination = next.goal else { return next.face }
        let moved = goal.map { ($0 - destination).norm > 0.35 } ?? true
        if retryTicks > 0 { retryTicks -= 1 }
        if route.status == .moving && !moved { return nil }
        if !mayPlan || retryTicks > 0 {
            if route.status != .moving { goal = destination }
            return nil
        }
        lastPlanTick = game.tick
        goal = destination
        let endpoint = action == .flee ? game.escape(from: foot, awayFrom: destination) : destination
        do {
            guard let endpoint else { throw NavigationError.unreachable }
            guard (endpoint - foot).norm <= 96 else { throw NavigationError.invalidQuery }
            route.path = try game.findPath(from: foot, to: endpoint, maxExpanded: Game.searchNodes)
        } catch {
            switch error as? NavigationError {
            case .noSupport: blockage = .noSupport
            case .searchLimit: blockage = .searchLimit
            case .invalidQuery: blockage = .outOfRange
            default: blockage = endpoint == nil ? .noEscape : .unreachable
            }
            route.rest(at: foot, blocked: true)
            retryTicks = 60
            return nil
        }
        blockage = nil
        route.waypoint = 1
        route.status = .moving
        retryTicks = 15
        return nil
    }
}

private extension ActorRoute {
    mutating func rest(at point: D3, blocked: Bool = false) {
        path = .rest(at: point)
        status = blocked ? .blocked : .arrived
        waypoint = blocked ? 1 : 2
    }
}

extension Game {
    /// Try the away direction first, then fan out toward the ends of a pier.
    /// Keep partial progress when the full sprint would run off a ledge.
    fileprivate func escape(from foot: D3, awayFrom source: D3) -> D3? {
        let delta = foot - source, heading = atan2(delta.x, -delta.z)
        var best: D3?, gain = 0.1
        for turn in [0.0, 0.25, -0.25, 0.5, -0.5] {
            let angle = heading + turn * .pi
            let step = D3(sin(angle), 0, -cos(angle)) * 0.5
            var end = foot
            for _ in 0..<8 {
                guard let hit = walkSegment(from: end, toward: end + step) else { break }
                end = hit.point
            }
            let improvement = (end - source).norm - delta.norm
            if improvement > gain { best = end; gain = improvement }
            if gain >= 3.99 { break }
        }
        return best
    }
}
