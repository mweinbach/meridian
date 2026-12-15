import Foundation

/// One leg a travel or many-legged cycle places: its joints, where it meets
/// the ground at rest, which way its middle joint bends and which girdle
/// (hips, shoulders or the middle of a six-legged body) carries it.
struct TravelLeg {
    let label: String
    let thigh, shin, foot: Int
    let toe: Int?
    /// +1 on the left, -1 on the right.
    let side: Double
    /// 0 for the hind legs, 1 for the front legs, 2 for a hexapod's middle pair.
    let girdle: Int
    /// The rest ground point under the leg, in model space.
    let contact: D3
    /// From the ground point to the ankle at rest, in model space.
    let lift: D3
    /// +1 when the knee bends forward, -1 when it bends back (a foreleg's elbow).
    let pole: Double
    /// A sprawled leg's bend direction in model space: the middle joint points
    /// this way from the line between hip and ankle. Nil for a leg that bends
    /// in the body's own plane, which keeps `pole` along the forward axis.
    let bend: D3?
    let length: Double
}

/// The whole body a travel moves: the biped roles, every leg, and for a
/// quadruped the shoulder anchor and the tail.
struct TravelBody {
    let limbs: ClipLimbs
    let body: ClipBody
    let legs: [TravelLeg]
    let quadruped: Bool
    let hexapod: Bool
    let tail: [Int]
    let groundY: Double
    /// Model-space distance from the hip joints to the shoulder joints.
    let girdleSpan: Double
    let roles: [String: String]
    /// Mean leg length: the clip body's for two and four legs, the six legs' own for a hexapod.
    let legLength: Double

    /// Four or six legs: feet stand on their toes and never roll heel to toe.
    var multi: Bool { quadruped || hexapod }

    static let pairs = ["hind", "mid", "front"]
    static let segments = ["Thigh", "Shin", "Foot", "Toe"]
    static let manyLeggedRoles: [String] = pairs.flatMap { g in
        ["Left", "Right"].flatMap { s in segments.map { g + s + $0 } }
    }

    init(_ rig: ClipRig, joints mapping: [String: String]?, forward: [Double]?, legs wanted: TravelRecipe.Legs, bend: [Double]? = nil) throws {
        let legMap = (mapping ?? [:]).filter { Self.manyLeggedRoles.contains($0.key) }
        let limbs = try ClipLimbs(rig, mapping: Self.bipedMapping(mapping, rig: rig))
        let body = try ClipBody(rig, limbs, forward: forward)
        let rest = body.rest
        let named = Self.conventionRoles(rig)
        func index(_ role: String) throws -> Int? {
            guard let name = legMap[role] else { return named[role] }
            guard let i = rig.byName[name] else { throw TrackError("joints.\(role): no joint named '\(name)'") }
            return i
        }
        func child(of i: Int) -> Int? { rig.links.indices.first { rig.links[$0].parent == i && rig.links[$0].name != nil } }
        func leg(_ pair: String, _ side: String) throws -> ClipLimbs.Leg? {
            guard let t = try index(pair + side + "Thigh"), let sh = try index(pair + side + "Shin"),
                  let f = try index(pair + side + "Foot") else { return nil }
            return ClipLimbs.Leg(thigh: t, shin: sh, foot: f, toe: try index(pair + side + "Toe") ?? child(of: f))
        }
        var roles = limbs.roles
        // Legs by role or by name: hind and front pairs, then a middle pair for six.
        var hind: [ClipLimbs.Leg?] = [nil, nil], mid: [ClipLimbs.Leg?] = [nil, nil], front: [ClipLimbs.Leg?] = [nil, nil]
        for (s, side) in ["Left", "Right"].enumerated() {
            hind[s] = try leg("hind", side)
            mid[s] = try leg("mid", side)
            front[s] = try leg("front", side)
        }
        let hipsHeight = rest[limbs.hips].t.y
        for s in 0..<2 where front[s] == nil {
            guard let arm = limbs.arms[s], rest[arm.hand].t.y < 0.35 * hipsHeight else { continue }
            front[s] = ClipLimbs.Leg(thigh: arm.arm, shin: arm.forearm, foot: arm.hand, toe: child(of: arm.hand))
        }
        for s in 0..<2 where hind[s] == nil { hind[s] = limbs.legs[s] }
        let fourLegs = front.allSatisfy { $0 != nil } && hind.allSatisfy { $0 != nil }
        let sixLegs = fourLegs && mid.allSatisfy { $0 != nil }
        var count = 2
        switch wanted {
        case .hexapod:
            guard sixLegs else {
                throw TrackError("No six legs found; map hindLeftThigh…, midLeftThigh… and frontLeftThigh… with joints, or name the joints like midThigh.L")
            }
            count = 6
        case .quadruped:
            guard fourLegs else { throw TrackError("No four legs found; map hindLeftThigh… and frontLeftThigh… with joints") }
            guard !sixLegs else { throw TrackError("This rig has six legs; use legs hexapod (or auto)") }
            count = 4
        case .biped: count = 2
        case .auto: count = sixLegs ? 6 : fourLegs ? 4 : 2
        }
        let quadruped = count == 4, hexapod = count == 6
        let multi = count > 2
        var groups: [(ClipLimbs.Leg?, String, Double, Int)] = [(limbs.legs[0], "left", 1, 0), (limbs.legs[1], "right", -1, 0)]
        if multi { groups = [(hind[0], "hindLeft", 1, 0), (hind[1], "hindRight", -1, 0)] }
        if hexapod { groups += [(mid[0], "midLeft", 1, 2), (mid[1], "midRight", -1, 2)] }
        if multi { groups += [(front[0], "frontLeft", 1, 1), (front[1], "frontRight", -1, 1)] }
        guard groups.allSatisfy({ $0.0 != nil }) else {
            throw TrackError("Travel needs two legs (or four or six); map leftThigh, leftShin, leftFoot and their right twins with joints")
        }
        var wantedBend: D3?
        if let v = bend {
            guard v.count == 3, v.allSatisfy(\.isFinite), norm(D3(v[0], v[1], v[2])) > 1e-6 else { throw TrackError("bend must be a direction [x,y,z]") }
            wantedBend = D3(v[0], v[1], v[2]) / norm(D3(v[0], v[1], v[2]))
        }
        // The model stands on y = 0, as the clip generators assume, unless its toes reach lower.
        let groundY = min(0, groups.map { leg in leg.0!.toe.map { rest[$0].t.y } ?? rest[leg.0!.foot].t.y }.min() ?? 0)
        var legs: [TravelLeg] = []
        for (leg, label, side, girdle) in groups {
            let l = leg!
            let hip = rest[l.thigh].t, knee = rest[l.shin].t, ankle = rest[l.foot].t
            let length = norm(knee - hip) + norm(ankle - knee)
            let line = ankle - hip, n = max(1e-9, norm(line))
            let offset = knee - hip - line * (dotD(knee - hip, line) / (n * n))
            let off = dotD(offset, body.forward)
            let pole: Double = abs(off) > 0.01 * length ? (off > 0 ? 1 : -1) : (girdle == 1 ? -1 : 1)
            // A sprawled leg bends in its own plane, read from the rest pose (or given, mirrored on the right).
            var bendDirection: D3?
            if let w = wantedBend {
                let across = dotD(w, body.left)
                bendDirection = side > 0 ? w : w - body.left * (2 * across)
            } else if multi, norm(offset) > (hexapod ? 0.01 : 0.05) * length,
                      hexapod || abs(dotD(offset / norm(offset), body.forward)) < 0.5 {
                bendDirection = offset / norm(offset)
            } else if hexapod {
                let out = body.up + body.left * side
                bendDirection = out / norm(out)
            }
            // A biped stands on the ground under its ankle; four and six legs on their toes.
            let toe = multi ? l.toe.map { rest[$0].t } : nil
            let base = toe ?? ankle
            let contact = D3(base.x, groundY, base.z)
            legs.append(TravelLeg(label: label, thigh: l.thigh, shin: l.shin, foot: l.foot, toe: l.toe, side: side, girdle: girdle,
                                  contact: contact, lift: ankle - contact, pole: pole, bend: bendDirection, length: length))
            if multi {
                let pair = Self.pairs[[0, 2, 1][girdle]], sideName = side > 0 ? "Left" : "Right"
                for (suffix, joint) in [("Thigh", l.thigh), ("Shin", l.shin), ("Foot", l.foot)] {
                    roles[pair + sideName + suffix] = rig.links[joint].name
                }
                if let toe = l.toe { roles[pair + sideName + "Toe"] = rig.links[toe].name }
            }
        }
        self.limbs = limbs
        self.body = body
        self.legs = legs
        self.quadruped = quadruped
        self.hexapod = hexapod
        self.groundY = groundY
        if multi {
            let hips = legs.filter { $0.girdle == 0 }.map { rest[$0.thigh].t }, shoulders = legs.filter { $0.girdle == 1 }.map { rest[$0.thigh].t }
            girdleSpan = max(0.05, dotD((shoulders[0] + shoulders[1]) * 0.5 - (hips[0] + hips[1]) * 0.5, body.forward))
        } else {
            girdleSpan = 0
        }
        legLength = hexapod ? legs.map(\.length).reduce(0, +) / Double(legs.count) : body.legLength
        tail = rig.links.indices.filter { rig.links[$0].name?.lowercased().contains("tail") == true }
        for (n, i) in tail.enumerated() { roles["tail\(n)"] = rig.links[i].name }
        self.roles = roles
    }

    /// How far a paw can sit ahead of or behind its hip with the girdle
    /// dropped a little: half the longest ground stroke a stance can take.
    /// A sprawled leg's sideways reach comes off what it has left along the body.
    var stanceReach: Double {
        legs.map { leg in
            let h = (body.rest[leg.thigh].t.y - groundY) * 0.94, full = 0.96 * (leg.length + norm(leg.lift))
            var room = full * full - h * h
            if hexapod {
                let out = dotD(leg.contact - body.rest[leg.thigh].t, body.left)
                room -= out * out
            }
            return (max(0, room)).squareRoot()
        }.min() ?? 0
    }
    /// A quadruped's horizontal reach with its body lowered by `crouch` and
    /// 8 % of a leg length of extra drop spent, leaving the rest of the
    /// solver's drop and reach for body lean, spine flex and bounce: the
    /// distance a paw can sit ahead of or behind its rest place. Other rigs
    /// keep the rest-pose estimate.
    func stanceReach(crouching crouch: Double) -> Double {
        guard quadruped else { return stanceReach }
        return legs.map { leg in
            let hip = body.rest[leg.thigh].t, foot = body.rest[leg.foot].t
            let drop = max(0, crouch) + 0.08 * leg.length
            let vertical = max(0, hip.y - foot.y - drop)
            let reach = 0.985 * leg.length
            let room = reach * reach - vertical * vertical
            return max(0, room).squareRoot() - abs(dotD(foot - hip, body.forward))
        }.min() ?? 0
    }
    var hipsHeight: Double { body.rest[limbs.hips].t.y - groundY }

    /// Leg roles found from joint names: a pair word (hind or rear, mid or
    /// middle, front or fore), a segment word (thigh or femur, shin or tibia,
    /// foot or tarsus, toe or claw) and a side (left or right, or a lone L or
    /// R), in any order, with any separators or capitals: `midThigh.L`,
    /// `hind_femur_R`, `FrontLeftFoot`. A role two joints claim is left out.
    static func conventionRoles(_ rig: ClipRig) -> [String: Int] {
        let pairWords: [String: String] = ["hind": "hind", "rear": "hind", "mid": "mid", "middle": "mid", "front": "front", "fore": "front"]
        let segmentWords: [String: String] = ["thigh": "Thigh", "femur": "Thigh", "shin": "Shin", "tibia": "Shin",
                                              "foot": "Foot", "tarsus": "Foot", "toe": "Toe", "claw": "Toe"]
        let sideWords: [String: String] = ["l": "Left", "left": "Left", "r": "Right", "right": "Right"]
        var found: [String: Int] = [:], claimed: Set<String> = []
        for (i, link) in rig.links.enumerated() {
            guard let name = link.name else { continue }
            let words = tokens(name)
            let pair = words.compactMap { pairWords[$0] }, segment = words.compactMap { segmentWords[$0] }, side = words.compactMap { sideWords[$0] }
            guard pair.count == 1, segment.count == 1, side.count == 1 else { continue }
            let role = pair[0] + side[0] + segment[0]
            if found[role] != nil { claimed.insert(role) } else { found[role] = i }
        }
        for role in claimed { found[role] = nil }
        return found
    }

    /// Lower-case words of a joint name, split at separators, digits and capitals.
    static func tokens(_ name: String) -> [String] {
        var words: [String] = [], current = ""
        var previousLower = false
        for c in name {
            if !c.isLetter {
                if !current.isEmpty { words.append(current.lowercased()) }
                current = ""; previousLower = false
                continue
            }
            if c.isUppercase, previousLower, !current.isEmpty { words.append(current.lowercased()); current = "" }
            current.append(c)
            previousLower = c.isLowercase
        }
        if !current.isEmpty { words.append(current.lowercased()) }
        return words
    }

    /// The biped roles of a mapping, for `ClipLimbs`: leg roles of four and
    /// six legs left out, and the body joint found when nothing is named hips.
    static func bipedMapping(_ mapping: [String: String]?, rig: ClipRig) -> [String: String]? {
        var out = (mapping ?? [:]).filter { !manyLeggedRoles.contains($0.key) }
        if out["hips"] == nil, rig.byAlias["hips"] == nil, let root = bodyRoot(rig) { out["hips"] = root }
        return out.isEmpty ? nil : out
    }

    /// A rig with no hips by name: its body joint is the first named joint
    /// with no named ancestor, so an insect's thorax or a crab's body works.
    static func bodyRoot(_ rig: ClipRig) -> String? {
        for link in rig.links where link.name != nil {
            var p = link.parent, ancestorNamed = false
            while p >= 0 { if rig.links[p].name != nil { ancestorNamed = true; break }; p = rig.links[p].parent }
            if !ancestorNamed { return link.name }
        }
        return nil
    }
}

extension TravelLeg {
    /// Whether the middle joint bends against this leg's own direction: a
    /// sprawled leg's knee must stay on its bend's side of the hip–ankle line;
    /// any other turns about the body's side axis the way `pole` says.
    func bentBackwards(hip: D3, knee: D3, ankle: D3, left: D3) -> Bool {
        let line = ankle - hip, n = norm(line)
        guard n > 1e-9 else { return false }
        let off = knee - hip - line * (dotD(knee - hip, line) / (n * n))
        if let bend {
            let expected = bend - line * (dotD(bend, line) / (n * n))
            return norm(expected) > 1e-6 && dotD(off, expected / norm(expected)) < -0.005 * length
        }
        return dotD(cross3(line, off), left) / n * pole > 0.005 * length
    }
}
