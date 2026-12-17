import Foundation

/// Where a travel take goes and how finely it is kept.
public struct TravelRequest: Sendable {
    public var entity: String
    public var sequence: String
    /// Sequence tick where the take starts.
    public var at: Int
    /// Name of the pose clip, default `<entity>.travel`.
    public var clip: String?
    public var recipe: TravelRecipe
    public var tolerance: PoseTolerance
    public var fit: KeyFit

    public init(entity: String, sequence: String, at: Int = 0, clip: String? = nil, recipe: TravelRecipe,
                tolerance: PoseTolerance = PoseTolerance(rotation: 0.0005, translation: 0.0002), fit: KeyFit = KeyFit(tolerance: 0.0002)) {
        self.entity = entity
        self.sequence = sequence
        self.at = at
        self.clip = clip
        self.recipe = recipe
        self.tolerance = tolerance
        self.fit = fit
    }
}

extension Game {
    /// Walk a rigged character along a route: plan its footsteps, solve the
    /// body over them, and write the entity's position and rotation tracks
    /// and a pose clip keyed at `at` in the sequence. Measured as it plays back.
    @discardableResult
    public func generateTravel(_ request: TravelRequest) throws -> GeneratedTravel {
        let recipe = request.recipe
        guard request.tolerance.isValid else { throw TrackError("Tolerances must be 0...1") }
        guard request.at >= 0 else { throw TrackError("at must not be negative") }
        guard let entity = entities[request.entity] else {
            throw SceneError.invalidEntity(request.entity, reason: "does not exist, so it cannot travel")
        }
        guard entity.parent == nil else { throw TrackError("\(request.entity) has a parent; travel moves top-level entities") }
        guard let scene = assets.models[entity.mesh]?.scene, scene.rig != nil else { throw TrackError("\(request.entity) has no skinned model") }
        guard var shot = cutscenes[request.sequence] else { throw SceneError.missingAsset(request.sequence) }
        let sx = Double(entity.scale.x)
        guard abs(Double(entity.scale.y) - sx) < 1e-6 * sx, abs(Double(entity.scale.z) - sx) < 1e-6 * sx else {
            throw TrackError("Travel needs a uniformly scaled entity")
        }
        if let sound = recipe.stepSound, assets.sounds[sound] == nil { throw SceneError.missingAsset(sound) }
        try validate(recipe)
        var rig = try ClipRig(scene)
        let body = try TravelBody(rig, joints: recipe.joints, forward: recipe.forward, legs: recipe.legs ?? .auto, bend: recipe.bend)
        let gaits = try TravelGaits(recipe, body: body)
        let scale = sx, l = body.legLength * scale
        let ground = TravelGround(game: self, enabled: recipe.ground ?? true, exclude: request.entity, above: 0.9 * l, below: 1.6 * l,
                                 floor: entity.position.y)
        let start = entity.position
        var points: [D3]
        if let goal = recipe.to {
            do { points = try findPath(from: start, to: D3(goal[0], goal[1], goal[2])).points }
            catch let error as NavigationError { throw TrackError("No route to \(goal): \(error)") }
        } else {
            points = (recipe.points ?? []).map { D3($0[0], $0[1], $0[2]) }
            if let first = points.first, norm((first - start) * D3(1, 0, 1)) > 0.05 { points.insert(start, at: 0) }
            if points.isEmpty { points = [start] }
        }
        if points.count == 1 { points.append(points[0]) }
        let spline = recipe.to == nil && recipe.spline != "linear"
        var lookAt = recipe.lookAt.map { D3($0[0], $0[1], $0[2]) }
        if let other = recipe.lookAtEntity {
            guard let target = entities[other] else { throw SceneError.invalidEntity(other, reason: "does not exist, but lookAtEntity names it") }
            lookAt = target.position
        }
        if recipe.facing == .target, lookAt == nil { throw TrackError("facing: target needs lookAt or lookAtEntity") }
        let planner = TravelPlanner(body: body, gaits: gaits, ground: ground, recipe: recipe, scale: scale)
        let sim = TravelRouteSim(path: RecipePath(points, spline: spline, closed: false), ground: ground, gaits: gaits, recipe: recipe,
                                 modelYaw: headingYaw(body.body.forward), quadruped: body.multi, footRadius: planner.footRadius)
        var root = try sim.run(start: start, yaw: Double(entity.yaw), lookAt: lookAt)
        var plan = planner.plan(&root)
        if let edited = recipe.footsteps {
            plan.steps = try Self.footsteps(edited, legs: body.legs)
            let last = plan.steps.flatMap { $0.map(\.land) }.max() ?? 0
            plan.duration = max(plan.duration, Int(last.rounded(.up)) + Int((recipe.settle ?? 24).rounded()))
            root.extend(to: plan.duration + 1)
            while plan.phase.count <= plan.duration { plan.phase.append(plan.phase.last!); plan.gait.append(plan.gait.last!); plan.motion.append(0) }
        }
        guard plan.duration <= TravelRouteSim.maximumTicks else { throw TrackError("The take runs past \(TravelRouteSim.maximumTicks) ticks") }
        let feet = TravelFeet(body: body, plan: plan, ground: ground, scale: scale, variation: recipe.variation ?? 0, seed: recipe.seed ?? 1)
        // The root rides at the smoothed height of the ground under the feet.
        let heights = (0...plan.duration).map { k in
            D3(body.legs.indices.map { feet.state($0, at: Double(k)).support }.reduce(0, +) / Double(body.legs.count), 0, 0)
        }
        for (k, h) in TravelSolver.smooth(heights, radius: 12).enumerated() { root.position[k].y = h.x }
        let solver = TravelSolver(body: body, feet: feet, plan: plan, root: root, scale: scale, bank: recipe.bank ?? 1, load: recipe.load ?? 0)
        let joints = rig.links.indices.filter { rig.links[$0].name != nil && scene.poses[rig.links[$0].node].matrix == nil }
        var samples = Array(repeating: JointSamples(), count: joints.count)
        for k in 0...plan.duration {
            _ = solver.pose(&rig, tick: k)
            rig.append(to: &samples, joints: joints)
        }
        let name = request.clip ?? "\(request.entity).travel"
        var clip = PoseClip(model: entity.mesh, duration: Double(plan.duration), loop: false)
        for (n, i) in joints.enumerated() {
            let (r, t, s) = try samples[n].curves(request.tolerance, start: 0)
            guard r != nil || t != nil || s != nil else { continue }
            clip.joints.append(JointCurves(joint: rig.links[i].name!, rotation: r, translation: t, scale: s))
        }
        // Root tracks, keyed over the take; keys outside it stay.
        let ticks = (0...plan.duration).map { Double(request.at + $0) }
        var tracks: [GeneratedTrack] = []
        var list = shot.tracks ?? []
        let rows: [(String, [[Double]], PropertyKind)] = [
            ("position", (0...plan.duration).map { [root.position[$0].x, root.position[$0].y, root.position[$0].z] }, .vector),
            ("rotation", (0...plan.duration).map { [root.yaw[$0], 0, 0] }, .rotation)
        ]
        for (path, values, kind) in rows {
            var fit = request.fit
            fit.step = 1
            let (curves, error) = try KeyFitting.fit(values, ticks: ticks, kind: kind, fit)
            let target = AnimationTarget.entity(request.entity)
            var track = list.first { $0.target == target && $0.path == path }
                ?? PropertyTrack(target: target, path: path, channels: curves.map { _ in Curve(keys: []) })
            for c in track.channels.indices {
                var kept = track.channels[c].keys.filter { $0.tick < ticks.first! || $0.tick > ticks.last! }
                kept.append(contentsOf: curves[c].keys)
                kept.sort { $0.tick < $1.tick }
                track.channels[c].keys = kept
            }
            if let i = list.firstIndex(where: { $0.target == target && $0.path == path }) { list[i] = track } else { list.append(track) }
            tracks.append(GeneratedTrack(target: "\(target)", path: path, keys: curves.map(\.keys.count), samples: ticks.count, maxError: error))
        }
        shot.tracks = list
        shot.duration = max(shot.duration, request.at + plan.duration)
        var keys = shot.clips?[request.entity] ?? []
        keys.removeAll { $0.tick >= request.at && $0.tick <= request.at + plan.duration }
        keys.append(AnimationKey(tick: request.at, clip: name, loop: false))
        keys.sort { $0.tick < $1.tick }
        shot.clips = (shot.clips ?? [:]).merging([request.entity: keys]) { $1 }
        if let sound = recipe.stepSound {
            var cues = shot.cues ?? []
            for step in plan.steps.flatMap({ $0.dropFirst() }).sorted(by: { $0.land < $1.land }) {
                cues.append(CutsceneCue(tick: request.at + Int(step.land.rounded()), duration: 12, sound: sound, source: request.entity,
                                        gain: body.multi ? 0.5 : 0.8))
            }
            shot.cues = cues.sorted { $0.tick < $1.tick }
        }
        let savedClip = poseClips[name], savedShot = cutscenes[request.sequence]
        do {
            try setPoseClip(clip, named: name)
            try setCutscene(shot, named: request.sequence)
        } catch {
            try? setPoseClip(savedClip, named: name)
            if let savedShot { try? setCutscene(savedShot, named: request.sequence) }
            throw error
        }
        var report = GeneratedTravel(name: name, duration: Double(plan.duration), distance: 0, seconds: Double(plan.duration) / 60,
                                     joints: clip.joints.count,
                                     keys: clip.joints.reduce(0) { $0 + [$1.rotation, $1.translation, $1.scale].compactMap { $0?.first?.keys.count }.reduce(0, +) },
                                     legs: body.legs.map(\.label), gaits: Self.gaitChanges(plan, root: root),
                                     footsteps: plan.steps.flatMap { $0 }.sorted { ($0.land, $0.leg) < ($1.land, $1.leg) },
                                     footSlide: [], penetration: 0, float: 0, kneeBackwards: 0, limitViolations: 0,
                                     end: [root.position[plan.duration].x, root.position[plan.duration].y, root.position[plan.duration].z],
                                     endYaw: root.yaw[plan.duration], tracks: tracks, roles: body.roles)
        report.distance = zip(root.position, root.position.dropFirst()).prefix(plan.duration).reduce(0) { $0 + norm(($1.1 - $1.0) * D3(1, 0, 1)) }
        try measureTravel(request, body: body, feet: feet, ground: ground, duration: plan.duration, report: &report)
        return report
    }

    /// Where the dominant gait changes along the take. A gait held for less
    /// than a quarter second is the speed wavering at a threshold, inside the
    /// blend, so it does not count as a change.
    static func gaitChanges(_ plan: TravelPlan, root: TravelRoot) -> [TravelGaitChange] {
        var runs: [(tick: Int, gait: String, length: Int)] = []
        for (k, g) in plan.gait.enumerated() where k <= plan.duration && plan.motion[k] > 0 {
            if runs.last?.gait == g.name { runs[runs.count - 1].length += 1 } else { runs.append((k, g.name, 1)) }
        }
        var out: [TravelGaitChange] = []
        let longest = runs.map(\.length).max() ?? 0
        for run in runs where run.length >= min(15, longest) {
            if out.last?.gait != run.gait { out.append(TravelGaitChange(tick: run.tick, gait: run.gait, speed: root.speed[root.at(run.tick)])) }
        }
        return out
    }
}
