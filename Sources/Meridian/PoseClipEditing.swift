import Foundation

extension JointCurves {
    var channels: [[Curve]] { [rotation, translation, scale].compactMap { $0 } }

    mutating func mapChannels(_ transform: (inout [Curve]) throws -> Void) rethrows {
        if var r = rotation { try transform(&r); rotation = r }
        if var t = translation { try transform(&t); translation = t }
        if var s = scale { try transform(&s); scale = s }
    }
}

extension PoseClip {
    mutating func mapCurves(_ transform: (inout Curve) throws -> Void) rethrows {
        for j in joints.indices { try joints[j].mapChannels { for c in $0.indices { try transform(&$0[c]) } } }
        for m in (morphs ?? []).indices { try transform(&morphs![m].curve) }
    }

    /// Play the clip `factor` times as long, moving keys and handles with it.
    public func retimed(by factor: Double) throws -> PoseClip {
        guard factor.isFinite, factor > 0, (1...Self.maximumTicks).contains(duration * factor) else {
            throw TrackError("Retime factor must be positive and keep the clip within 1...\(Int(Self.maximumTicks)) ticks")
        }
        var clip = self
        let end = (duration * factor).rounded()
        clip.duration = end
        try clip.mapCurves { curve in
            guard curve.retime(-Curve.tickLimit...Curve.tickLimit, scale: factor, pivot: 0) else { throw TrackError("Keys would collide") }
            // Rounding the duration can leave the last key just past the end.
            for k in curve.keys.indices where curve.keys[k].tick > end { curve.keys[k].tick = end }
            guard curve.isValid else { throw TrackError("Keys would collide after rounding the duration") }
        }
        return clip
    }

    /// Keep the ticks in a range and shift them to start at zero. Every
    /// channel gets keys at both ends, so the motion inside is unchanged.
    public func trimmed(from start: Double, through end: Double) throws -> PoseClip {
        guard start.isFinite, end.isFinite, 0 <= start, start < end, end <= duration else {
            throw TrackError("Trim range must lie inside 0...\(duration) and not be empty")
        }
        var clip = self
        clip.duration = end - start
        func cut(_ curve: inout Curve) {
            curve.insertKey(at: start)
            curve.insertKey(at: end)
            curve.keys.removeAll { $0.tick < start || $0.tick > end }
            for k in curve.keys.indices { curve.keys[k].tick -= start }
        }
        for j in clip.joints.indices {
            if var rotation = clip.joints[j].rotation {
                // Orientations are sampled exactly; values at the cut feed squad
                // just like the originals did.
                let a = TrackRotation.sample(rotation, at: start).angles, b = TrackRotation.sample(rotation, at: end).angles
                for c in 0..<3 {
                    rotation[c].insertKey(at: start)
                    rotation[c].insertKey(at: end)
                }
                for c in 0..<3 {
                    rotation[c].keys = rotation[c].keys.filter { $0.tick >= start && $0.tick <= end }
                    if let i = rotation[c].keys.firstIndex(where: { $0.tick == start }) { rotation[c].keys[i].value = a[c] }
                    if let i = rotation[c].keys.firstIndex(where: { $0.tick == end }) { rotation[c].keys[i].value = b[c] }
                    for k in rotation[c].keys.indices { rotation[c].keys[k].tick -= start }
                }
                clip.joints[j].rotation = rotation
            }
            if var t = clip.joints[j].translation { for c in t.indices { cut(&t[c]) }; clip.joints[j].translation = t }
            if var s = clip.joints[j].scale { for c in s.indices { cut(&s[c]) }; clip.joints[j].scale = s }
        }
        for m in (clip.morphs ?? []).indices { cut(&clip.morphs![m].curve) }
        return clip
    }

    /// Make the last frame equal the first so the loop has no pop. Over the
    /// final `blend` ticks the difference is eased in; zero snaps the end key.
    public func loopMatched(blend: Double = 0) throws -> PoseClip {
        guard blend.isFinite, (0..<duration).contains(blend) else { throw TrackError("Blend must be 0..<\(duration) ticks") }
        var clip = self
        let from = duration - blend
        func ease(_ tick: Double) -> Double {
            guard blend > 0 else { return tick >= duration ? 1 : 0 }
            let u = min(1, max(0, (tick - from) / blend))
            return u * u * (3 - 2 * u)
        }
        func match(_ curve: inout Curve) {
            let gap = curve.value(at: 0) - curve.value(at: duration)
            if blend > 0 { curve.insertKey(at: from) }
            curve.insertKey(at: duration)
            for k in curve.keys.indices where curve.keys[k].tick > from || curve.keys[k].tick == duration {
                curve.keys[k].value += gap * ease(curve.keys[k].tick)
            }
        }
        for j in clip.joints.indices {
            if var rotation = clip.joints[j].rotation {
                let q0 = TrackRotation.sample(rotation, at: 0), q1 = TrackRotation.sample(rotation, at: duration)
                let gap = (q1.conjugate * q0.near(q1)).normalized
                for c in 0..<3 {
                    if blend > 0 { rotation[c].insertKey(at: from) }
                    rotation[c].insertKey(at: duration)
                }
                for k in rotation[0].keys.indices where rotation[0].keys[k].tick > from || rotation[0].keys[k].tick == duration {
                    let tick = rotation[0].keys[k].tick
                    let q = TrackRotation(yaw: rotation[0].keys[k].value, pitch: rotation[1].keys[k].value, roll: rotation[2].keys[k].value)
                    let angles = (q * gap.scaled(ease(tick))).normalized.angles
                    for c in 0..<3 { rotation[c].keys[k].value = angles[c] }
                }
                clip.joints[j].rotation = rotation
            }
            if var t = clip.joints[j].translation { for c in t.indices { match(&t[c]) }; clip.joints[j].translation = t }
            if var s = clip.joints[j].scale { for c in s.indices { match(&s[c]) }; clip.joints[j].scale = s }
        }
        for m in (clip.morphs ?? []).indices { match(&clip.morphs![m].curve) }
        return clip
    }
}
