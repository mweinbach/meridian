#if os(macOS)
import Foundation
import Meridian

enum HandleSide: Hashable { case incoming, outgoing }

/// Graph editor and keying operations on property curves. Rotation channels
/// share key times and segment shapes, so those edits reach all three.
extension Cutscene {
    private func trackIndex(_ lane: KeyLane) -> Int? {
        guard let (target, path) = lane.track else { return nil }
        return tracks?.firstIndex { $0.target == target && $0.path == path }
    }

    private func isRotation(_ lane: KeyLane) -> Bool {
        guard let (target, path) = lane.track else { return false }
        return track(target, path)?.isRotation == true
    }

    /// Change selected curve keys in place, matched by lane and tick.
    func changingKeys(_ refs: Set<KeyRef>, _ change: (inout CurveKey) -> Void) -> Cutscene {
        var shot = self
        for ref in normalized(refs) {
            guard case .channel(_, _, let c) = ref.lane, let i = trackIndex(ref.lane),
                  let k = shot.tracks![i].channels[c].keys.firstIndex(where: { $0.tick == ref.tick }) else { continue }
            change(&shot.tracks![i].channels[c].keys[k])
        }
        return shot
    }

    /// Segment shape. Easing implies a linear segment; toggles stay constant.
    func setting(_ interpolation: CurveInterpolation, easing: CurveEasing? = nil, on refs: Set<KeyRef>) -> Cutscene {
        changingKeys(refs.filter { !isToggle($0.lane) }) { key in
            key.interpolation = easing == nil ? interpolation : .linear
            key.easing = interpolation == .linear ? easing : nil
        }
    }

    func setting(_ mode: HandleMode, on refs: Set<KeyRef>) -> Cutscene {
        var shot = self
        for ref in normalized(refs) {
            guard case .channel(_, _, let c) = ref.lane, let i = trackIndex(ref.lane),
                  let k = shot.tracks![i].channels[c].keys.firstIndex(where: { $0.tick == ref.tick }) else { continue }
            // Keep the visible shape when switching to a mode that stores handles.
            if mode == .aligned || mode == .free { shot.tracks![i].channels[c].freezeHandles(at: k) }
            shot.tracks![i].channels[c].keys[k].handleMode = mode
        }
        return shot
    }

    func setting(before: Extrapolation?, after: Extrapolation?, on lanes: Set<KeyLane>) -> Cutscene {
        var shot = self
        var touched = Set<KeyLane>()
        for lane in lanes {
            guard case .channel(let target, let path, _) = lane, trackIndex(lane) != nil else { continue }
            if isRotation(lane) { touched.formUnion((0..<3).map { .channel(target, path, $0) }) } else { touched.insert(lane) }
        }
        for lane in touched {
            guard case .channel(_, _, let c) = lane, let i = trackIndex(lane) else { continue }
            if let before { shot.tracks![i].channels[c].before = before == .hold ? nil : before }
            if let after { shot.tracks![i].channels[c].after = after == .hold ? nil : after }
        }
        return shot
    }

    private func isToggle(_ lane: KeyLane) -> Bool {
        guard let (target, path) = lane.track else { return false }
        return track(target, path)?.property?.kind == .toggle
    }

    /// Drag keys in time (every channel of a rotation) and value (per lane, in its own units).
    func dragging(_ refs: Set<KeyRef>, by dt: Double, values: [KeyLane: Double]) throws -> (Cutscene, Set<KeyRef>) {
        var shot = self
        if values.values.contains(where: { $0 != 0 }) {
            shot = shot.changingValues(refs, values)
        }
        guard dt != 0 else { return (shot, normalized(refs)) }
        return try shot.moving(refs, by: dt)
    }

    private func changingValues(_ refs: Set<KeyRef>, _ deltas: [KeyLane: Double]) -> Cutscene {
        var shot = self
        for ref in refs {
            guard let dv = deltas[ref.lane], dv != 0, case .channel(_, _, let c) = ref.lane, let i = trackIndex(ref.lane),
                  !isToggle(ref.lane), let k = shot.tracks![i].channels[c].keys.firstIndex(where: { $0.tick == ref.tick })
            else { continue }
            shot.tracks![i].channels[c].keys[k].value += dv
        }
        return shot
    }

    /// Set one key's time and value from numeric fields.
    func settingKey(_ ref: KeyRef, tick: Double, value: Double) throws -> (Cutscene, KeyRef) {
        guard case .channel(_, _, let c) = ref.lane, let i = trackIndex(ref.lane),
              let k = tracks![i].channels[c].keys.firstIndex(where: { $0.tick == ref.tick }) else {
            throw KeyEditError("Select a curve key.")
        }
        var shot = self
        if !isToggle(ref.lane) { shot.tracks![i].channels[c].keys[k].value = value }
        else { shot.tracks![i].channels[c].keys[k].value = value >= 0.5 ? 1 : 0 }
        guard tick != ref.tick else { return (shot, ref) }
        let (moved, _) = try shot.moving([ref], by: tick - ref.tick)
        return (moved, KeyRef(lane: ref.lane, tick: tick))
    }

    /// Place a Bézier handle at an offset from its key. Automatic modes become
    /// aligned, and an aligned partner turns to stay collinear at its own length.
    func settingHandle(_ ref: KeyRef, _ side: HandleSide, to offset: CurveHandle) -> Cutscene {
        guard case .channel(_, _, let c) = ref.lane, let i = trackIndex(ref.lane),
              let k = tracks![i].channels[c].keys.firstIndex(where: { $0.tick == ref.tick }) else { return self }
        var shot = self
        var curve = shot.tracks![i].channels[c]
        let resolved = curve.handles(at: k)
        var handle = offset
        if side == .incoming { handle.ticks = min(0, handle.ticks) } else { handle.ticks = max(0, handle.ticks) }
        switch curve.keys[k].mode {
        case .auto, .autoClamped, .vector:
            curve.keys[k].handleMode = curve.keys[k].mode == .vector ? .free : .aligned
        case .aligned, .free: break
        }
        curve.keys[k].inHandle = curve.keys[k].inHandle ?? resolved.in
        curve.keys[k].outHandle = curve.keys[k].outHandle ?? resolved.out
        if side == .incoming { curve.keys[k].inHandle = handle } else { curve.keys[k].outHandle = handle }
        if curve.keys[k].mode == .aligned {
            let partner = side == .incoming ? resolved.out : resolved.in
            let length = (partner.ticks * partner.ticks + partner.value * partner.value).squareRoot()
            let own = (handle.ticks * handle.ticks + handle.value * handle.value).squareRoot()
            if own > 1e-12 {
                let s = -length / own
                let mirrored = CurveHandle(ticks: handle.ticks * s, value: handle.value * s)
                if side == .incoming { curve.keys[k].outHandle = mirrored } else { curve.keys[k].inHandle = mirrored }
            }
        }
        // A handle shapes a Bezier segment: make the segments it touches curves.
        if side == .outgoing, curve.keys[k].shape != .bezier { curve.keys[k].interpolation = .bezier; curve.keys[k].easing = nil }
        if side == .incoming, k > 0, curve.keys[k - 1].shape != .bezier {
            curve.keys[k - 1].interpolation = .bezier
            curve.keys[k - 1].easing = nil
        }
        shot.tracks![i].channels[c] = curve
        return shot
    }

    /// Add a key on the curve without changing its shape: one channel, or every
    /// channel of a rotation track.
    func insertingKey(on lanes: Set<KeyLane>, at tick: Double) -> (Cutscene, Set<KeyRef>) {
        var shot = self, added = Set<KeyRef>()
        var done = Set<Int>()
        for lane in lanes {
            guard case .channel(let target, let path, let c) = lane, let i = trackIndex(lane) else { continue }
            if isRotation(lane) {
                guard done.insert(i).inserted else { continue }
                shot.tracks![i].insertKeyKeepingPoses(at: tick)
                added.formUnion((0..<3).map { KeyRef(lane: .channel(target, path, $0), tick: tick) })
            } else {
                shot.tracks![i].channels[c].insertKey(at: tick)
                added.insert(KeyRef(lane: lane, tick: tick))
            }
        }
        return (shot, added)
    }

    /// Write values at a tick, creating the track when asked. An existing key
    /// keeps its shape settings; a new key on an existing curve is inserted
    /// shape-preserving first, then given the value.
    func keying(_ target: AnimationTarget, _ path: String, _ values: [Double], at tick: Double) throws -> Cutscene {
        guard let property = AnimationRegistry.property(path, on: target), values.count == property.kind.channels else {
            throw KeyEditError("\(path) can't be keyed on \(TimelineRows.title(target)).")
        }
        var shot = self
        let clamped = values.map { min(property.maximum, max(property.minimum, $0)) }
        if let i = shot.tracks?.firstIndex(where: { $0.target == target && $0.path == path }) {
            if shot.tracks![i].channels.contains(where: { !$0.keys.contains { $0.tick == tick } }) {
                shot.tracks![i].insertKey(at: tick)
            }
            for c in clamped.indices {
                guard let k = shot.tracks![i].channels[c].keys.firstIndex(where: { $0.tick == tick }) else { continue }
                shot.tracks![i].channels[c].keys[k].value = property.kind == .toggle ? (clamped[c] >= 0.5 ? 1 : 0) : clamped[c]
            }
        } else {
            let shape: CurveInterpolation? = property.kind == .toggle ? .constant : nil
            let track = PropertyTrack(target: target, path: path, channels: clamped.map {
                Curve(keys: [CurveKey(tick: tick, value: property.kind == .toggle ? ($0 >= 0.5 ? 1 : 0) : $0, interpolation: shape)])
            })
            shot.tracks = (shot.tracks ?? []) + [track]
        }
        return shot
    }

    /// Remove the key at a tick from every channel of a track, and the track with its last key.
    func unkeying(_ target: AnimationTarget, _ path: String, at tick: Double) -> Cutscene {
        guard let i = tracks?.firstIndex(where: { $0.target == target && $0.path == path }) else { return self }
        var shot = self
        for c in shot.tracks![i].channels.indices { shot.tracks![i].channels[c].keys.removeAll { $0.tick == tick } }
        shot.dropEmptyLanes()
        return shot
    }
}
#endif
