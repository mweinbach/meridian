import Foundation

/// A number, or one number per channel. One number applies to every channel.
public struct RecipeValues: Codable, Equatable, Sendable {
    public var values: [Double]

    public init(_ values: [Double]) { self.values = values }
    public init(_ value: Double) { values = [value] }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Double.self) { values = [n] } else { values = try c.decode([Double].self) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if values.count == 1 { try c.encode(values[0]) } else { try c.encode(values) }
    }

    /// The value for a channel. A shorter list repeats its last entry.
    public subscript(_ channel: Int) -> Double { values.isEmpty ? 0 : values[min(channel, values.count - 1)] }
}

/// Another track to read from: a target and a path in the same sequence or loop.
public struct RecipeSource: Codable, Equatable, Sendable {
    public var target: String
    public var path: String

    public init(target: String, path: String) {
        self.target = target
        self.path = path
    }
}

/// One subject of a rack focus: whose distance the focus follows from a tick on.
public struct FocusSubject: Codable, Equatable, Sendable {
    public var entity: String
    public var tick: Double

    public init(entity: String, tick: Double) {
        self.entity = entity
        self.tick = tick
    }
}

/// How a recipe's values combine with what the layers below produced.
public enum RecipeBlend: String, Codable, Sendable, CaseIterable { case replace, add, multiply, mix }

/// What a recipe computes. Each kind reads only the fields its documentation lists.
public enum RecipeKind: String, Codable, Sendable, CaseIterable {
    case wave, noise, shake, flicker, spring, bounce, ease, tween, follow, wheel, ramp, path, orbit, turntable, lookAt, frame, focus, handheld
}

public enum WaveShape: String, Codable, Sendable, CaseIterable { case sine, triangle, square, saw, pulse }

/// A recipe that a generator turns into keys. Times are 60 Hz ticks measured
/// on the clock of the sequence or loop being written; durations in seconds
/// are named so. Every field is optional and has a default.
public struct TrackRecipe: Codable, Equatable, Sendable {
    public var kind: RecipeKind
    public var blend: RecipeBlend?
    /// Share of this layer for blend mix, and a gain on add and replace. Default 1.
    public var weight: Double?
    /// Tick where the recipe's own time starts, default the start of the range.
    public var start: Double?
    /// Ticks the recipe lasts where it has an end (tween, ramp), default to the range end.
    public var duration: Double?

    // Waves and noise.
    public var shape: WaveShape?
    public var amplitude, offset: RecipeValues?
    public var frequency, period, phase, duty: Double?
    public var amplitudeEnvelope, frequencyEnvelope: Curve?
    public var seed: UInt64?
    public var octaves: Int?
    public var lacunarity, gain, correlation: Double?

    // Dynamics and tweens.
    public var from, to, target: RecipeValues?
    public var velocity: RecipeValues?
    public var dampingRatio, stiffness, damping, mass: Double?
    public var gravity, restitution, floor, squash: Double?
    public var channel: Int?
    public var halfLife: Double?
    public var easing: String?
    public var source: RecipeSource?
    public var delay, scale: Double?
    public var mirror: Bool?
    public var radius, rate, rampUp, rampDown: Double?

    // Paths, orbits and aiming.
    public var points: [[Double]]?
    public var closed, ground: Bool?
    public var spline: String?
    public var speed, height, bank, maxBank, turns, angle, lag, lead, distance, side, elevation, fovY: Double?
    public var center, at, screen: [Double]?
    public var entity: String?
    public var face: String?
    public var subjects: [FocusSubject]?

    public init(kind: RecipeKind) { self.kind = kind }
}

/// Spread one recipe over several targets: each starts `delay` ticks after
/// the one before, with seeded jitter in time and gain.
public struct RecipeStagger: Codable, Equatable, Sendable {
    public var delay: Double
    public var variation: Double?
    public var seed: UInt64?

    public init(delay: Double, variation: Double? = nil, seed: UInt64? = nil) {
        self.delay = delay
        self.variation = variation
        self.seed = seed
    }
}

/// How samples become keys. Bezier fits cubic segments with handles from the
/// sampled slope, linear keeps straight segments, and tick keeps a key on
/// every sampled tick. The tolerance bounds the error at every sampled tick.
public struct KeyFit: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable { case bezier, linear, tick }
    public var mode: Mode?
    public var tolerance: Double?
    /// Ticks between samples, default 1. Fractions sample between ticks.
    public var step: Double?

    public init(mode: Mode? = nil, tolerance: Double? = nil, step: Double? = nil) {
        self.mode = mode
        self.tolerance = tolerance
        self.step = step
    }

    var resolvedMode: Mode { mode ?? .bezier }
    var resolvedTolerance: Double { tolerance ?? 0.001 }
    var resolvedStep: Double { step ?? 1 }
}

/// What one generated track received.
public struct GeneratedTrack: Codable, Equatable, Sendable {
    public var target: String
    public var path: String
    /// Keys per channel after fitting.
    public var keys: [Int]
    public var samples: Int
    /// Largest difference between a sample and the fitted curve, per channel.
    public var maxError: [Double]
}
