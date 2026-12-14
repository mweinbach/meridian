import Foundation

/// A record of what the sweeps did over a run, for finding out which pairs
/// are followed along their turning and where overlap comes from. It is
/// attached only by a measurement: a world without one pays a nil check per
/// followed pair and per touching pair, and nothing it records ever reaches
/// the simulation.
final class SweepProbe {
    /// One pair that was swept along its turning in one slice.
    struct Followed {
        let tick: Int
        let a, b: String
        /// Collider kinds, as `Body.Shape` names them.
        let kindA, kindB: String
        /// Rate of turning of each, in radians per second, and how far
        /// turning alone could carry a point of either in the slice, in
        /// thinnest half-widths of the pair.
        let rateA, rateB, swing: Double
        /// The thinnest half-width in the pair, in metres.
        let thinnest: Double
        /// Fraction of the slice before the two touch; 1 when they do not.
        let fraction: Double
    }

    /// The deepest overlap the narrow phase handed the solver for one pair in one tick.
    struct Overlap {
        let tick: Int
        let a, b: String
        let depth: Double
    }

    var tick = 0
    private(set) var followed: [Followed] = []
    private(set) var overlaps: [Overlap] = []
    /// Overlaps shallower than this are not kept, in metres.
    var shallowest = 0.0003
    private var deepest: [String: Int] = [:]

    func follow(_ a: RigidBody, _ b: RigidBody, duration: Double, fraction: Double) {
        let thinnest = PairScale(a, b).feature
        let swing = (a.motion.angular.norm * a.sweptReach + b.motion.angular.norm * b.sweptReach) * duration
        followed.append(Followed(tick: tick, a: a.id, b: b.id, kindA: Self.kind(a), kindB: Self.kind(b),
                                 rateA: a.motion.angular.norm, rateB: b.motion.angular.norm,
                                 swing: swing / thinnest, thinnest: thinnest, fraction: fraction))
    }

    func touch(_ a: RigidBody, _ b: RigidBody, depth: Double) {
        guard depth >= shallowest else { return }
        let key = "\(tick)|\(a.id)|\(b.id)"
        if let index = deepest[key] {
            if overlaps[index].depth < depth { overlaps[index] = Overlap(tick: tick, a: a.id, b: b.id, depth: depth) }
        } else {
            deepest[key] = overlaps.count
            overlaps.append(Overlap(tick: tick, a: a.id, b: b.id, depth: depth))
        }
    }

    private static func kind(_ body: RigidBody) -> String {
        if body.id.isEmpty { return "terrain" }
        let shape = (body.material.shape ?? .box).rawValue
        return body.inverseMass > 0 || body.owner != nil ? shape : "fixed " + shape
    }
}

/// What a probe saw, counted: the answer to which pairs are followed and
/// whether the overlap a run reports comes after a sweep that stopped one.
public struct SweepReport: Codable, Sendable, Equatable {
    public struct Kind: Codable, Sendable, Equatable {
        /// The two collider kinds, the thinner first, as "capsule on fixed box".
        public var pair: String
        public var slices: Int
        /// Of those, slices the sweep cut short.
        public var stopped: Int
        /// Thinnest half-width of the pair, least and greatest, in metres.
        public var thinnest: [Double]
        /// Fastest turning in the pair: median and greatest, in radians per second.
        public var rate: [Double]
        /// Turning in the slice in thinnest half-widths: median and greatest.
        public var swing: [Double]
    }

    /// Slices in which a pair was followed, distinct pairs, and slices cut short.
    public var followed, pairs, stopped: Int
    public var kinds: [Kind]
    /// Pair-ticks with overlap deeper than `shallowest`, the deepest in
    /// metres, and how many came in the tick of, or the tick after, a sweep
    /// that stopped the same pair.
    public var overlaps: Int
    public var deepest: Double
    public var afterStop: Int
    /// The same counted only over the last five ticks, which is where the
    /// benchmark's penetration figure is taken.
    public var lateOverlaps: Int
    public var lateAfterStop: Int
    public var shallowest: Double
    /// The deepest pairs: names, depth in metres, ticks deeper than
    /// `shallowest`, and whether a stopped sweep came just before the deepest.
    public var worst: [Worst]

    public struct Worst: Codable, Sendable, Equatable {
        public var a, b: String
        public var depth: Double
        public var tick, ticks: Int
        public var afterStop: Bool
    }
}

extension SweepProbe {
    func report(lastTick: Int) -> SweepReport {
        func middle(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
        var groups: [String: [Followed]] = [:]
        var distinct = Set<String>(), stops: [String: [Int]] = [:]
        for item in followed {
            let name = item.kindA <= item.kindB ? "\(item.kindA) on \(item.kindB)" : "\(item.kindB) on \(item.kindA)"
            groups[name, default: []].append(item)
            let pair = item.a + "|" + item.b
            distinct.insert(pair)
            if item.fraction < 1 { stops[pair, default: []].append(item.tick) }
        }
        let kinds = groups.keys.sorted().map { name -> SweepReport.Kind in
            let items = groups[name]!, rates = items.map { max($0.rateA, $0.rateB) }, swings = items.map(\.swing)
            return SweepReport.Kind(pair: name, slices: items.count, stopped: items.filter { $0.fraction < 1 }.count,
                                    thinnest: [items.map(\.thinnest).min()!, items.map(\.thinnest).max()!],
                                    rate: [middle(rates), rates.max()!], swing: [middle(swings), swings.max()!])
        }
        func stopped(_ overlap: Overlap) -> Bool {
            stops[overlap.a + "|" + overlap.b]?.contains { $0 == overlap.tick || $0 == overlap.tick - 1 } ?? false
        }
        var byPair: [String: (deepest: Overlap, ticks: Int)] = [:]
        for overlap in overlaps {
            let pair = overlap.a + "|" + overlap.b
            if let seen = byPair[pair] {
                byPair[pair] = (seen.deepest.depth < overlap.depth ? overlap : seen.deepest, seen.ticks + 1)
            } else { byPair[pair] = (overlap, 1) }
        }
        let worst = byPair.keys.sorted().map { byPair[$0]! }.sorted { $0.deepest.depth > $1.deepest.depth }.prefix(8).map {
            SweepReport.Worst(a: $0.deepest.a, b: $0.deepest.b, depth: $0.deepest.depth, tick: $0.deepest.tick,
                              ticks: $0.ticks, afterStop: stopped($0.deepest))
        }
        let late = overlaps.filter { $0.tick > lastTick - 5 }
        return SweepReport(followed: followed.count, pairs: distinct.count, stopped: followed.filter { $0.fraction < 1 }.count,
                           kinds: kinds, overlaps: overlaps.count, deepest: overlaps.map(\.depth).max() ?? 0,
                           afterStop: overlaps.filter(stopped).count, lateOverlaps: late.count,
                           lateAfterStop: late.filter(stopped).count, shallowest: shallowest, worst: Array(worst))
    }
}
