import Foundation

/// Target ankle and inclusive project ticks. The foot's position and orientation
/// at landing are the anchor, in model space before in-place playback.
public struct BVHFootLock: Codable, Hashable, Sendable {
    public var foot: String
    public var from, through: Int

    public init(foot: String, from: Int, through: Int) {
        self.foot = foot
        self.from = from
        self.through = through
    }
}

public struct BVHContact: Encodable, Sendable {
    public let interval: BVHFootLock
    /// Peak displacement of the ankle from landing in meters, including
    /// the error introduced by reducing and evaluating the stored curves.
    public let before, after: Double
}

/// A target-side leg, with the analytic two-bone solve used by generated travel.
struct BVHLeg {
    let foot, shin, thigh: Int

    init(_ name: String, rig: ClipRig, scene: GLTFScene) throws {
        guard let foot = rig.byName[name] else { throw TrackError("Unknown target foot '\(name)'") }
        func above(_ i: Int) throws -> Int {
            var j = rig.links[i].parent
            while j >= 0 {
                if rig.links[j].name != nil, norm(rig.position(j) - rig.position(i)) > 1e-6 { return j }
                j = rig.links[j].parent
            }
            throw TrackError("Foot '\(name)' needs a thigh and shin above it")
        }
        let shin = try above(foot), thigh = try above(shin)
        for i in [thigh, shin, foot] where scene.poses[rig.links[i].node].matrix != nil {
            throw TrackError("Cannot lock '\(name)' through a fixed-matrix joint")
        }
        self.foot = foot
        self.shin = shin
        self.thigh = thigh
    }

    var joints: [Int] { [thigh, shin, foot] }
}

struct BVHPlant {
    let interval: BVHFootLock
    let leg: BVHLeg
    let anchor: ClipRig.Frame
    let before: Double

    /// Lift and landing have short shoulders outside the inclusive lock.
    func weight(_ tick: Int) -> Double {
        let outside = max(0, max(interval.from - tick, tick - interval.through))
        let u = 1 - Double(outside) / 4
        return u * u * (3 - 2 * u)
    }
}

extension ClipRig {
    mutating func loadBVH(_ samples: [JointSamples], joints: [Int], at tick: Int) {
        for (j, link) in joints.enumerated() {
            turn[link] = samples[j].rotation[tick]
            shift[link] = samples[j].translation[tick]
        }
        update()
    }

    /// When the leg is straight, its current knee is an ambiguous pole. Keep
    /// the captured bend whenever present and use the foot's forward axis otherwise.
    mutating func plant(_ plant: BVHPlant, weight: Double) {
        let leg = plant.leg, start = world[leg.foot], lock = plant.anchor
        let a = position(leg.thigh), knee = position(leg.shin)
        let goal = start.t + (lock.t - start.t) * weight
        let axis = goal - a, span = norm(axis)
        guard span > 1e-9 else { return }
        let direction = axis / span
        let bend = knee - a - direction * dotD(direction, knee - a)
        var pole = knee
        if norm(bend) < 0.0001 {
            var forward = lock.q.rotate(D3(0, 0, 1))
            if abs(dotD(direction, forward)) > 0.99 { forward = abs(direction.z) < 0.9 ? D3(0, 0, 1) : D3(1, 0, 0) }
            pole = a + forward
        }
        reach(root: leg.thigh, joint: leg.shin, end: leg.foot, goal: goal, pole: pole)
        orient(leg.foot, to: start.q.slerp(lock.q, weight))
    }
}

extension BVHBinding {
    /// Validate chains before allocating dense samples. A partial performance
    /// (e.g. only the left leg was recorded) can still use automatic planting.
    func legs(_ options: BVHOptions, rig: ClipRig) throws -> [BVHLeg] {
        guard options.locks.count <= 256 else { throw TrackError("At most 256 BVH foot locks") }
        let explicit = Set(options.locks.map(\.foot))
        let auto = options.detectContacts ? ["lfoot", "rfoot"].compactMap { rig.byAlias[$0] } : []
        let names = explicit.union(auto.compactMap { rig.links[$0].name }).sorted()
        guard names.count <= 8 else { throw TrackError("Lock up to eight different feet per take") }
        var legs: [BVHLeg] = [], used = Set<Int>()
        for name in names {
            let leg = try BVHLeg(name, rig: rig, scene: target)
            guard leg.joints.contains(where: { mapped.contains($0) }) else {
                if !explicit.contains(name) { continue }
                throw TrackError("No mapped leg joints drive \(name). Check the bone map.")
            }
            guard used.isDisjoint(with: leg.joints) else { throw TrackError("Overlapping leg chains at \(name)") }
            used.formUnion(leg.joints)
            legs.append(leg)
        }
        if options.detectContacts && legs.isEmpty { throw TrackError("No mapped left/right legs. Enter target foot names and lock intervals.") }
        return legs
    }

    /// Auto contacts are conservative: at least six consecutive low, quiet
    /// ankle samples. Explicit intervals replace detection on that foot.
    func contacts(_ options: BVHOptions, legs: [BVHLeg], rig: inout ClipRig, joints: [Int],
                  samples: [JointSamples]) throws -> [BVHPlant] {
        let last = preview.ticks
        var result: [BVHPlant] = []
        for leg in legs {
            let name = rig.links[leg.foot].name!
            var frames: [ClipRig.Frame] = []
            for t in 0...last {
                rig.loadBVH(samples, joints: joints, at: t)
                frames.append(rig.world[leg.foot])
            }
            var intervals = options.locks.filter { $0.foot == name }.sorted { $0.from < $1.from }
            if intervals.isEmpty {
                let floor = frames.map(\.t.y).min()!
                var start: Int?
                for t in 0...last {
                    let p = frames[t].t
                    let slow = t == 0 || norm(p - frames[t - 1].t) * 60 <= 0.30
                    let flat = p.y <= floor + 0.04 && slow
                    if flat && start == nil { start = t }
                    if !flat || t == last {
                        let end = flat ? t : t - 1
                        if let start, end - start >= 5 { intervals.append(.init(foot: name, from: start, through: end)) }
                        start = nil
                    }
                }
            }
            var previous = -1
            for interval in intervals {
                let a = interval.from, b = interval.through
                guard a >= 0, a < b, b <= last, a > previous else {
                    throw TrackError("Locks on \(name) must be disjoint inclusive ranges within 0...\(last) ticks")
                }
                previous = b
                let anchor = frames[a]
                let drift = frames[a...b].reduce(0.0) { max($0, norm($1.t - anchor.t)) }
                result.append(BVHPlant(interval: interval, leg: leg, anchor: anchor, before: drift))
            }
        }
        guard result.count <= 256 else { throw TrackError("More than 256 contacts. Disable detection and select intervals.") }
        return result
    }

    func clean(_ plants: [BVHPlant], rig: inout ClipRig, joints: [Int], samples: inout [JointSamples]) {
        guard !plants.isEmpty else { return }
        let indices = Dictionary(uniqueKeysWithValues: joints.enumerated().map { ($0.element, $0.offset) })
        for tick in 0...preview.ticks {
            // A full plant always wins over the neighbouring contact's release.
            var active: [Int: BVHPlant] = [:]
            for p in plants where tick >= p.interval.from - 3 && tick <= p.interval.through + 3 {
                if let other = active[p.leg.foot], other.weight(tick) >= p.weight(tick) { continue }
                active[p.leg.foot] = p
            }
            if active.isEmpty { continue }
            rig.loadBVH(samples, joints: joints, at: tick)
            let ordered = active.values.sorted { $0.leg.foot < $1.leg.foot }
            // Like travel, lower the pelvis just enough to avoid asking for
            // longer legs. Cap correction and report residuals on impossible locks.
            if let root, indices[root] != nil {
                var drop = 0.0
                for p in ordered {
                    let a = rig.position(p.leg.thigh), b = rig.position(p.leg.shin), c = rig.position(p.leg.foot)
                    let reach = norm(b - a) + norm(c - b), d = a - p.anchor.t
                    let room = reach * reach - d.x * d.x - d.z * d.z
                    if room >= 0 { drop = max(drop, min(0.08, d.y - room.squareRoot()) * p.weight(tick)) }
                }
                if drop > 0 { rig.move(root, by: D3(0, -drop, 0)) }
            }
            for p in ordered { rig.plant(p, weight: p.weight(tick)) }
            for (j, i) in joints.enumerated() {
                samples[j].rotation[tick] = rig.turn[i]
                samples[j].translation[tick] = rig.shift[i]
            }
        }
    }

    /// Measure playback of the reduced clip in the original travelling frame,
    /// including for clips the user wants to play on a treadmill.
    func measure(_ plants: [BVHPlant], clip: PoseClip) throws -> [BVHContact] {
        guard !plants.isEmpty, let skeleton = target.rig else { return [] }
        var travel = clip
        travel.rootMotion = nil
        let stored = try AuthoredClip(travel, scene: target)
        return plants.map { p in
            var worst = 0.0
            for t in p.interval.from...p.interval.through {
                var local = target.poses
                stored.apply(at: Double(t), cycles: 0, to: &local)
                let pose = PoseFrames(skeleton, local: local)
                worst = max(worst, norm(D3(pose.frames[p.leg.foot].t) - p.anchor.t))
            }
            return BVHContact(interval: p.interval, before: p.before, after: worst)
        }
    }
}
