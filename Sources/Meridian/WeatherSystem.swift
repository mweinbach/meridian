import Foundation

/// Adds gusts, cloud shadow, water retention and an optional electrical
/// storm to the wind and rain authored on the scene, day or cutscene track.
public struct WeatherSystem: Codable, Sendable, Equatable {
    public var seed: UInt32
    public var gustSpeed, gustPeriod: Float
    public var soakSeconds, drySeconds: Float
    public var cloudCover, mist: Float
    public var lightning: LightningStorm?

    public init(seed: UInt32 = 1, gustSpeed: Float = 3, gustPeriod: Float = 4.2,
                soakSeconds: Float = 18, drySeconds: Float = 180,
                cloudCover: Float = 0.35, mist: Float = 0.003, lightning: LightningStorm? = nil) {
        self.seed = seed
        self.gustSpeed = gustSpeed
        self.gustPeriod = gustPeriod
        self.soakSeconds = soakSeconds
        self.drySeconds = drySeconds
        self.cloudCover = cloudCover
        self.mist = mist
        self.lightning = lightning
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        seed = try c.decodeIfPresent(UInt32.self, forKey: .seed) ?? seed
        gustSpeed = try c.decodeIfPresent(Float.self, forKey: .gustSpeed) ?? gustSpeed
        gustPeriod = try c.decodeIfPresent(Float.self, forKey: .gustPeriod) ?? gustPeriod
        soakSeconds = try c.decodeIfPresent(Float.self, forKey: .soakSeconds) ?? soakSeconds
        drySeconds = try c.decodeIfPresent(Float.self, forKey: .drySeconds) ?? drySeconds
        cloudCover = try c.decodeIfPresent(Float.self, forKey: .cloudCover) ?? cloudCover
        mist = try c.decodeIfPresent(Float.self, forKey: .mist) ?? mist
        lightning = try c.decodeIfPresent(LightningStorm.self, forKey: .lightning)
    }

    public var isValid: Bool {
        (0...60).contains(gustSpeed) && (0.1...3600).contains(gustPeriod)
            && (0.1...86400).contains(soakSeconds) && (0.1...86400).contains(drySeconds)
            && (0...1).contains(cloudCover) && (0...1).contains(mist) && lightning?.isValid != false
    }

    func gust(tick: Int, wind: V3) -> V3 {
        guard gustSpeed > 0, gustPeriod > 0 else { return .zero }
        let time = Double(tick) / (60 * Double(gustPeriod))
        func phase(_ ratio: Double, _ shift: Int) -> Float {
            let offset = Double((seed >> shift) & 255) / 256
            return Float((time * ratio + offset).truncatingRemainder(dividingBy: 1) * 2 * .pi)
        }
        let pulse = 0.48 + 0.31 * sinf(phase(1, 0)) + 0.15 * sinf(phase(1.79, 8)) + 0.06 * cosf(phase(4.23, 16))
        let horizontal = V3(wind.x, 0, wind.z)
        let along = length(horizontal) > 0.01 ? normalized(horizontal) : V3(1, 0, 0)
        let crosswind = V3(-along.z, 0, along.x)
        let direction = along + crosswind * (0.47 * sinf(phase(0.731, 21))) + V3(0, 0.17 * cosf(phase(1.27, 12)), 0)
        return normalized(direction) * (gustSpeed * pulse * pulse)
    }

    func advance(_ wetness: Double, rain: Float) -> Double {
        let gain = Double(rain) / Double(soakSeconds)
        let loss = Double(1 - rain) / Double(drySeconds)
        return max(0, min(1, wetness + (gain - loss) * Game.timeStep))
    }

    func applying(to base: SceneEnvironment, tick: Int, water: Double) -> SceneEnvironment {
        var sky = base
        var weather = base.weather ?? Weather()
        weather.wind += gust(tick: tick, wind: weather.wind)
        let speed = length(weather.wind)
        if speed > 100 { weather.wind *= 99.999 / speed }
        weather.wetness = max(weather.wetness, Float(water))
        sky.weather = weather
        let cover = cover(rain: weather.rain)
        sky.fogDensity = min(10, sky.fogDensity + mist * (0.28 + 0.72 * weather.rain))
        sky.sunColor *= 1 - 0.54 * cover
        if let source = sky.skyLight {
            sky.skyLight?.intensity = source.intensity * (1 - 0.34 * cover)
            sky.skyLight?.tint *= mix(V3(repeating: 1), V3(0.68, 0.84, 1), cover)
        }
        if let bolt = lightning?.latest(at: tick, seed: seed) {
            let power = bolt.brightness(at: tick)
            if power > 0 {
                let flash = V3(0.58, 0.75, 1)
                sky.lights.append(PointLight(position: bolt.position + D3(0, 90, 0), color: flash,
                                             intensity: power * 186_000, radius: 1600))
                if let source = sky.skyLight {
                    sky.skyLight?.intensity = min(10000, source.intensity * (1 + 1.7 * power))
                } else {
                    let lit = sky.sunColor + flash * (power * 2.1)
                    sky.sunColor = V3(min(lit.x, 65504), min(lit.y, 65504), min(lit.z, 65504))
                }
            }
        }
        return sky
    }

    func cover(rain: Float) -> Float { cloudCover + (1 - cloudCover) * rain * 0.58 }
}

/// Timing is measured on the fixed 60 Hz world clock. The center is a
/// ground contact, and the seeded offsets stay within the requested disk.
public struct LightningStorm: Codable, Sendable, Equatable {
    public var position: D3
    public var firstTick, interval: Int
    public var spread, intensity: Float

    public init(position: D3, firstTick: Int = 360, interval: Int = 1020, spread: Float = 80, intensity: Float = 1) {
        self.position = position
        self.firstTick = firstTick
        self.interval = interval
        self.spread = spread
        self.intensity = intensity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(position: try c.decode(D3.self, forKey: .position))
        firstTick = try c.decodeIfPresent(Int.self, forKey: .firstTick) ?? firstTick
        interval = try c.decodeIfPresent(Int.self, forKey: .interval) ?? interval
        spread = try c.decodeIfPresent(Float.self, forKey: .spread) ?? spread
        intensity = try c.decodeIfPresent(Float.self, forKey: .intensity) ?? intensity
    }

    var isValid: Bool {
        position.inWorld && (0...5184000).contains(firstTick) && (360...5184000).contains(interval)
            && (0...450).contains(spread) && (0...4).contains(intensity)
    }

    func latest(at tick: Int, seed: UInt32) -> LightningStrike? {
        guard tick >= firstTick, interval > 0, intensity > 0 else { return nil }
        let number = (tick - firstTick) / interval
        let key = seed &+ UInt32(truncatingIfNeeded: number) &* 0x9e3779b9
        var rng = SceneryRandom(key)
        let theta = rng.unit() * (2 * Float.pi)
        let radius = number == 0 ? 0 : spread * sqrtf(rng.unit())
        let point = position + D3(Double(cosf(theta) * radius), 0, Double(sinf(theta) * radius))
        return LightningStrike(tick: firstTick + number * interval, position: point, seed: key, intensity: intensity)
    }

    // A new flash can precede the sound of a much more distant strike.
    // Inspect the two arrivals bracketing the retarded time at the listener.
    func audible(at tick: Int, listener: D3, seed: UInt32, soundSpeed: Double = 343) -> LightningStrike? {
        let delay = (position - listener).norm * 60 / soundSpeed
        let spreadTicks = Int(ceil(Double(spread) * 60 / soundSpeed))
        guard delay.isFinite, delay <= Double(tick + spreadTicks) else { return nil }
        let estimate = tick - Int(delay.rounded()) + spreadTicks
        guard let first = latest(at: estimate, seed: seed) else { return nil }
        if first.arrival(at: listener, soundSpeed: soundSpeed) <= tick { return first }
        return latest(at: first.tick - 1, seed: seed)
    }
}

public struct LightningStrike: Codable, Sendable, Equatable {
    public let tick: Int
    public let position: D3
    public let seed: UInt32
    public let intensity: Float

    public func arrival(at listener: D3, soundSpeed: Double = 343) -> Int {
        let delay = (position - listener).norm * 60 / soundSpeed
        guard delay.isFinite, delay >= 0, delay < Double(Int.max - tick) else { return Int.max }
        return tick + Int(delay.rounded())
    }

    public func brightness(at now: Int) -> Float {
        guard now >= tick && now - tick < 36 else { return 0 }
        let t = Float(now - tick)
        return intensity * (0.87 * expf(-t * 0.215) + 0.13 * expf(-t * 0.081))
    }
}

public struct WeatherReport: Encodable, Sendable {
    public let tick: Int
    public let wind, gust: V3
    public let rain, wetness, cloudCover, fogDensity: Float
    public let sheltered: Bool
    public let strike: LightningStrike?
    public let flash: Float
    public let thunderTick: Int?
}

extension Game {
    public var weatherReport: WeatherReport {
        let camera = viewCamera
        let base = authoredEnvironment, sky = currentEnvironment
        let interior = isWeatherSheltered(at: camera.position)
        let w = interior ? Weather() : sky.weather ?? Weather()
        let system = sky.weatherSystem
        let strike = system.flatMap { $0.lightning?.latest(at: tick, seed: $0.seed) }
        let sheltered = interior || castSegment(from: camera.position, to: camera.position + D3(0, 48, 0)) != nil
        let gust = interior ? V3.zero : w.wind - (base.weather?.wind ?? .zero)
        return WeatherReport(tick: tick, wind: w.wind, gust: gust, rain: w.rain, wetness: w.wetness,
                             cloudCover: system?.cover(rain: sky.weather?.rain ?? 0) ?? 0, fogDensity: sky.fogDensity,
                             sheltered: sheltered, strike: strike, flash: strike?.brightness(at: tick) ?? 0,
                             thunderTick: strike?.arrival(at: camera.position, soundSpeed: physics.soundSpeed))
    }
}
