import Foundation

extension Curve {
    /// A key's effective handles after applying its mode, relative to the key.
    /// Each handle is shortened to its segment's duration, which keeps every
    /// Bezier segment's time monotonic and the curve a function of time.
    public func handles(at index: Int) -> (in: CurveHandle, out: CurveHandle) {
        let key = keys[index]
        let previous = neighbour(of: index, step: -1), next = neighbour(of: index, step: 1)
        let back = previous.map { key.tick - $0.tick }, ahead = next.map { $0.tick - key.tick }
        let spanIn = back ?? ahead ?? 1, spanOut = ahead ?? back ?? 1
        func automatic() -> (CurveHandle, CurveHandle) {
            let s = autoSlope(index, previous: previous, next: next, clamped: key.mode != .auto)
            return (CurveHandle(ticks: -spanIn / 3, value: -s * spanIn / 3), CurveHandle(ticks: spanOut / 3, value: s * spanOut / 3))
        }
        var incoming: CurveHandle, outgoing: CurveHandle
        switch key.mode {
        case .auto, .autoClamped: (incoming, outgoing) = automatic()
        case .vector:
            incoming = previous.map { CurveHandle(ticks: ($0.tick - key.tick) / 3, value: ($0.value - key.value) / 3) }
                ?? CurveHandle(ticks: -spanIn / 3, value: 0)
            outgoing = next.map { CurveHandle(ticks: ($0.tick - key.tick) / 3, value: ($0.value - key.value) / 3) }
                ?? CurveHandle(ticks: spanOut / 3, value: 0)
        case .free:
            let fallback = automatic()
            incoming = key.inHandle ?? fallback.0
            outgoing = key.outHandle ?? fallback.1
        case .aligned:
            let fallback = automatic()
            incoming = key.inHandle ?? fallback.0
            outgoing = key.outHandle ?? fallback.1
            let lengthIn = incoming.length, lengthOut = outgoing.length
            if lengthOut > 0 { incoming = outgoing.scaled(-lengthIn / lengthOut) }
            else if lengthIn > 0 { outgoing = incoming.scaled(0) }
        }
        if let back, -incoming.ticks > back { incoming = incoming.scaled(back / -incoming.ticks) }
        if let ahead, outgoing.ticks > ahead { outgoing = outgoing.scaled(ahead / outgoing.ticks) }
        return (incoming, outgoing)
    }

    /// The adjacent key, or its repeat across a cycle boundary.
    func neighbour(of index: Int, step: Int) -> (tick: Double, value: Double)? {
        let j = index + step
        if keys.indices.contains(j) { return (keys[j].tick, keys[j].value) }
        let mode = step < 0 ? before : after
        guard keys.count > 2, mode == .cycle || mode == .cycleOffset else { return nil }
        let rise = mode == .cycleOffset ? keys[keys.count - 1].value - keys[0].value : 0
        // The last key repeats the first, so the neighbour across the seam
        // is one key in from the far end, shifted by a period.
        let wrapped = step < 0 ? keys[keys.count - 2] : keys[1]
        let sign: Double = step < 0 ? -1 : 1
        return (wrapped.tick + sign * period, wrapped.value + sign * rise)
    }

    private func autoSlope(_ index: Int, previous: (tick: Double, value: Double)?,
                           next: (tick: Double, value: Double)?, clamped: Bool) -> Double {
        let key = keys[index]
        guard let previous, let next else {
            // At an end, continue a linear extrapolation or settle into a hold.
            let side = previous == nil ? before : after
            guard side == .linear, let other = previous ?? next else { return 0 }
            return (other.value - key.value) / (other.tick - key.tick)
        }
        var s = (next.value - previous.value) / (next.tick - previous.tick)
        guard clamped else { return s }
        let rise = key.value - previous.value, fall = next.value - key.value
        if rise * fall <= 0 { return 0 }
        // Keep both handles between the neighbouring values: no overshoot.
        s = min(abs(s), 3 * abs(rise) / (key.tick - previous.tick), 3 * abs(fall) / (next.tick - key.tick))
        return rise > 0 ? s : -s
    }
}
