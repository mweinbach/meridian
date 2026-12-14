import Foundation

/// What a recipe may read while it is evaluated: the values of the layers
/// below it, other tracks of the same sequence or loop, entity positions,
/// the terrain and the camera. Built once per generated track.
struct RecipeContext {
    /// Ticks at which the recipe is evaluated, already shifted for staggering.
    let ticks: [Double]
    /// First and last tick of the generated range, not shifted: a staggered
    /// target reaches the range's start later than the others.
    let origin, end: Double
    /// Values of the layers below, one row per tick.
    let base: [[Double]]
    let channels: Int
    let path: String
    let target: AnimationTarget
    /// Another track's values at a tick, or nil when there is no such track.
    let source: (RecipeSource, Double) throws -> [Double]
    /// An entity's position at a tick: its position track if it has one here,
    /// otherwise where it stands.
    let position: (String, Double) -> D3?
    let ground: (Double, Double) -> Double?
    let camera: (Double) -> D3?
    let fovY: Double
    /// Gain from staggering, applied by the generator, and a seed offset.
    let seedOffset: UInt64

    /// The animated target's own position: an entity's, or the camera's.
    func selfPosition(_ t: Double) -> D3? {
        switch target {
        case .entity(let id): position(id, t)
        case .camera: camera(t)
        default: nil
        }
    }

    var dt: Double { 1.0 / 60 }
}

extension TrackRecipe {
    /// Values per tick, one row of `context.channels` numbers each.
    func values(_ context: RecipeContext) throws -> [[Double]] {
        var copy = self
        if let seed { copy.seed = seed &+ context.seedOffset } else if context.seedOffset != 0 { copy.seed = 1 &+ context.seedOffset }
        switch kind {
        case .wave: return copy.waveValues(context.ticks, channels: context.channels, origin: start ?? context.origin)
        case .noise, .shake, .flicker: return copy.noiseValues(context.ticks, channels: context.channels, origin: start ?? context.origin)
        case .spring: return try springValues(context)
        case .bounce: return bounceValues(context)
        case .ease, .tween: return easeValues(context)
        case .follow: return try followValues(context)
        case .wheel: return try wheelValues(context)
        case .ramp: return rampValues(context)
        case .path: return try pathValues(context)
        case .orbit, .turntable: return try orbitValues(context)
        case .lookAt: return try lookValues(context)
        case .frame: return try frameValues(context)
        case .focus: return try focusValues(context)
        case .handheld:
            return copy.handheldValues(context.ticks, channels: context.channels, origin: start ?? context.origin,
                                       angle: context.path == "roll")
        }
    }

    /// Default combination with the layers below: shakes, noise and handheld add,
    /// flicker and a bounce's squash multiply, everything else replaces.
    func resolvedBlend(path: String) -> RecipeBlend {
        if let blend { return blend }
        switch kind {
        case .shake, .noise, .handheld: return .add
        case .flicker: return .multiply
        case .bounce where path == "scale": return .multiply
        default: return .replace
        }
    }

    /// Local time in ticks since the recipe started, never negative.
    func local(_ t: Double, _ context: RecipeContext) -> Double {
        max(0, t - (start ?? context.origin))
    }

    /// Index of the first tick at or after the recipe's start.
    func startIndex(_ context: RecipeContext) -> Int {
        let s = start ?? context.origin
        return context.ticks.firstIndex { $0 >= s } ?? context.ticks.count
    }
}

/// Unknown or unusable recipe input, phrased for an author.
public struct RecipeError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}
