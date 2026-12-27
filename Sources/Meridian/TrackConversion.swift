import Foundation

extension Interpolation {
    /// Curve keys with the same segment shape as a director key.
    var curve: (CurveInterpolation, CurveEasing?) {
        switch self {
        case .cut: (.constant, nil)
        case .linear: (.linear, nil)
        case .smooth: (.linear, .smooth)
        }
    }
}

/// Unwrap successive angles so numeric interpolation takes the short way,
/// as interpolateAngle does for the director's yaw keys.
func unwrappedAngles(_ angles: [Double]) -> [Double] {
    var result: [Double] = []
    for angle in angles {
        guard let last = result.last else { result.append(angle); continue }
        result.append(last + (angle - last).remainder(dividingBy: 2 * .pi))
    }
    return result
}

extension Cutscene {
    /// Replace an actor's keys with property tracks of the same timing. Yaw
    /// alone becomes a short-way angle track. Any pitch or roll becomes a
    /// rotation track, which now interpolates as an orientation.
    public func convertingActor(_ id: String, base: Entity) throws -> Cutscene {
        guard let keys = actors?[id], !keys.isEmpty else { throw TrackError("Sequence has no actor keys for \(id)") }
        let target = AnimationTarget.entity(id)
        guard tracks?.contains(where: { $0.target == target && $0.movesEntity != nil || $0.label == "\(target).hidden" }) != true else {
            throw TrackError("\(id) already has transform or visibility tracks in this sequence")
        }
        func track(_ path: String, _ values: [[Double]], held: Bool = false) -> PropertyTrack {
            var result = PropertyTrack(target: target, path: path, channels: [])
            result.channels = (0..<values[0].count).map { c in
                Curve(keys: keys.indices.map { i in
                    let (shape, easing) = (keys[i].interpolation ?? .linear).curve
                    return CurveKey(tick: Double(keys[i].tick), value: values[i][c],
                                    interpolation: held ? .constant : shape, easing: held ? nil : easing)
                })
            }
            return result
        }
        var added = [track("position", keys.map { $0.position.channels })]
        let yaws = unwrappedAngles(keys.map { Double($0.yaw ?? base.yaw) })
        if keys.contains(where: { $0.pitch != nil || $0.roll != nil }) {
            added.append(track("rotation", keys.indices.map {
                [yaws[$0], Double(keys[$0].pitch ?? base.pitch ?? 0), Double(keys[$0].roll ?? base.roll ?? 0)]
            }))
        } else if keys.contains(where: { $0.yaw != nil }) {
            added.append(track("yaw", yaws.map { [$0] }))
        }
        if keys.contains(where: { $0.hidden != nil }) {
            added.append(track("hidden", keys.map { [($0.hidden ?? base.hidden) == true ? 1 : 0] }, held: true))
        }
        var shot = self
        shot.actors?[id] = nil
        if shot.actors?.isEmpty == true { shot.actors = nil }
        shot.tracks = (tracks ?? []) + added
        return shot
    }
}

extension Game {
    /// Convert a sequence's actor keys to property tracks and store the result.
    @discardableResult public func convertActorKeys(in sequence: String, actor: String) throws -> Cutscene {
        guard let shot = cutscenes[sequence] else { throw TrackError("No sequence named \(sequence)") }
        guard let base = entities[actor] else { throw TrackError("No entity named \(actor)") }
        let converted = try shot.convertingActor(actor, base: base)
        try setCutscene(converted, named: sequence)
        return converted
    }

    /// Convert camera keys to camera tracks. Free keys without a lens convert
    /// exactly. Anchored, targeted or lensed keys are sampled every `step`
    /// ticks as currently staged, since their motion depends on live subjects.
    @discardableResult public func convertCameraKeys(in sequence: String, step: Int? = nil) throws -> Cutscene {
        guard let shot = cutscenes[sequence] else { throw TrackError("No sequence named \(sequence)") }
        guard shot.tracks?.contains(where: { $0.target == .camera }) != true else {
            throw TrackError("Sequence \(sequence) already has camera tracks")
        }
        let lensed = shot.cameras.filter { $0.lens != nil }.count
        guard lensed == 0 || lensed == shot.cameras.count else {
            throw TrackError("Camera keys in \(sequence) mix lenses and pinholes; give every key a lens first")
        }
        let free = lensed == 0 && shot.cameras.allSatisfy { $0.anchor == nil && $0.target == nil }
        var ticks: [Int], interpolation: [(CurveInterpolation, CurveEasing?)], eyes: [Camera]
        if free {
            ticks = shot.cameras.map(\.tick)
            interpolation = shot.cameras.map { ($0.interpolation ?? .linear).curve }
            eyes = shot.cameras.map { $0.camera(in: self) }
        } else {
            let stride = step ?? max(1, (shot.duration + 4094) / 4095)
            guard stride >= 1, (shot.duration - 1) / stride + 1 <= Curve.maximumKeys else {
                throw TrackError("Sampling \(sequence) every \(stride) ticks needs more than \(Curve.maximumKeys) keys")
            }
            ticks = Array(Swift.stride(from: 0, to: shot.duration, by: stride))
            interpolation = ticks.map { _ in (.linear, nil) }
            var bare = shot
            bare.tracks = shot.tracks?.filter { $0.target != .camera }
            let copy = try fork(suspendingGameplay: true)
            try copy.setCutscene(bare, named: sequence)
            try copy.playCutscene(sequence)
            copy.pauseCutscene()
            eyes = try ticks.map { tick in
                try copy.seekCutscene(to: tick)
                return copy.keyedCamera(bare, at: tick)
            }
        }
        func track(_ path: String, _ values: [[Double]]) -> PropertyTrack {
            PropertyTrack(target: .camera, path: path, channels: (0..<values[0].count).map { c in
                Curve(keys: ticks.indices.map {
                    CurveKey(tick: Double(ticks[$0]), value: values[$0][c], interpolation: interpolation[$0].0,
                             easing: interpolation[$0].1)
                })
            })
        }
        var added = [track("position", eyes.map { $0.position.channels }),
                     track("yaw", unwrappedAngles(eyes.map { Double($0.yaw) }).map { [$0] }),
                     track("pitch", eyes.map { [Double($0.pitch)] }), track("fovY", eyes.map { [Double($0.fovY)] })]
        if eyes.contains(where: { $0.roll != nil }) {
            added.append(track("roll", unwrappedAngles(eyes.map { Double($0.roll ?? 0) }).map { [$0] }))
        }
        if eyes.contains(where: \.isOrthographic) {
            guard eyes.allSatisfy(\.isOrthographic) else {
                throw TrackError("Director keys switch projection. Split the sequence at the cut before converting.")
            }
            added.append(track("orthographicHeight", eyes.map { [Double($0.orthographicHeight!)] }))
        }
        if eyes.contains(where: { $0.pinholeSensorHeightMM != eyes[0].pinholeSensorHeightMM }) {
            added.append(track("pinholeSensorHeightMM", eyes.map { [Double($0.gateHeightMM)] }))
        }
        if lensed > 0 {
            added += [track("lens.fStop", eyes.map { [Double($0.lens?.fStop ?? 64)] }),
                      track("lens.focusDistance", eyes.map { [Double($0.lens?.focusDistance ?? 5)] }),
                      track("lens.sensorHeightMM", eyes.map { [Double($0.lens?.sensorHeightMM ?? 24)] })]
            if eyes.contains(where: { $0.lens?.shadowRadius != nil }) {
                added.append(track("lens.shadowRadius", eyes.map { [Double($0.lens?.shadowRadius ?? environment.shadowRadius ?? 60)] }))
            }
        }
        var converted = shot
        let first = eyes[0]
        converted.cameras = [CameraKey(tick: 0, position: first.position, yaw: first.yaw, pitch: first.pitch,
                                       fovY: first.fovY, roll: first.roll, lens: first.lens, orthographicHeight: first.orthographicHeight,
                                       pinholeSensorHeightMM: first.pinholeSensorHeightMM)]
        converted.tracks = (shot.tracks ?? []) + added
        try setCutscene(converted, named: sequence)
        return converted
    }
}
