import Foundation

/// Interpolation leaving a key. A cut holds until the next key's exact tick.
public enum Interpolation: String, Codable, Sendable, CaseIterable {
    case cut, linear, smooth
}

protocol TimelineKey {
    var tick: Int { get }
    var interpolation: Interpolation? { get }
    var isValid: Bool { get }
}

extension Array where Element: TimelineKey {
    func validTrack(through end: Int) -> Bool {
        !isEmpty && count <= 4096 && first?.tick == 0 && last!.tick <= end
            && allSatisfy(\.isValid) && zip(self, dropFirst()).allSatisfy { $0.tick < $1.tick }
    }

    /// Why `validTrack` is false for the track called `label`, or nil.
    func trackFault(_ label: String, through end: Int) -> String? {
        guard let first, let last else { return "\(label) needs at least one key, the first at tick 0" }
        guard count <= 4096 else { return "\(label) has \(count) keys; use at most 4096" }
        guard first.tick == 0 else { return "\(label) starts at tick \(first.tick); its first key must be at tick 0" }
        guard last.tick <= end else { return "\(label) has a key at tick \(last.tick), after the end at tick \(end)" }
        if let i = firstIndex(where: { !$0.isValid }) { return "\(label) key \(i), at tick \(self[i].tick), has a value out of range" }
        if let i = indices.dropFirst().first(where: { self[$0 - 1].tick >= self[$0].tick }) {
            return "\(label) key \(i) at tick \(self[i].tick) must come after tick \(self[i - 1].tick); keep keys in increasing tick order"
        }
        return nil
    }

    /// Find a segment without scanning every preceding shot on a seek. Looping
    /// tracks can interpolate back to the first key over the unkeyed tail.
    func segment(at tick: Int, loop: Int? = nil, defaultInterpolation: Interpolation = .linear) -> (Element, Element, Float) {
        var lo = 0, hi = count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if self[mid].tick <= tick { lo = mid } else { hi = mid }
        }
        let a = self[lo]
        let interpolation = a.interpolation ?? defaultInterpolation
        if interpolation == .cut || (hi == count && loop == nil) { return (a, a, 0) }
        let b = hi == count ? self[0] : self[hi]
        let end = hi == count ? loop! : b.tick
        let t = Float(tick - a.tick) / Float(end - a.tick)
        return (a, b, interpolation == .smooth ? t * t * (3 - 2 * t) : t)
    }
}

func interpolateAngle(_ a: Float, _ b: Float, _ t: Float) -> Float {
    let circle = 2 * Float.pi
    let start = a.remainder(dividingBy: circle)
    let delta = (b.remainder(dividingBy: circle) - start).remainder(dividingBy: circle)
    return (start + t * delta).remainder(dividingBy: circle)
}

public struct Weather: Codable, Equatable, Sendable {
    /// World-space air velocity in metres per second. Rain and wetness are independent
    /// so a road can remain wet after a storm or a sheltered interior can stay dry.
    public var wind: V3
    public var rain, wetness: Float

    public init(wind: V3 = .zero, rain: Float = 0, wetness: Float = 0) {
        self.wind = wind
        self.rain = rain
        self.wetness = wetness
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(wind: c.decodeIfPresent(V3.self, forKey: .wind) ?? .zero,
                      rain: c.decodeIfPresent(Float.self, forKey: .rain) ?? 0,
                      wetness: c.decodeIfPresent(Float.self, forKey: .wetness) ?? 0)
    }

    var isValid: Bool {
        length(wind) <= 100 && (0...1).contains(rain) && (0...1).contains(wetness)
    }
}

/// A time-of-day key affects the sky and weather without replacing local lights.
public struct SkyKey: Codable, Equatable, Sendable, TimelineKey {
    public var tick: Int
    public var sunDirection, sunColor: V3
    public var fogDensity: Float
    public var weather: Weather?
    public var interpolation: Interpolation?

    public init(tick: Int, sunDirection: V3, sunColor: V3, fogDensity: Float, weather: Weather? = nil,
                interpolation: Interpolation = .linear) {
        self.tick = tick
        self.sunDirection = sunDirection
        self.sunColor = sunColor
        self.fogDensity = fogDensity
        self.weather = weather
        self.interpolation = interpolation
    }

    var isValid: Bool {
        let magnitude = length(sunDirection)
        return magnitude.isFinite && magnitude > 0 && sunColor.validRadiance
            && (0...10).contains(fogDensity) && weather?.isValid != false
    }
}

public struct DayCycle: Codable, Equatable, Sendable {
    public var duration: Int
    public var keys: [SkyKey]

    public init(duration: Int, keys: [SkyKey]) {
        self.duration = duration
        self.keys = keys
    }

    public var isValid: Bool {
        (1...5184000).contains(duration) && keys.validTrack(through: duration - 1)
    }
}

extension SceneEnvironment {
    func applying(_ segment: (SkyKey, SkyKey, Float)) -> Self {
        let (a, b, t) = segment
        var sampled = self
        let start = normalized(a.sunDirection), end = normalized(b.sunDirection)
        // Spherical interpolation keeps the sun moving even when dawn and dusk
        // point in opposite directions. Choose the upper arc at the antipode.
        let cosine = min(1, max(-1, dot(start, end)))
        var tangent = end - start * cosine
        if length(tangent) < 0.00001 {
            let up = abs(start.y) < 0.99 ? V3(0, 1, 0) : V3(1, 0, 0)
            tangent = up - start * dot(start, up)
        }
        let angle = acosf(cosine) * t
        sampled.sunDirection = t == 0 ? start : normalized(start * cosf(angle) + normalized(tangent) * sinf(angle))
        sampled.sunColor = mix(a.sunColor, b.sunColor, t)
        sampled.fogDensity = a.fogDensity + (b.fogDensity - a.fogDensity) * t
        if a.weather != nil || b.weather != nil {
            let from = a.weather ?? weather ?? Weather(), to = b.weather ?? weather ?? Weather()
            sampled.weather = Weather(wind: mix(from.wind, to.wind, t),
                                      rain: from.rain + (to.rain - from.rain) * t,
                                      wetness: from.wetness + (to.wetness - from.wetness) * t)
        }
        return sampled
    }
}
