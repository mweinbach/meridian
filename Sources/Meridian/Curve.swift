import Foundation

/// Shape of the segment leaving a key. Bezier uses this key's out handle and
/// the next key's in handle. An easing preset reshapes a linear segment.
public enum CurveInterpolation: String, Codable, Sendable, CaseIterable {
    case constant, linear, bezier
}

/// Auto modes follow the neighbouring keys, auto-clamped without overshoot.
/// Aligned keeps both handles collinear with the out handle leading, free
/// keeps both as authored and vector points each a third of the way along.
public enum HandleMode: String, Codable, Sendable, CaseIterable {
    case auto, autoClamped, aligned, free, vector
}

/// Evaluation outside the keyed range. A cycle with offset adds the
/// difference between the last and first values on every repeat.
public enum Extrapolation: String, Codable, Sendable, CaseIterable {
    case hold, linear, cycle, cycleOffset, pingPong
}

/// A unit cubic timing function with CSS cubic-bezier semantics. Smooth is
/// exactly smoothstep, matching the director's original smooth keys.
public enum CurveEasing: String, Codable, Sendable, CaseIterable {
    case smooth, easeIn, easeOut, easeInOut, backIn, backOut

    public var controlPoints: (x1: Double, y1: Double, x2: Double, y2: Double) {
        switch self {
        case .smooth: (1.0 / 3, 0, 2.0 / 3, 1)
        case .easeIn: (0.42, 0, 1, 1)
        case .easeOut: (0, 0, 0.58, 1)
        case .easeInOut: (0.42, 0, 0.58, 1)
        case .backIn: (0.36, 0, 0.66, -0.56)
        case .backOut: (0.34, 1.56, 0.64, 1)
        }
    }

    public func callAsFunction(_ u: Double) -> Double {
        let p = controlPoints
        let s = Curve.parameter(x1: p.x1, x2: p.x2, at: u)
        return Curve.bernstein(0, p.y1, p.y2, 1, s)
    }
}

/// Offset from its key in ticks and value units, encoded as [ticks, value].
/// An in handle points back in time and an out handle forward.
public struct CurveHandle: Codable, Equatable, Sendable {
    public var ticks, value: Double

    public init(ticks: Double, value: Double) {
        self.ticks = ticks
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        ticks = try c.decode(Double.self)
        value = try c.decode(Double.self)
        guard c.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "A handle is [ticks, value]")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(ticks)
        try c.encode(value)
    }

    var length: Double { (ticks * ticks + value * value).squareRoot() }
    func scaled(_ s: Double) -> Self { Self(ticks: ticks * s, value: value * s) }
}

public struct CurveKey: Codable, Equatable, Sendable {
    /// 60 Hz ticks. Keys may sit between ticks after a retime.
    public var tick, value: Double
    public var interpolation: CurveInterpolation?
    public var easing: CurveEasing?
    public var handleMode: HandleMode?
    public var inHandle, outHandle: CurveHandle?

    public init(tick: Double, value: Double, interpolation: CurveInterpolation? = nil, easing: CurveEasing? = nil,
                handleMode: HandleMode? = nil, inHandle: CurveHandle? = nil, outHandle: CurveHandle? = nil) {
        self.tick = tick
        self.value = value
        self.interpolation = interpolation
        self.easing = easing
        self.handleMode = handleMode
        self.inHandle = inHandle
        self.outHandle = outHandle
    }

    public var shape: CurveInterpolation { interpolation ?? .bezier }
    public var mode: HandleMode { handleMode ?? .autoClamped }
}

/// One animated channel. Evaluation uses only IEEE arithmetic, square roots
/// and floor, so every platform produces the same bits for the same curve.
public struct Curve: Codable, Equatable, Sendable {
    public static let maximumKeys = 4096
    public static let tickLimit = 1e9, valueLimit = 1e15
    public var keys: [CurveKey]
    public var before, after: Extrapolation?

    public init(keys: [CurveKey], before: Extrapolation? = nil, after: Extrapolation? = nil) {
        self.keys = keys
        self.before = before
        self.after = after
    }

    public init(constant value: Double) { self.init(keys: [CurveKey(tick: 0, value: value)]) }

    public var isValid: Bool { problem == nil }

    /// The first reason this curve can't be evaluated, phrased for an author.
    public var problem: String? {
        guard (1...Self.maximumKeys).contains(keys.count) else { return "needs 1...\(Self.maximumKeys) keys" }
        for (i, key) in keys.enumerated() {
            guard key.tick.isFinite, abs(key.tick) <= Self.tickLimit else { return "key \(i) has an invalid tick" }
            guard key.value.isFinite, abs(key.value) <= Self.valueLimit else { return "key \(i) has an invalid value" }
            if i > 0, key.tick <= keys[i - 1].tick { return "key ticks must increase strictly (key \(i))" }
            if let h = key.inHandle, !(h.ticks.isFinite && h.value.isFinite && h.ticks <= 0 && abs(h.value) <= Self.valueLimit) {
                return "key \(i) in handle must be finite and point back in time"
            }
            if let h = key.outHandle, !(h.ticks.isFinite && h.value.isFinite && h.ticks >= 0 && abs(h.value) <= Self.valueLimit) {
                return "key \(i) out handle must be finite and point forward in time"
            }
            if key.easing != nil && key.interpolation != .linear { return "key \(i) easing needs linear interpolation" }
        }
        return nil
    }

    var period: Double { keys.count > 1 ? keys[keys.count - 1].tick - keys[0].tick : 0 }

    /// Sub-tick times are valid, for motion blur and retimed playback.
    public func value(at tick: Double) -> Double {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if tick < first.tick {
            switch before ?? .hold {
            case .hold: return first.value
            case .linear: return first.value + slope(atEnd: false) * (tick - first.tick)
            default: return wrapped(tick, mode: before ?? .hold)
            }
        }
        if tick > last.tick {
            switch after ?? .hold {
            case .hold: return last.value
            case .linear: return last.value + slope(atEnd: true) * (tick - last.tick)
            default: return wrapped(tick, mode: after ?? .hold)
            }
        }
        return interior(tick)
    }

    /// Fold a time outside the keys back into the keyed range.
    func folded(_ tick: Double, mode: Extrapolation) -> (tick: Double, cycles: Double) {
        let p = period
        guard p > 0, let first = keys.first else { return (keys.first?.tick ?? 0, 0) }
        let offset = tick - first.tick, n = (offset / p).rounded(.down)
        var local = min(p, max(0, offset - n * p))
        if mode == .pingPong && n.truncatingRemainder(dividingBy: 2) != 0 { local = p - local }
        return (first.tick + local, n)
    }

    private func wrapped(_ tick: Double, mode: Extrapolation) -> Double {
        let (local, n) = folded(tick, mode: mode)
        let rise = mode == .cycleOffset ? n * (keys[keys.count - 1].value - keys[0].value) : 0
        return interior(local) + rise
    }

    /// Index of the last key at or before the tick, clamped to the keys.
    func segment(containing tick: Double) -> Int {
        var lo = 0, hi = keys.count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if keys[mid].tick <= tick { lo = mid } else { hi = mid }
        }
        return lo
    }

    private func interior(_ tick: Double) -> Double {
        let i = segment(containing: tick)
        guard i + 1 < keys.count else { return keys[i].value }
        let a = keys[i], b = keys[i + 1]
        switch a.shape {
        case .constant: return a.value
        case .linear:
            var u = (tick - a.tick) / (b.tick - a.tick)
            if let easing = a.easing { u = easing(u) }
            return a.value + (b.value - a.value) * u
        case .bezier:
            let (p1, p2) = controls(i)
            let length = b.tick - a.tick
            let s = Self.parameter(x1: (p1.ticks - a.tick) / length, x2: (p2.ticks - a.tick) / length,
                                   at: (tick - a.tick) / length)
            return Self.bernstein(a.value, p1.value, p2.value, b.value, s)
        }
    }

    /// Absolute inner control points of a Bezier segment.
    func controls(_ i: Int) -> (CurveHandle, CurveHandle) {
        let a = keys[i], b = keys[i + 1]
        let out = handles(at: i).out, back = handles(at: i + 1).in
        return (CurveHandle(ticks: a.tick + out.ticks, value: a.value + out.value),
                CurveHandle(ticks: b.tick + back.ticks, value: b.value + back.value))
    }

    /// Value per tick at the start or end of the keyed range, used by linear
    /// extrapolation. Follows the end handle, the eased line, or zero for a hold.
    func slope(atEnd: Bool) -> Double {
        guard keys.count > 1 else { return 0 }
        let i = atEnd ? keys.count - 2 : 0
        let a = keys[i], b = keys[i + 1]
        let rise = b.value - a.value, run = b.tick - a.tick
        let points: [(Double, Double)]
        switch a.shape {
        case .constant: return 0
        case .linear:
            guard let e = a.easing?.controlPoints else { return rise / run }
            points = [(0, 0), (e.x1, e.y1), (e.x2, e.y2), (1, 1)].map { (a.tick + $0.0 * run, a.value + $0.1 * rise) }
        case .bezier:
            let (p1, p2) = controls(i)
            points = [(a.tick, a.value), (p1.ticks, p1.value), (p2.ticks, p2.value), (b.tick, b.value)]
        }
        // The tangent leaves along the first distinct control point.
        let ordered = atEnd ? points.reversed() : points
        for next in ordered.dropFirst() {
            let dt = next.0 - ordered[0].0, dv = next.1 - ordered[0].1
            if dt != 0 { return dv / dt }
            if dv != 0 { return 0 }
        }
        return 0
    }

    /// Solve a monotonic unit cubic x(s) = u by Newton steps guarded by a
    /// shrinking bracket. The iteration count is fixed by the tolerance alone.
    static func parameter(x1: Double, x2: Double, at u: Double) -> Double {
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        let c = 3 * x1, b = 3 * (x2 - x1) - c, a = 1 - c - b
        var lo = 0.0, hi = 1.0, s = u
        for _ in 0..<64 {
            let x = ((a * s + b) * s + c) * s - u
            if abs(x) < 1e-14 { break }
            if x > 0 { hi = s } else { lo = s }
            let d = (3 * a * s + 2 * b) * s + c
            let next = d > 1e-12 ? s - x / d : -1
            s = next > lo && next < hi ? next : (lo + hi) / 2
            if hi - lo < 1e-15 { break }
        }
        return s
    }

    static func bernstein(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double, _ s: Double) -> Double {
        let r = 1 - s
        return r * r * r * p0 + 3 * r * r * s * p1 + 3 * r * s * s * p2 + s * s * s * p3
    }

    /// Regular samples, for export to formats without these interpolations.
    public func sampled(from start: Double, through end: Double, step: Double) -> [Double] {
        guard step > 0, end >= start, step.isFinite else { return [] }
        let count = Int(((end - start) / step).rounded(.down)) + 1
        return (0..<min(count, 1_000_000)).map { value(at: start + Double($0) * step) }
    }
}
