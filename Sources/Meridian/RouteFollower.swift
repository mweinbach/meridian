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
    var stride = 0.0
    var steps = 0

    func validate(_ id: String, in entities: [String: Entity], assets: Assets) throws {
        guard let actor = entities[id], actor.canNavigate, (0.05...12).contains(speed), yawOffset.isFinite,
              (2...32770).contains(path.points.count), path.points.allSatisfy(\.inWorld),
              (0...1e6).contains(path.distance), (0...32768).contains(path.expanded),
              (1...path.points.count).contains(waypoint), (status == .arrived) == (waypoint == path.points.count),
              (0...2).contains(stride), (0...Int.max / 2).contains(steps)
        else { throw SceneError.invalidEntity(id) }
        for name in [walkClip, idleClip].compactMap({ $0 }) {
            try assets.validateClips([AnimationKey(tick: 0, clip: name)], on: actor)
        }
    }
}

extension Entity {
    var canNavigate: Bool { !collides && parent == nil && !moves }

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
        guard avatar?.entity != id, let actor = entities[id], actor.canNavigate,
              !subtree(id).dropFirst().contains(where: { entities[$0]?.collides == true }) else {
            throw SceneError.invalidEntity(id)
        }
        let path = try findPath(from: actor.position, to: goal)
        let route = ActorRoute(path: path, waypoint: 1, status: .moving, speed: speed, yawOffset: yawOffset,
                               walkClip: walkClip, idleClip: idleClip)
        try route.validate(id, in: entities, assets: assets)
        if let walkClip { try playAnimation(walkClip, on: id, fadeTicks: 10) }
        setRoutePose(id, position: path.points[0], yaw: actor.yaw)
        if routes[id] == nil { invalidateOcean() }
        else { invalidateOceanFrame() }
        routes[id] = route
        return path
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
        for id in routes.keys.sorted() {
            if activeCutscene?.actors?[id] != nil { continue }
            guard var route = routes[id], route.status == .moving, let actor = entities[id] else { continue }
            var foot = actor.position, yaw = actor.yaw
            var remaining = route.speed * Game.timeStep
            while remaining > 1e-8 && route.waypoint < route.path.points.count {
                let point = route.path.points[route.waypoint], delta = point - foot
                let horizontal = hypot(delta.x, delta.z)
                if horizontal < 0.002 { route.waypoint += 1; continue }
                let distance = min(horizontal, remaining)
                let request = foot + delta * (distance / horizontal)
                guard let reached = walkSegment(from: foot, toward: request) else {
                    // Replan only on an obstruction, with a shorter search
                    // budget than an explicit request. Never teleport through.
                    let goal = route.path.points.last!
                    if let detour = try? findPath(from: foot, to: goal, maxExpanded: 512) {
                        route.path = detour
                        route.waypoint = 1
                    } else { route.status = .blocked }
                    break
                }
                foot = reached.point
                let heading = atan2f(Float(delta.x), Float(-delta.z)) + route.yawOffset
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
                                 travel: D3(delta.x, 0, delta.z) * (route.speed / horizontal))
                    route.steps += 1
                }
                if distance >= horizontal { route.waypoint += 1 }
            }
            if route.waypoint == route.path.points.count { route.status = .arrived }
            setRoutePose(id, position: foot, yaw: yaw)
            routes[id] = route
            if route.status != .moving { finishMotion(id, route) }
        }
    }
}
