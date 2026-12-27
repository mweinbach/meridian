#if os(macOS)
import Foundation
import Meridian

/// Frames at a display rate laid over the 60 Hz tick clock. A frame starts
/// on the nearest whole tick, so the playhead and director keys can reach it.
struct FrameRate: Hashable, Sendable {
    static let choices = PictureRate.choices
    var pictureRate: PictureRate
    var fps: Int {
        get { pictureRate.numerator }
        set { pictureRate = PictureRate(newValue) }
    }

    init(fps: Int) { pictureRate = PictureRate(fps) }
    init(_ rate: PictureRate) { pictureRate = rate }

    var grid: EditFrameGrid { EditFrameGrid(pictureRate) }
    var ticksPerFrame: Double { pictureRate.ticksPerFrame }
    func frame(_ tick: Double) -> Double { tick * Double(pictureRate.numerator) / Double(60 * pictureRate.denominator) }
    func tick(frame: Double) -> Double { (frame * Double(60 * pictureRate.denominator) / Double(pictureRate.numerator)).rounded() }
    func snap(_ tick: Double) -> Double { self.tick(frame: frame(tick).rounded()) }
    /// The frame boundary a step away from a tick, for arrow-key stepping.
    func step(_ tick: Double, by frames: Int) -> Double { self.tick(frame: frame(tick).rounded() + Double(frames)) }

    /// HH:MM:SS:FF at this rate. Frames count within the second.
    func timecode(_ tick: Int) -> String {
        return (tick < 0 ? "-" : "") + pictureRate.timecode(grid.display(abs(tick)))
    }
}

/// Horizontal mapping between ticks and points, shared by the ruler, dope sheet and graph.
struct TimeAxis: Equatable, Sendable {
    static let zoomLimits = 0.005...240.0
    /// Tick at x = 0.
    var start: Double
    var ticksPerPoint: Double

    func x(_ tick: Double) -> Double { (tick - start) / ticksPerPoint }
    func tick(_ x: Double) -> Double { start + x * ticksPerPoint }

    /// Keep the tick under `x` in place.
    mutating func zoom(by factor: Double, about x: Double) {
        let anchor = tick(x)
        ticksPerPoint = min(Self.zoomLimits.upperBound, max(Self.zoomLimits.lowerBound, ticksPerPoint / factor))
        start = anchor - x * ticksPerPoint
    }

    mutating func pan(by dx: Double) { start -= dx * ticksPerPoint }

    /// Show a tick range with a small margin either side.
    static func fitting(_ low: Double, _ high: Double, width: Double, margin: Double = 18) -> TimeAxis {
        let span = max(high - low, 1), usable = max(width - 2 * margin, 1)
        let scale = min(zoomLimits.upperBound, max(zoomLimits.lowerBound, span / usable))
        return TimeAxis(start: low - margin * scale, ticksPerPoint: scale)
    }

    /// Ruler marks: whole frames on a 1-2-5 ladder at least `spacing` points apart.
    func marks(width: Double, rate: FrameRate, spacing: Double = 56) -> [RulerMark] {
        let pointsPerFrame = rate.ticksPerFrame / ticksPerPoint
        var step = 1
        for candidate in [1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000, 50000, 100000, 200000, 500000] {
            step = candidate
            if Double(candidate) * pointsPerFrame >= spacing { break }
        }
        let minor = step >= 5 ? step / 5 : step
        let first = Int((rate.frame(tick(0)) / Double(minor)).rounded(.down)) * minor
        let last = Int((rate.frame(tick(width)) / Double(minor)).rounded(.up)) * minor
        guard last >= first, (last - first) / minor < 4000 else { return [] }
        return stride(from: first, through: last, by: minor).map { frame in
            RulerMark(frame: frame, tick: rate.tick(frame: Double(frame)), major: frame % step == 0)
        }
    }
}

struct RulerMark: Equatable {
    let frame: Int
    let tick: Double
    let major: Bool
}

/// Time and value to view points for the graph editor; y grows downwards.
struct GraphMapping: Equatable, Sendable {
    var time: TimeAxis
    /// Value at the bottom edge.
    var low: Double
    var valuesPerPoint: Double
    var height: Double

    func point(_ tick: Double, _ value: Double) -> CGPoint {
        CGPoint(x: time.x(tick), y: height - (value - low) / valuesPerPoint)
    }

    func location(_ p: CGPoint) -> (tick: Double, value: Double) {
        (time.tick(Double(p.x)), low + (height - Double(p.y)) * valuesPerPoint)
    }

    mutating func zoomValues(by factor: Double, about y: Double) {
        let anchor = low + (height - y) * valuesPerPoint
        valuesPerPoint = min(1e14, max(1e-9, valuesPerPoint / factor))
        low = anchor - (height - y) * valuesPerPoint
    }

    mutating func pan(dx: Double, dy: Double) {
        time.pan(by: dx)
        low += dy * valuesPerPoint
    }

    /// Fit points (tick, value) into a view with a margin. A flat set gets a unit span.
    static func framing(_ points: [(Double, Double)], width: Double, height: Double, margin: Double = 24) -> GraphMapping {
        let ticks = points.map(\.0), values = points.map(\.1)
        let t0 = ticks.min() ?? 0, t1 = ticks.max() ?? 60
        var v0 = values.min() ?? -1, v1 = values.max() ?? 1
        if v1 - v0 < 1e-9 { v0 -= 1; v1 += 1 }
        let usable = max(height - 2 * margin, 1)
        let scale = (v1 - v0) / usable
        return GraphMapping(time: .fitting(t0, t1, width: width, margin: margin), low: v0 - margin * scale,
                            valuesPerPoint: scale, height: height)
    }
}

/// Map a channel's values into -1...1 for the normalized graph view.
struct ChannelRange: Equatable, Sendable {
    var low, high: Double

    init(_ values: [Double]) {
        low = values.min() ?? 0
        high = values.max() ?? 0
    }

    private var mid: Double { (low + high) / 2 }
    private var half: Double { max((high - low) / 2, 1e-9) }
    func normalize(_ v: Double) -> Double { high - low < 1e-12 ? 0 : (v - mid) / half }
    func denormalize(_ n: Double) -> Double { high - low < 1e-12 ? low + n : mid + n * half }
    /// A value change in normalized units, back in channel units.
    func scale(_ dn: Double) -> Double { high - low < 1e-12 ? dn : dn * half }
}

enum Picking {
    /// The closest candidate within `radius` points.
    static func nearest<T>(_ candidates: [(T, CGPoint)], to point: CGPoint, within radius: Double = 6) -> T? {
        var best: (T, Double)?
        for (item, p) in candidates {
            let d = hypot(Double(p.x - point.x), Double(p.y - point.y))
            if d <= radius && d < (best?.1 ?? .infinity) { best = (item, d) }
        }
        return best?.0
    }

    /// Every candidate inside a rectangle given by two corners.
    static func inside<T>(_ candidates: [(T, CGPoint)], from a: CGPoint, to b: CGPoint) -> [T] {
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        return candidates.filter { rect.insetBy(dx: -0.5, dy: -0.5).contains($0.1) }.map(\.0)
    }
}
#endif
