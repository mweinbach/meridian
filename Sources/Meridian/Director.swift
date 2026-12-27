import Foundation

extension Game {
    /// The playing sequence. A shot that hides or shows entities adds
    /// visibility tracks after the sequence's own, cached per shot.
    public var activeCutscene: Cutscene? {
        guard let playback, let sequence = cutscenes[playback.name] else { return nil }
        guard sequence.shots?.contains(where: \.changesVisibility) == true else { return sequence }
        let index = shotIndex(in: sequence, playback: playback)
        if let cached = presentedShot, cached.name == playback.name, cached.shot == index { return cached.sequence }
        var staged = sequence
        if let index, let shot = sequence.shots?[index], shot.changesVisibility {
            staged.tracks = (sequence.tracks ?? []) + shot.visibilityTracks
        }
        presentedShot = (playback.name, index, staged)
        return staged
    }

    public var cutsceneStatus: CutsceneStatus? {
        guard let playback, let shot = activeCutscene else { return nil }
        let caption = shot.caption(at: playback.tick)
        return CutsceneStatus(name: playback.name, tick: playback.tick, duration: shot.duration,
                              paused: playback.paused, skippable: shot.skippable ?? true, caption: caption)
    }

    public func setCutscene(_ cutscene: Cutscene?, named name: String) throws {
        if let cutscene {
            guard cutscenes.count < 256 || cutscenes[name] != nil else {
                throw SceneError.invalidSnapshot(reason: "The scene already has 256 cutscenes; remove one or reuse a name")
            }
            try cutscene.validate(name: name, entities: entities, assets: assets, lights: environment.lights.count,
                                  presets: environmentPresets)
            try Self.validateColliderControls(cutscene.tracks ?? [], ragdolls: ragdolls)
            try validateEdits(replacing: name, with: cutscene)
        } else if edits.values.contains(where: { $0.usesSequence(name) }) {
            throw TrackError("An edit uses sequence \(name); remove its clips first")
        } else if mission?.steps.contains(where: { $0.cutscene == name }) == true ||
                    triggers.values.contains(where: { $0.enter?.cutscene == name || $0.exit?.cutscene == name }) ||
                    logic.values.contains(where: { $0.graph.nodes.contains { $0.action?.cutscene == name } }) {
            throw SceneError.invalidAsset(name)
        }
        if playback?.name == name { stopCutscene() }
        let old = cutscenes[name]
        if old?.actors?.keys != cutscene?.actors?.keys || old?.clips?.keys != cutscene?.clips?.keys ||
            old?.reaches?.keys != cutscene?.reaches?.keys || old?.tracks != cutscene?.tracks ||
            old?.poses?.keys != cutscene?.poses?.keys { invalidateOcean() }
        cutscenes[name] = cutscene
        if drivers != nil && old?.poses != cutscene?.poses { rebuildDriverPlan() }
    }

    public func playCutscene(_ name: String, at tick: Int = 0) throws {
        guard let shot = cutscenes[name] else { throw SceneError.missingAsset(name) }
        guard (0..<shot.duration).contains(tick) else {
            throw SceneError.invalidSnapshot(reason: "Cutscene \(name) runs ticks 0..<\(shot.duration); tick \(tick) is outside it")
        }
        beginPlayback(name, at: tick)
    }

    /// Missions and trigger bindings have already validated their shot references.
    func beginPlayback(_ name: String, at tick: Int = 0) {
        let old = activeCutscene
        playback = CutscenePlayback(name: name, tick: tick, paused: false)
        placeKeyedColliders(affecting: (old?.tracks ?? []) + (activeCutscene?.tracks ?? []))
        placeCostumes(after: old, before: activeCutscene)
        soundRevision &+= 1
    }

    public func seekCutscene(to tick: Int) throws {
        guard let shot = activeCutscene else { throw SceneError.invalidSnapshot(reason: "No cutscene is playing, so there is nothing to seek") }
        guard (0..<shot.duration).contains(tick) else {
            throw SceneError.invalidSnapshot(reason: "The playing cutscene runs ticks 0..<\(shot.duration); tick \(tick) is outside it")
        }
        if playback?.tick != tick {
            playback?.tick = tick
            placeKeyedColliders(affecting: shot.tracks ?? [])
            placeCostumes(after: shot, before: nil)
        }
        soundRevision &+= 1
    }

    public func pauseCutscene(_ paused: Bool = true) { playback?.paused = paused }

    public func stopCutscene() {
        let old = activeCutscene
        playback = nil
        placeKeyedColliders(affecting: old?.tracks ?? [])
        placeCostumes(after: old, before: nil)
    }

    private func placeCostumes(after old: Cutscene?, before new: Cutscene?) {
        let staged = [old, new].compactMap { $0 }.reduce(into: Set<String>()) { $0.formUnion($1.stagedEntities) }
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
        // A shot boundary is a cut for everything the sequence stages, with
        // or without a pinned shot: a pin changes the view, never the
        // simulation, so a shot, a clip and a cache of the sequence agree.
        if shot.shots != nil, shot.shotIndex(at: current.tick) != shot.shotIndex(at: current.tick + 1) {
            let staged = shot.stagedEntities
            if !staged.isEmpty { placeCostumes(on: staged) }
        }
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

    /// Resolve staging through parents and joint attachments. Keyed rigid
    /// poses already live in the fixed-step scene. Released curves must leave
    /// the simulated transform intact while visual channels keep playing.
    public func presentedEntity(_ id: String) -> Entity? {
        guard let entity = entities[id] else { return nil }
        // Property tracks and drivers can move an ancestor, so take the posed path for them.
        let driven = hasActiveDrivers && driverPlan.touchesEntities
        let tracked = activeCutscene?.tracks?.animatesEntities == true
            || animations.values.contains { $0.tracks.animatesEntities } || posesNeedPresentation || driven
        if !tracked && entity.parent == nil && avatar?.entity != id && activeCutscene?.actors?[id] == nil { return entity }
        if !tracked && avatar == nil && activeCutscene?.actors == nil && activeCutscene?.clips == nil
            && activeCutscene?.reaches == nil {
            return worldEntity(id)
        }
        return withDriverStage { entity.resolved(in: entities, models: assets.models, clock: poseClock) }
    }

    /// Both rendering and spatial audio use this eye. The gameplay camera is
    /// left alone, including first-person look, third-person spring arm and FOV.
    public var viewCamera: Camera {
        if let staged = driverStage?.camera { return staged }
        if !evaluatingDrivers && driverPlan.touchesCamera {
            return withDriverStage { driverStage?.camera ?? baseViewCamera }
        }
        return baseViewCamera
    }

    private var baseViewCamera: Camera {
        guard let shot = activeCutscene, let playback else { return camera }
        return sequenceCamera(shot, at: playback.tick, pinned: playback.shot, fraction: presentationFraction)
    }

    /// A shot bound to a camera entity looks through it; other ticks use the
    /// sequence's camera keys and camera tracks. The shot's lens comes last.
    func sequenceCamera(_ shot: Cutscene, at tick: Int, pinned: String? = nil, fraction: Double = 0) -> Camera {
        let index = pinned.flatMap { name in shot.shots?.firstIndex { $0.name == name } } ?? shot.shotIndex(at: tick)
        let take = index.map { shot.shots![$0] }
        var eye: Camera
        if let id = take?.camera, let view = cameraView(id) { eye = view }
        else {
            eye = keyedCamera(shot, at: tick, fraction: fraction)
            if let tracks = shot.tracks { tracks.apply(to: &eye, at: Double(tick) + fraction) }
        }
        take?.adjust(&eye)
        return eye
    }

    func keyedCamera(_ shot: Cutscene, at tick: Int, fraction: Double = 0) -> Camera {
        let (a, b, t) = fraction == 0 ? shot.cameras.segment(at: tick) : shot.cameras.segment(at: Double(tick) + fraction)
        var eye = a.camera(in: self)
        if t == 0 { return eye }
        let end = b.camera(in: self)
        eye.position += (end.position - eye.position) * Double(t)
        eye.yaw = interpolateAngle(eye.yaw, end.yaw, t)
        if eye.roll != nil || end.roll != nil {
            eye.roll = interpolateAngle(eye.roll ?? 0, end.roll ?? 0, t)
        }
        eye.pitch += (end.pitch - eye.pitch) * t
        eye.fovY += (end.fovY - eye.fovY) * t
        if eye.pinholeSensorHeightMM != nil || end.pinholeSensorHeightMM != nil {
            let a = eye.pinholeSensorHeightMM ?? CameraRig.defaultSensorHeightMM
            eye.pinholeSensorHeightMM = a + ((end.pinholeSensorHeightMM ?? CameraRig.defaultSensorHeightMM) - a) * t
        }
        if let height = eye.orthographicHeight, let next = end.orthographicHeight {
            eye.orthographicHeight = height + (next - height) * t
        }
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
        if let staged = driverStage?.environment { return staged }
        if !evaluatingDrivers && driverPlan.touchesEnvironment {
            return withDriverStage { driverStage?.environment ?? baseAuthoredEnvironment }
        }
        return baseAuthoredEnvironment
    }

    private var baseAuthoredEnvironment: SceneEnvironment {
        let take = currentShot
        var sky = take?.base(environment, presets: environmentPresets) ?? environment
        if let cycle = sky.cycle, cycle.duration > 0, !cycle.keys.isEmpty {
            sky = sky.applying(cycle.keys.segment(at: tick % cycle.duration, loop: cycle.duration))
        }
        let f = presentationFraction
        for loop in orderedLoops { loop.tracks.apply(to: &sky, at: loop.time(at: Double(tick) + f)) }
        if let playback, let keys = activeCutscene?.sky {
            sky = sky.applying(f == 0 ? keys.segment(at: playback.tick) : keys.segment(at: Double(playback.tick) + f))
        }
        if let playback, let tracks = activeCutscene?.tracks { tracks.apply(to: &sky, at: Double(playback.tick) + f) }
        if let radius = take?.shadowRadius { sky.shadowRadius = radius }
        return sky
    }
}

extension Cutscene {
    /// The caption on screen at a sequence tick.
    public func caption(at tick: Int) -> String? {
        cues?.first { $0.caption != nil && $0.active(at: tick) }?.caption
    }
}
