import CoreGraphics
import Foundation
import Meridian

/// Where keys sit in the dope sheet. Row 0 starts below the ruler.
struct DopeLayout {
    static let rowHeight = 22.0
    static let ruler = 26.0
    let rows: [TimelineRow]
    let axis: TimeAxis
    var scroll = 0.0

    func y(row i: Int) -> Double { Self.ruler + Double(i) * Self.rowHeight - scroll + Self.rowHeight / 2 }

    func row(at y: Double) -> Int? {
        let i = Int(((y - Self.ruler + scroll) / Self.rowHeight).rounded(.down))
        return y >= Self.ruler && rows.indices.contains(i) ? i : nil
    }

    /// One diamond per row and tick; a summary diamond stands for every lane key at its tick.
    func diamonds(_ doc: TimelineDocument) -> [(refs: Set<KeyRef>, point: CGPoint)] {
        rows.indices.flatMap { i in
            rows[i].ticks.map { tick in
                let refs = Set(rows[i].lanes.filter { doc.ticks(in: $0).contains(tick) }.map { KeyRef(lane: $0, tick: tick) })
                return (refs, CGPoint(x: axis.x(tick), y: y(row: i)))
            }
        }
    }

    /// Height that fits every row, for clamping the vertical scroll.
    var contentHeight: Double { Double(rows.count) * Self.rowHeight }
}

enum GraphHit: Hashable {
    case key(KeyRef)
    case handle(KeyRef, HandleSide)
}

/// Curves, keys and handles of the shown channels in graph-view points.
struct GraphLayout {
    struct Channel {
        let lane: KeyLane
        let curve: Curve
        let range: ChannelRange
    }

    let channels: [Channel]
    let mapping: GraphMapping
    let normalized: Bool

    init(_ doc: TimelineDocument, lanes: [KeyLane], mapping: GraphMapping, normalized: Bool) {
        channels = lanes.compactMap { lane in
            guard let curve = doc.curve(lane), !curve.keys.isEmpty else { return nil }
            return Channel(lane: lane, curve: curve, range: ChannelRange(Self.extent(curve)))
        }
        self.mapping = mapping
        self.normalized = normalized
    }

    /// Key values plus handle ends, so a normalized curve's overshoot stays in view.
    static func extent(_ curve: Curve) -> [Double] {
        curve.keys.indices.flatMap { i -> [Double] in
            let key = curve.keys[i]
            guard key.interpolation == .bezier || i > 0 && curve.keys[i - 1].interpolation == .bezier else { return [key.value] }
            let h = curve.handles(at: i)
            return [key.value, key.value + h.in.value, key.value + h.out.value]
        }
    }

    func shown(_ channel: Channel, _ value: Double) -> Double { normalized ? channel.range.normalize(value) : value }
    /// A drag of `dv` view units in a channel's own units.
    func valueDelta(_ channel: Channel, _ dv: Double) -> Double { normalized ? channel.range.scale(dv) : dv }

    func point(_ channel: Channel, _ tick: Double, _ value: Double) -> CGPoint { mapping.point(tick, shown(channel, value)) }

    /// Keys and the handles of selected bezier keys, for hit testing and drawing.
    func targets(selected: Set<KeyRef>) -> [(GraphHit, CGPoint)] {
        var result = [(GraphHit, CGPoint)]()
        for channel in channels {
            for (i, key) in channel.curve.keys.enumerated() {
                let ref = KeyRef(lane: channel.lane, tick: key.tick)
                if selected.contains(ref) {
                    for (side, end) in handleEnds(channel, i) { result.append((.handle(ref, side), end)) }
                }
                result.append((.key(ref), point(channel, key.tick, key.value)))
            }
        }
        return result
    }

    /// Handle ends on the sides that shape a bezier segment.
    func handleEnds(_ channel: Channel, _ i: Int) -> [(HandleSide, CGPoint)] {
        let keys = channel.curve.keys, key = keys[i], h = channel.curve.handles(at: i)
        var ends = [(HandleSide, CGPoint)]()
        if i > 0 && keys[i - 1].interpolation == .bezier {
            ends.append((.incoming, point(channel, key.tick + h.in.ticks, key.value + h.in.value)))
        }
        if i < keys.count - 1 && key.interpolation == .bezier {
            ends.append((.outgoing, point(channel, key.tick + h.out.ticks, key.value + h.out.value)))
        }
        return ends
    }

    /// The curve sampled every couple of points across the view, extrapolation included.
    func polyline(_ channel: Channel, width: Double, step: Double = 2) -> [CGPoint] {
        let count = max(2, Int(width / step) + 1)
        return (0..<count).map { n in
            let x = Double(n) * width / Double(count - 1), t = mapping.time.tick(x)
            return point(channel, t, channel.curve.value(at: t))
        }
    }

    /// The channel whose curve passes nearest `p`, for inserting a key on it.
    func curve(near p: CGPoint, within radius: Double = 6) -> Channel? {
        let t = mapping.time.tick(Double(p.x))
        return Picking.nearest(channels.map { ($0, point($0, t, $0.curve.value(at: t))) }, to: p, within: radius)
    }

    /// Every key and handle end, for framing the view.
    func framePoints(only refs: Set<KeyRef>? = nil) -> [(Double, Double)] {
        channels.flatMap { channel in
            channel.curve.keys.enumerated().flatMap { i, key -> [(Double, Double)] in
                if let refs, !refs.contains(KeyRef(lane: channel.lane, tick: key.tick)) { return [] }
                var points = [(key.tick, shown(channel, key.value))]
                for (_, end) in handleEnds(channel, i) {
                    let at = mapping.location(end)
                    points.append((at.tick, at.value))
                }
                return points
            }
        }
    }
}

extension Cutscene {
    func curve(_ lane: KeyLane) -> Curve? {
        guard case .channel(let target, let path, let c) = lane, let track = track(target, path),
              track.channels.indices.contains(c) else { return nil }
        return track.channels[c]
    }
}

/// Channel colours: axes for vectors and colours, gold for single values.
enum ChannelInk {
    static func index(_ lane: KeyLane, in doc: TimelineDocument) -> Int? {
        guard case .channel(let target, let path, let c) = lane, (doc.track(target, path)?.channels.count ?? 1) > 1 else { return nil }
        return c
    }
}
