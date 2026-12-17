import Foundation

/// One `bakeMotion` call: simulate from the current state in a fork and
/// write what happened as ordinary keys. Rigid bodies become position and
/// rotation tracks; a ragdoll becomes a pose clip on its actor's skeleton.
public struct MotionBake: Sendable {
    /// Where the transform tracks go.
    public var place: TrackPlace
    /// Sequence or loop tick where the take starts.
    public var at: Int
    /// Ticks to simulate; the take holds `ticks + 1` samples.
    public var ticks: Int
    /// Rigid bodies to bake. Nil bakes every dynamic body that is not part of a ragdoll.
    public var bodies: [String]?
    /// Actor whose ragdoll becomes a pose clip.
    public var ragdoll: String?
    /// Name of the pose clip. Default `<actor>.baked`.
    public var clip: String?
    public var fit: KeyFit
    public var tolerance: PoseTolerance
    /// Take the bodies out of the simulation so the keys can drive them and
    /// the take replays exactly. A baked ragdoll is removed and its clip keyed
    /// on the actor at `at`.
    public var release: Bool

    public init(place: TrackPlace, at: Int = 0, ticks: Int, bodies: [String]? = nil, ragdoll: String? = nil,
                clip: String? = nil, fit: KeyFit = KeyFit(), tolerance: PoseTolerance = PoseTolerance(), release: Bool = true) {
        self.place = place
        self.at = at
        self.ticks = ticks
        self.bodies = bodies
        self.ragdoll = ragdoll
        self.clip = clip
        self.fit = fit
        self.tolerance = tolerance
        self.release = release
    }
}

/// What a bake wrote.
public struct BakedMotion: Codable, Equatable, Sendable {
    public var tracks: [GeneratedTrack]
    public var clip: String?
    public var clipKeys: Int?
    public var released: [String]
    public var ticks: Int
    /// Body joints between baked bodies, removed on release because the keys carry their motion.
    public var removedJoints: [String]?
}

extension Game {
    /// Run the deterministic simulation for `ticks` in a fork of this game and
    /// store the motion as keys. This game is not stepped. Nothing is stored
    /// unless everything validates.
    @discardableResult
    public func bakeMotion(_ request: MotionBake) throws -> BakedMotion {
        guard (1...36_000).contains(request.ticks) else { throw RecipeError("ticks must be 1...36000") }
        guard request.at >= 0 else { throw RecipeError("at must not be negative") }
        guard request.tolerance.isValid else { throw RecipeError("Tolerances must be 0...1") }
        guard request.fit.mode != .tick || request.fit.resolvedStep == 1 else { throw RecipeError("A bake samples whole ticks; leave fit.step at 1") }
        if let actor = request.ragdoll, ragdolls[actor] == nil { throw RecipeError("\(actor) has no ragdoll") }
        let boneBodies = Set(ragdolls.values.flatMap { $0.bones.map(\.body) })
        let ids = try request.bodies ?? entities.keys.sorted().filter {
            entities[$0]?.body?.kind == .dynamic && !boneBodies.contains($0)
        }
        for id in ids {
            guard let entity = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist, so it cannot be baked") }
            if entity.deformable != nil { throw RecipeError("\(id) is deformable; record it with bakeCache instead") }
            guard entity.body?.kind == .dynamic else { throw RecipeError("\(id) is not a dynamic body") }
            guard entity.parent == nil else { throw RecipeError("\(id) has a parent; bake top-level bodies") }
            guard !boneBodies.contains(id) else { throw RecipeError("\(id) is a ragdoll bone; bake the ragdoll instead") }
        }
        // Joints between baked bodies (or to the world or a fixed body) become part of the keys.
        let held = mechanisms.joints.filter { ids.contains($0.value.a) || $0.value.b.map(ids.contains) == true }
        for (name, joint) in held {
            for end in [joint.a, joint.b].compactMap({ $0 }) where !ids.contains(end) {
                guard entities[end]?.body?.kind != .dynamic else {
                    throw RecipeError("Joint \(name) also holds \(end); bake \(end) too, or remove the joint")
                }
            }
        }
        guard !ids.isEmpty || request.ragdoll != nil else { throw RecipeError("Nothing to bake: no dynamic bodies and no ragdoll") }
        if !ids.isEmpty && !request.release {
            throw RecipeError("Transform tracks cannot drive a simulated body; bake bodies with release: true")
        }
        if request.ragdoll != nil, request.release, case .loop = request.place {
            throw RecipeError("A released ragdoll's clip is keyed in a sequence; give sequence")
        }

        // Record in a fork so this game stays where it was.
        let fork = try self.fork()
        var rows: [String: (position: [[Double]], rotation: [[Double]])] = [:]
        var actorRows: (position: [[Double]], rotation: [[Double]]) = ([], [])
        var scene: GLTFScene?, joints: [Int] = [], samples: [JointSamples] = []
        if let actor = request.ragdoll, let model = fork.entities[actor].flatMap({ fork.assets.models[$0.mesh] })?.scene,
           let rig = model.rig {
            scene = model
            joints = rig.links.indices.filter { rig.links[$0].name != nil }
            samples = Array(repeating: JointSamples(), count: joints.count)
        }
        func record(_ e: Entity, into row: inout (position: [[Double]], rotation: [[Double]])) {
            let b = Basis(e)
            row.position.append([e.position.x, e.position.y, e.position.z])
            row.rotation.append(TrackRotation(columns: b.x, b.y, b.z).normalized.angles(continuing: row.rotation.last))
        }
        for k in 0...request.ticks {
            for id in ids {
                guard let e = fork.entities[id] else { throw RecipeError("\(id) left the scene at tick \(k)") }
                record(e, into: &rows[id, default: ([], [])])
            }
            if let actor = request.ragdoll, let scene {
                var clock = try fork.evaluationClock(sequence: nil, tick: nil)
                clock.fraction = 0
                let (entity, _, local) = try fork.evaluatedPose(actor, clock: clock)
                record(entity, into: &actorRows)
                for (n, i) in joints.enumerated() {
                    let node = scene.rig!.links[i].node
                    samples[n].append(rest: scene.poses[node], posed: local[node])
                }
            }
            if k < request.ticks { fork.step() }
        }

        // Build tracks for the destination.
        var list: [PropertyTrack], shot: Cutscene?, loop: SceneLoop?
        switch request.place {
        case .sequence(let name):
            guard var found = cutscenes[name] else { throw SceneError.missingAsset(name) }
            found.duration = max(found.duration, request.at + request.ticks)
            shot = found
            list = found.tracks ?? []
        case .loop(let name, let duration):
            loop = animations[name] ?? SceneLoop(duration: duration ?? (request.at + request.ticks), tracks: [])
            guard request.at + request.ticks <= loop!.duration else { throw RecipeError("The take runs past loop \(name)'s duration") }
            list = loop!.tracks
        }
        let ticks = (0...request.ticks).map { Double(request.at + $0) }
        var report = BakedMotion(tracks: [], released: [], ticks: request.ticks)
        func write(_ id: String, _ path: String, _ values: [[Double]], kind: PropertyKind) throws {
            var fit = request.fit
            fit.step = 1
            let (curves, error) = try KeyFitting.fit(values, ticks: ticks, kind: kind, fit)
            let target = AnimationTarget.entity(id)
            var track = list.first { $0.target == target && $0.path == path }
                ?? PropertyTrack(target: target, path: path, channels: curves.map { _ in Curve(keys: []) })
            for c in track.channels.indices {
                var kept = track.channels[c].keys.filter { $0.tick < ticks.first! || $0.tick > ticks.last! }
                kept.append(contentsOf: curves[c].keys)
                kept.sort { $0.tick < $1.tick }
                track.channels[c].keys = kept
            }
            if let i = list.firstIndex(where: { $0.target == target && $0.path == path }) { list[i] = track } else { list.append(track) }
            report.tracks.append(GeneratedTrack(target: "\(target)", path: path, keys: curves.map(\.keys.count),
                                                samples: ticks.count, maxError: error))
        }
        for id in ids {
            try write(id, "position", rows[id]!.position, kind: .vector)
            try write(id, "rotation", rows[id]!.rotation, kind: .rotation)
        }
        var pose: PoseClip?
        if let actor = request.ragdoll, let scene {
            if actorRows.position.contains(where: { $0 != actorRows.position[0] }) {
                try write(actor, "position", actorRows.position, kind: .vector)
            }
            if actorRows.rotation.contains(where: { $0 != actorRows.rotation[0] }) {
                try write(actor, "rotation", actorRows.rotation, kind: .rotation)
            }
            var made = PoseClip(model: entities[actor]!.mesh, duration: Double(request.ticks), loop: false)
            for (n, i) in joints.enumerated() {
                let (r, t, s) = try samples[n].curves(request.tolerance, start: 0)
                guard r != nil || t != nil || s != nil else { continue }
                made.joints.append(JointCurves(joint: scene.rig!.links[i].name!, rotation: r, translation: t, scale: s))
            }
            pose = made
            report.clip = request.clip ?? "\(actor).baked"
            report.clipKeys = made.joints.reduce(0) { $0 + ($1.rotation?.first?.keys.count ?? 0) + ($1.translation?.first?.keys.count ?? 0) }
        }
        return try storeBake(request, report: report, list: list, shot: shot, loop: loop, pose: pose, ids: ids,
                             joints: held.keys.sorted())
    }

    /// Store a recorded take: release bodies, then the clip and the tracks,
    /// putting everything back if any step is refused.
    private func storeBake(_ request: MotionBake, report: BakedMotion, list: [PropertyTrack], shot: Cutscene?,
                           loop: SceneLoop?, pose: PoseClip?, ids: [String], joints: [String]) throws -> BakedMotion {
        var report = report
        let saved = ids.map { entities[$0]! }
        let savedJoints = joints.map { ($0, mechanisms.joints[$0]!) }
        let savedClip = report.clip.flatMap { poseClips[$0] }
        do {
            if request.release {
                // The keys now carry what the joints did.
                for name in joints { try setBodyJoint(nil, named: name) }
                if !joints.isEmpty { report.removedJoints = joints }
                for id in ids {
                    var e = entities[id]!
                    e.body = nil
                    e.solid = nil
                    try upsert(e)
                    report.released.append(id)
                }
            }
            if let pose, let name = report.clip { try setPoseClip(pose, named: name) }
            switch request.place {
            case .sequence(let name):
                var updated = shot!
                updated.tracks = list
                if let actor = request.ragdoll, request.release, let name = report.clip {
                    var keys = updated.clips?[actor] ?? []
                    keys.removeAll { $0.tick >= request.at && $0.tick <= request.at + request.ticks }
                    keys.append(AnimationKey(tick: request.at, clip: name, loop: false))
                    keys.sort { $0.tick < $1.tick }
                    updated.clips = (updated.clips ?? [:]).merging([actor: keys]) { $1 }
                }
                try setCutscene(updated, named: name)
            case .loop(let name, _):
                var updated = loop!
                updated.tracks = list
                try setLoop(updated, named: name)
            }
        } catch {
            for e in saved { try? upsert(e) }
            for (name, joint) in savedJoints where mechanisms.joints[name] == nil { try? setBodyJoint(joint, named: name) }
            if let name = report.clip { try? setPoseClip(savedClip, named: name) }
            throw error
        }
        if let actor = request.ragdoll, request.release {
            removeRagdoll(actor)
            report.released.append(actor)
        }
        return report
    }
}
