import Foundation

/// Editing operations for a curve editor or an agent. Each keeps the curve
/// valid. Insertion preserves the evaluated shape inside the keyed range.
extension Curve {
    /// Add a key on the existing curve. A Bezier or eased segment is split
    /// exactly, and neighbours whose automatic handles would move are frozen.
    /// Returns the index of the new or existing key at this tick.
    @discardableResult public mutating func insertKey(at tick: Double) -> Int {
        guard tick.isFinite, !keys.isEmpty else { return 0 }
        let i = segment(containing: tick), last = keys.count - 1
        if keys[i].tick == tick { return i }
        let interior = tick > keys[0].tick && tick < keys[last].tick
        if interior && keys[i].shape == .linear && keys[i].easing != nil { convertEasingToHandles(at: i) }
        let old = keys.indices.map(handles(at:))
        let value = value(at: tick)
        if tick < keys[0].tick {
            let linear = before == .linear
            keys.insert(CurveKey(tick: tick, value: value, interpolation: linear ? .linear : keys[0].interpolation,
                                 handleMode: keys[0].handleMode), at: 0)
            freeze(old, moved: { $0 + 1 }, skipping: 0)
            return 0
        }
        if tick > keys[last].tick {
            // A straight segment continues a linear extrapolation exactly.
            if after == .linear { keys[last].interpolation = .linear; keys[last].easing = nil }
            keys.append(CurveKey(tick: tick, value: value, interpolation: keys[last].interpolation,
                                 handleMode: keys[last].handleMode))
            freeze(old, moved: { $0 }, skipping: last + 1)
            return last + 1
        }
        let a = keys[i], b = keys[i + 1]
        var key = CurveKey(tick: tick, value: value, interpolation: a.interpolation, handleMode: a.handleMode)
        var split: (CurveHandle, CurveHandle)?
        if a.shape == .bezier {
            let length = b.tick - a.tick
            let (p1, p2) = controls(i)
            let s = Self.parameter(x1: (p1.ticks - a.tick) / length, x2: (p2.ticks - a.tick) / length,
                                   at: (tick - a.tick) / length)
            func mix(_ u: CurveHandle, _ v: CurveHandle) -> CurveHandle {
                CurveHandle(ticks: u.ticks + (v.ticks - u.ticks) * s, value: u.value + (v.value - u.value) * s)
            }
            // De Casteljau subdivision at the parameter of this tick.
            let p0 = CurveHandle(ticks: a.tick, value: a.value), p3 = CurveHandle(ticks: b.tick, value: b.value)
            let q0 = mix(p0, p1), q1 = mix(p1, p2), q2 = mix(p2, p3), r0 = mix(q0, q1), r1 = mix(q1, q2)
            let point = mix(r0, r1)
            key.value = point.value
            key.handleMode = .aligned
            key.inHandle = CurveHandle(ticks: r0.ticks - tick, value: r0.value - point.value)
            key.outHandle = CurveHandle(ticks: r1.ticks - tick, value: r1.value - point.value)
            split = (CurveHandle(ticks: q0.ticks - a.tick, value: q0.value - a.value),
                     CurveHandle(ticks: q2.ticks - b.tick, value: q2.value - b.value))
        }
        keys.insert(key, at: i + 1)
        freeze(old, moved: { $0 > i ? $0 + 1 : $0 }, skipping: i + 1)
        if let (out, back) = split {
            setHandle(at: i, out: out, resolved: old[i])
            setHandle(at: i + 2, in: back, resolved: old[i + 1])
        }
        return i + 1
    }

    /// Store a key's effective handles and make them independent of its
    /// neighbours. Automatic handles were collinear, so they stay aligned.
    public mutating func freezeHandles(at index: Int) {
        let (incoming, outgoing) = handles(at: index)
        keys[index].inHandle = incoming
        keys[index].outHandle = outgoing
        switch keys[index].mode {
        case .auto, .autoClamped: keys[index].handleMode = .aligned
        case .vector: keys[index].handleMode = .free
        case .aligned, .free: break
        }
    }

    private mutating func setHandle(at index: Int, in incoming: CurveHandle? = nil, out outgoing: CurveHandle? = nil,
                                    resolved: (in: CurveHandle, out: CurveHandle)) {
        let mode = keys[index].mode
        keys[index].inHandle = incoming ?? resolved.in
        keys[index].outHandle = outgoing ?? resolved.out
        if mode == .vector || mode == .free { keys[index].handleMode = .free }
        else if mode != .aligned { keys[index].handleMode = .aligned }
    }

    /// Restore handles that an insertion would otherwise recompute.
    private mutating func freeze(_ old: [(in: CurveHandle, out: CurveHandle)], moved: (Int) -> Int, skipping new: Int) {
        for (j, handles) in old.enumerated() {
            let k = moved(j)
            guard k != new, keys.indices.contains(k) else { continue }
            // An end key's outer handle shaped nothing before the edit.
            let current = self.handles(at: k)
            if (j > 0 && current.in != handles.in) || (j < old.count - 1 && current.out != handles.out) {
                setHandle(at: k, resolved: handles)
            }
        }
    }

    /// Replace a segment's easing preset with Bezier handles of the same shape.
    public mutating func convertEasingToHandles(at index: Int) {
        guard keys.indices.contains(index + 1), let easing = keys[index].easing else { return }
        let a = keys[index], b = keys[index + 1], p = easing.controlPoints
        let run = b.tick - a.tick, rise = b.value - a.value
        freezeHandles(at: index)
        freezeHandles(at: index + 1)
        keys[index].interpolation = .bezier
        keys[index].easing = nil
        keys[index].handleMode = .free
        keys[index].outHandle = CurveHandle(ticks: p.x1 * run, value: p.y1 * rise)
        keys[index + 1].handleMode = .free
        keys[index + 1].inHandle = CurveHandle(ticks: (p.x2 - 1) * run, value: (p.y2 - 1) * rise)
    }

    /// Insert or replace the key at its tick. Returns its index.
    @discardableResult public mutating func setKey(_ key: CurveKey) -> Int {
        let i = segment(containing: key.tick)
        if !keys.isEmpty && keys[i].tick == key.tick { keys[i] = key; return i }
        let at = keys.isEmpty || key.tick < keys[0].tick ? 0 : i + 1
        keys.insert(key, at: at)
        return at
    }

    /// Delete the keys in a closed tick range. A curve keeps at least one key.
    @discardableResult public mutating func removeKeys(in range: ClosedRange<Double>) -> Int {
        let kept = keys.filter { !range.contains($0.tick) }
        guard !kept.isEmpty else { return 0 }
        let removed = keys.count - kept.count
        keys = kept
        return removed
    }

    /// Move and scale the keys in a range about a pivot, with their handles.
    /// Fails without change when keys would cross or the scale isn't positive.
    public mutating func retime(_ range: ClosedRange<Double>, offset: Double = 0, scale: Double = 1,
                                pivot: Double? = nil) -> Bool {
        guard scale > 0, scale.isFinite, offset.isFinite else { return false }
        let origin = pivot ?? range.lowerBound
        var moved = keys
        for i in moved.indices where range.contains(moved[i].tick) {
            moved[i].tick = origin + (moved[i].tick - origin) * scale + offset
            moved[i].inHandle?.ticks *= scale
            moved[i].outHandle?.ticks *= scale
        }
        let candidate = Curve(keys: moved, before: before, after: after)
        guard candidate.isValid else { return false }
        self = candidate
        return true
    }

    /// Replace the curve with linear keys at regular samples.
    public func baked(from start: Double, through end: Double, step: Double) -> Curve? {
        let values = sampled(from: start, through: end, step: step)
        guard !values.isEmpty, values.count <= Self.maximumKeys else { return nil }
        return Curve(keys: values.enumerated().map {
            CurveKey(tick: start + Double($0.offset) * step, value: $0.element, interpolation: .linear)
        }, before: .hold, after: .hold)
    }
}
