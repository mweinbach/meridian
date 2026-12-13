import Foundation

extension Game {
    public var activeCutscene: Cutscene? { playback.flatMap { cutscenes[$0.name] } }

    public var cutsceneStatus: CutsceneStatus? {
        guard let playback, let shot = activeCutscene else { return nil }
        let caption = shot.cues?.first { $0.caption != nil && $0.active(at: playback.tick) }?.caption
        return CutsceneStatus(name: playback.name, tick: playback.tick, duration: shot.duration,
                              paused: playback.paused, skippable: shot.skippable ?? true, caption: caption)
    }

    public func setCutscene(_ cutscene: Cutscene?, named name: String) throws {
        if let cutscene {
            guard cutscenes.count < 256 || cutscenes[name] != nil else { throw SceneError.invalidSnapshot }
            try cutscene.validate(name: name, entities: entities, assets: assets, lights: environment.lights.count)
        } else if mission?.steps.contains(where: { $0.cutscene == name }) == true ||
                    triggers.values.contains(where: { $0.enter?.cutscene == name || $0.exit?.cutscene == name }) {
            throw SceneError.invalidAsset(name)
        }
        if playback?.name == name { stopCutscene() }
        let old = cutscenes[name]
        if old?.actors?.keys != cutscene?.actors?.keys || old?.clips?.keys != cutscene?.clips?.keys ||
            old?.reaches?.keys != cutscene?.reaches?.keys || old?.tracks != cutscene?.tracks ||
            old?.poses?.keys != cutscene?.poses?.keys { invalidateOcean() }
        cutscenes[name] = cutscene
    }

    public func playCutscene(_ name: String, at tick: Int = 0) throws {
        guard let shot = cutscenes[name] else { throw SceneError.missingAsset(name) }
        guard (0..<shot.duration).contains(tick) else { throw SceneError.invalidSnapshot }
        beginPlayback(name, at: tick)
    }

    /// Missions and trigger bindings have already validated their shot references.
    func beginPlayback(_ name: String, at tick: Int = 0) {
        let old = activeCutscene
        playback = CutscenePlayback(name: name, tick: tick, paused: false)
        placeCostumes(after: old, before: activeCutscene)
        soundRevision &+= 1
    }

    public func seekCutscene(to tick: Int) throws {
        guard let shot = activeCutscene, (0..<shot.duration).contains(tick) else { throw SceneError.invalidSnapshot }
        if playback?.tick != tick {
            playback?.tick = tick
            placeCostumes(after: shot, before: nil)
        }
        soundRevision &+= 1
    }

    public func pauseCutscene(_ paused: Bool = true) { playback?.paused = paused }

    public func stopCutscene() {
        let old = activeCutscene
        playback = nil
        placeCostumes(after: old, before: nil)
    }

    private func placeCostumes(after old: Cutscene?, before new: Cutscene?) {
        var staged = Set<String>()
        for shot in [old, new].compactMap({ $0 }) {
            if let actors = shot.actors { staged.formUnion(actors.keys) }
            if let clips = shot.clips { staged.formUnion(clips.keys) }
            if let reaches = shot.reaches { staged.formUnion(reaches.keys) }
            if let tracks = shot.tracks { staged.formUnion(tracks.movedEntities) }
            if let poses = shot.poses { staged.formUnion(poses.keys) }
        }
        if !staged.isEmpty { placeCostumes(on: staged) }
    }

    private func placeCostumes(on staged: Set<String>) {
        func affected(_ id: String) -> Bool {
            var ancestor: String? = id
            while let key = ancestor {
                if staged.contains(key) { return true }
                ancestor = entities[key]?.parent
            }
            return false
        }
        for id in clothMotion.keys.filter(affected) {
            guard let entity = presentedEntity(id) else { continue }
            clothMotion[id]?.placeAfterCut(entity)
        }
        for id in garments.motion.keys.filter(affected) {
            guard let entity = presentedEntity(id) else { continue }
            garments.motion[id]?.placeAfterCut(entity)
        }
        for id in groomMotion.keys.filter(affected) { groomMotion[id]?.placeAfterCut() }
    }

    @discardableResult public func skipCutscene() -> Bool {
        guard let shot = activeCutscene, shot.skippable != false else { return false }
        stopCutscene()
        return true
    }

    func advanceCutscene() {
        guard let current = playback, let shot = activeCutscene, !current.paused else { return }
        if current.tick + 1 >= shot.duration { stopCutscene(); return }
        playback?.tick += 1
        if let actors = shot.actors {
            var jumps = Set<String>()
            for (id, keys) in actors {
                let next = keys.segment(at: current.tick + 1).0
                if next.tick == current.tick + 1, keys.segment(at: current.tick).0.interpolation == .cut {
                    jumps.insert(id)
                }
            }
            if !jumps.isEmpty { placeCostumes(on: jumps) }
        }
        if let tracks = shot.tracks {
            // A constant key is a cut: settle cloth and hair at the new pose.
            let jumps = Set(tracks.compactMap { track -> String? in
                guard let id = track.movesEntity, let curve = track.channels.first else { return nil }
                let i = curve.segment(containing: Double(current.tick + 1))
                return curve.keys[i].tick == Double(current.tick + 1) && i > 0 && curve.keys[i - 1].shape == .constant ? id : nil
            })
            if !jumps.isEmpty { placeCostumes(on: jumps) }
        }
    }

    /// Resolve staging through parents and joint attachments. Gameplay queries
    /// continue to use worldEntity, independent of temporary visual blocking.
    public func presentedEntity(_ id: String) -> Entity? {
        guard let entity = entities[id] else { return nil }
        // Property tracks can move an ancestor, so take the posed path for them.
        let tracked = activeCutscene?.tracks?.animatesEntities == true
            || animations.values.contains { $0.tracks.animatesEntities } || posesNeedPresentation
        if !tracked && entity.parent == nil && avatar?.entity != id && activeCutscene?.actors?[id] == nil { return entity }
        if !tracked && avatar == nil && activeCutscene?.actors == nil && activeCutscene?.clips == nil
            && activeCutscene?.reaches == nil {
            return worldEntity(id)
        }
        return entity.resolved(in: entities, models: assets.models, clock: poseClock)
    }

    /// Both rendering and spatial audio use this eye. The gameplay camera is
    /// left alone, including first-person look, third-person spring arm and FOV.
    public var viewCamera: Camera {
        guard let shot = activeCutscene, let playback else { return camera }
        return sequenceCamera(shot, at: playback.tick)
    }

    func sequenceCamera(_ shot: Cutscene, at tick: Int) -> Camera {
        var eye = keyedCamera(shot, at: tick)
        if let tracks = shot.tracks { tracks.apply(to: &eye, at: Double(tick)) }
        return eye
    }

    func keyedCamera(_ shot: Cutscene, at tick: Int) -> Camera {
        let (a, b, t) = shot.cameras.segment(at: tick)
        var eye = a.camera(in: self)
        if t == 0 { return eye }
        let end = b.camera(in: self)
        eye.position += (end.position - eye.position) * Double(t)
        eye.yaw = interpolateAngle(eye.yaw, end.yaw, t)
        eye.pitch += (end.pitch - eye.pitch) * t
        eye.fovY += (end.fovY - eye.fovY) * t
        if var lens = eye.lens, let other = end.lens {
            // Rack focus in diopters. Linear distance would spend most of
            // the shot near infinity and snap through the foreground.
            let startPower = 1 / (lens.focusDistance ?? 5), endPower = 1 / (other.focusDistance ?? 5)
            lens.focusDistance = min(1e9, max(0.01, 1 / (startPower * (1 - t) + endPower * t)))
            lens.fStop += (other.fStop - lens.fStop) * t
            let gate = lens.sensorHeightMM ?? 24
            lens.sensorHeightMM = gate + ((other.sensorHeightMM ?? 24) - gate) * t
            if lens.shadowRadius != nil || other.shadowRadius != nil {
                let radius = lens.shadowRadius ?? environment.shadowRadius ?? 60
                let destination = other.shadowRadius ?? environment.shadowRadius ?? 60
                lens.shadowRadius = radius + (destination - radius) * t
            }
            eye.lens = lens
        }
        if let target = a.target, b.target == target, let subject = presentedEntity(target) {
            let from = a.aimOffset ?? .zero, to = b.aimOffset ?? .zero
            eye.aim(at: subject.position + from + (to - from) * Double(t),
                    autofocus: a.lens?.focusDistance == nil && b.lens?.focusDistance == nil)
        }
        return eye
    }

    public var currentEnvironment: SceneEnvironment {
        let sky = authoredEnvironment
        return sky.weatherSystem?.applying(to: sky, tick: tick, water: surfaceWater) ?? sky
    }

    var authoredEnvironment: SceneEnvironment {
        var sky = environment
        if let cycle = environment.cycle, cycle.duration > 0, !cycle.keys.isEmpty {
            sky = sky.applying(cycle.keys.segment(at: tick % cycle.duration, loop: cycle.duration))
        }
        for loop in orderedLoops { loop.tracks.apply(to: &sky, at: loop.time(at: Double(tick))) }
        if let playback, let keys = activeCutscene?.sky {
            sky = sky.applying(keys.segment(at: playback.tick))
        }
        if let playback, let tracks = activeCutscene?.tracks { tracks.apply(to: &sky, at: Double(playback.tick)) }
        return sky
    }
}
