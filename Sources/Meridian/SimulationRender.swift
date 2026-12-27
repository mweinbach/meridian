import Foundation

/// How a render presents the simulation between 60 Hz ticks.
public enum SubTickMode: String, Codable, CaseIterable, Sendable {
    /// The last whole tick at or before the time: the legacy sampling.
    case nearest
    /// Both neighbouring ticks blended; rotations by slerp. Cameras, curves
    /// and animation clips are evaluated at the exact fractional time.
    case blend
    /// As `blend`, but rigid bodies follow their linear and angular
    /// velocities, so a body turning more than half a turn per tick spins the
    /// right way and a fast arc stays curved.
    case velocity
}

/// How a shutter's exposure is weighted over its open interval.
public enum ShutterCurve: String, Codable, CaseIterable, Sendable {
    /// Every instant counts equally: a mechanical rotary shutter.
    case box
    /// Opens linearly, closes linearly; streaks fade at both ends.
    case triangle
    /// Raised cosine; the softest streak ends.
    case cosine

    /// Map a uniform sample in 0..<1 to a time in 0...1 distributed as the curve.
    public func warp(_ u: Double) -> Double {
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        switch self {
        case .box: return u
        case .triangle: return u < 0.5 ? (u / 2).squareRoot() : 1 - ((1 - u) / 2).squareRoot()
        case .cosine:
            // Invert x - sin(2πx)/2π = u; the function is monotonic, so bisect.
            var lo = 0.0, hi = 1.0
            for _ in 0..<48 {
                let x = (lo + hi) / 2
                if x - sin(2 * .pi * x) / (2 * .pi) < u { lo = x } else { hi = x }
            }
            return (lo + hi) / 2
        }
    }
}

/// Exposure times for output frames at an exact rate. Frame `f` opens at
/// `f × 60 / fps` ticks (so 24 fps opens at 0, 2.5, 5, …); a shutter of
/// `degrees` stays open for `degrees / 360` of a frame. Samples are
/// stratified: one time in each of `samples` equal slices of the curve's
/// distribution, jittered by a hash of the frame so a re-rendered frame is
/// identical and neighbouring frames do not share a pattern.
public struct ShutterSampler: Sendable, Equatable {
    public let fps: Int
    public let fpsDenominator: Int
    private var rate: PictureRate { PictureRate(fps, denominator: fpsDenominator) }
    public let degrees: Double
    public let samples: Int
    public let curve: ShutterCurve

    public init(fps: Int, fpsDenominator: Int = 1, degrees: Double, samples: Int, curve: ShutterCurve = .box) {
        self.fps = fps
        self.fpsDenominator = fpsDenominator
        self.degrees = degrees
        self.samples = max(1, samples)
        self.curve = curve
    }

    /// Ticks between frames.
    public var interval: Double { rate.ticksPerFrame }
    public func open(_ frame: Int) -> Double { rate.open(frame) }
    /// Ticks the shutter stays open.
    public var exposure: Double { degrees / 360 * interval }

    /// Sample times, in ticks from the clip's start, for one frame.
    public func times(_ frame: Int, close limit: Double = .infinity) -> [Double] {
        let open = self.open(frame)
        let span = max(0, min(open + exposure, limit) - open)
        guard degrees > 0, samples > 1, span > 0 else { return [open] }
        return (0..<samples).map { i in
            let jitter = Self.unit(UInt64(frame), UInt64(i))
            return open + span * curve.warp((Double(i) + jitter) / Double(samples))
        }
    }

    /// A deterministic uniform number in 0..<1.
    static func unit(_ a: UInt64, _ b: UInt64) -> Double {
        var x = a &* 0x9E37_79B9_7F4A_7C15 ^ (b &+ 0x632B_E59B_D9B4_E019) &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 31
        x = x &* 0x94D0_49BB_1331_11EB
        x ^= x >> 29
        return Double(x >> 11) / Double(1 << 53)
    }
}

/// The clip at any time, in ticks from its first frame.
public protocol SimulationTimeSource: AnyObject {
    /// Clip length in ticks; times run 0...ticks - 1.
    var ticks: Int { get }
    /// The game presented at `time`. It stays valid until the next call.
    func present(at time: Double) throws -> Game
}

/// A clip played from a baked cache. Any frame costs one restore, so frames
/// render in any order and a range can be split across processes.
public final class CachedTimeSource: SimulationTimeSource {
    public let player: SimulationCachePlayer
    public let offset, ticks: Int
    public let mode: SubTickMode
    let pin: String?

    /// `offset` is the cache frame of the clip's first tick. `shot` pins a
    /// shot on every presented frame when the cache holds the whole sequence.
    public init(_ player: SimulationCachePlayer, offset: Int, ticks: Int, mode: SubTickMode, shot: String? = nil) throws {
        guard offset >= 0, ticks > 0 else { throw SimulationCacheError.range("a cached clip needs a positive length") }
        guard offset + ticks <= player.frames else {
            throw SimulationCacheError.range("\(player.url.lastPathComponent) holds \(player.frames) frames; this clip needs "
                + "frames \(offset)...\(offset + ticks - 1). Resume the bake to frame \(offset + ticks).")
        }
        self.player = player
        self.offset = offset
        self.ticks = ticks
        self.mode = mode
        pin = shot == player.manifest.source.shot ? nil : shot
    }

    public func present(at time: Double) throws -> Game {
        let t = Double(offset) + min(max(time, 0), Double(ticks - 1))
        let game = mode == .nearest ? try player.seek(Int(t.rounded(.down)))
            : try player.present(at: t, velocity: mode == .velocity)
        if let pin, game.playback?.shot != pin { try game.pinShot(pin) }
        return game
    }
}

/// A clip simulated as it renders. Times must not go back further than the
/// few ticks it keeps; whole ticks at the front are the live game itself,
/// so `nearest` sampling is exactly the legacy stepped render.
public final class SteppedTimeSource: SimulationTimeSource {
    public let ticks: Int
    public let mode: SubTickMode
    let game: Game
    let keep: Int
    private(set) var at = 0
    private var history: [Int: SimulationColumns] = [:]
    private var record: Bool
    private lazy var view: Game? = try? game.fork()

    /// `game` is positioned at the clip's first tick and steps from there.
    /// `history` keeps encoded states for `keep` ticks back when blending or
    /// when a pass needs the pose one frame earlier.
    public init(_ game: Game, ticks: Int, mode: SubTickMode, history: Bool = false, keep: Int = 8) {
        self.game = game
        self.ticks = ticks
        self.mode = mode
        self.keep = keep
        record = history || mode != .nearest
    }

    func advance(to n: Int) throws {
        while at < n {
            if record && history[at] == nil { history[at] = try game.simulationColumns() }
            game.step(Input())
            at += 1
            history[at - keep - 1] = nil
        }
    }

    func columns(_ n: Int) throws -> SimulationColumns {
        try advance(to: n)
        if let saved = history[n] { return saved }
        guard n == at else {
            throw SimulationCacheError.range("tick \(n) is behind the stepped simulation at \(at); render frames in order or use a cache")
        }
        let now = try game.simulationColumns()
        if record { history[n] = now }
        return now
    }

    public func present(at time: Double) throws -> Game {
        let t = min(max(time, 0), Double(ticks - 1))
        let n = Int(t.rounded(.down)), f = mode == .nearest ? 0 : t - Double(n)
        guard let view else { throw SimulationCacheError.invalid("the stepped scene cannot be copied for presentation") }
        if f == 0 {
            if n >= at {
                try advance(to: n)
                return game
            }
            try view.restoreSimulation(try columns(n))
            view.presentationFraction = 0
            return view
        }
        let a = try columns(n), b = try columns(n + 1)
        try view.restoreSimulation(SimulationBlend.blend(a, b, f, velocity: mode == .velocity), blended: true)
        view.presentationFraction = SimulationBlend.offset(f)
        return view
    }
}
