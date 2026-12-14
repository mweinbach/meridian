import Foundation

/// One leg a travel or quadruped cycle places: its joints, where it meets
/// the ground at rest, which way its middle joint bends and which girdle
/// (hips or shoulders) carries it.
struct TravelLeg {
    let label: String
    let thigh, shin, foot: Int
    let toe: Int?
    /// +1 on the left, -1 on the right.
    let side: Double
    /// 0 for the hips, 1 for the shoulders of a quadruped.
    let girdle: Int
    /// The rest ground point under the leg, in model space.
    let contact: D3
    /// From the ground point to the ankle at rest, in model space.
    let lift: D3
    /// +1 when the knee bends forward, -1 when it bends back (a foreleg's elbow).
    let pole: Double
    let length: Double
}

/// The whole body a travel moves: the biped roles, every leg, and for a
/// quadruped the shoulder anchor and the tail.
struct TravelBody {
    let limbs: ClipLimbs
    let body: ClipBody
    let legs: [TravelLeg]
    let quadruped: Bool
    let tail: [Int]
    let groundY: Double
    /// Model-space distance from the hip joints to the shoulder joints.
    let girdleSpan: Double
    let roles: [String: String]

    static let quadrupedRoles: [String] = ["hind", "front"].flatMap { g in
        ["Left", "Right"].flatMap { s in ["Thigh", "Shin", "Foot", "Toe"].map { g + s + $0 } }
    }

    init(_ rig: ClipRig, joints mapping: [String: String]?, forward: [Double]?, legs wanted: TravelRecipe.Legs) throws {
        var bipedMap: [String: String] = [:], quadMap: [String: String] = [:]
        for (role, name) in mapping ?? [:] {
            if Self.quadrupedRoles.contains(role) { quadMap[role] = name } else { bipedMap[role] = name }
        }
        let limbs = try ClipLimbs(rig, mapping: bipedMap.isEmpty ? nil : bipedMap)
        let body = try ClipBody(rig, limbs, forward: forward)
        let rest = body.rest
        func index(_ role: String) throws -> Int? {
            guard let name = quadMap[role] else { return nil }
            guard let i = rig.byName[name] else { throw TrackError("joints.\(role): no joint named '\(name)'") }
            return i
        }
        func child(of i: Int) -> Int? { rig.links.indices.first { rig.links[$0].parent == i && rig.links[$0].name != nil } }
        var roles = limbs.roles
        // Quadruped legs: explicit roles, then forelegs named as arms that reach the ground.
        var hind: [ClipLimbs.Leg?] = [nil, nil], front: [ClipLimbs.Leg?] = [nil, nil]
        for (s, side) in ["Left", "Right"].enumerated() {
            if let t = try index("hind\(side)Thigh"), let sh = try index("hind\(side)Shin"), let f = try index("hind\(side)Foot") {
                hind[s] = ClipLimbs.Leg(thigh: t, shin: sh, foot: f, toe: try index("hind\(side)Toe") ?? child(of: f))
            }
            if let t = try index("front\(side)Thigh"), let sh = try index("front\(side)Shin"), let f = try index("front\(side)Foot") {
                front[s] = ClipLimbs.Leg(thigh: t, shin: sh, foot: f, toe: try index("front\(side)Toe") ?? child(of: f))
            }
        }
        let hipsHeight = rest[limbs.hips].t.y
        for s in 0..<2 where front[s] == nil {
            guard let arm = limbs.arms[s], rest[arm.hand].t.y < 0.35 * hipsHeight else { continue }
            front[s] = ClipLimbs.Leg(thigh: arm.arm, shin: arm.forearm, foot: arm.hand, toe: child(of: arm.hand))
        }
        for s in 0..<2 where hind[s] == nil { hind[s] = limbs.legs[s] }
        let fourLegs = front.allSatisfy { $0 != nil } && hind.allSatisfy { $0 != nil }
        let quadruped: Bool
        switch wanted {
        case .quadruped:
            guard fourLegs else { throw TrackError("No four legs found; map hindLeftThigh… and frontLeftThigh… with joints") }
            quadruped = true
        case .biped: quadruped = false
        case .auto: quadruped = fourLegs
        }
        let groups: [(ClipLimbs.Leg?, String, Double, Int)] = quadruped
            ? [(hind[0], "hindLeft", 1, 0), (hind[1], "hindRight", -1, 0), (front[0], "frontLeft", 1, 1), (front[1], "frontRight", -1, 1)]
            : [(limbs.legs[0], "left", 1, 0), (limbs.legs[1], "right", -1, 0)]
        guard groups.allSatisfy({ $0.0 != nil }) else {
            throw TrackError("Travel needs two legs (or four); map leftThigh, leftShin, leftFoot and their right twins with joints")
        }
        // The model stands on y = 0, as the clip generators assume, unless its toes reach lower.
        let groundY = min(0, groups.map { leg in leg.0!.toe.map { rest[$0].t.y } ?? rest[leg.0!.foot].t.y }.min() ?? 0)
        var legs: [TravelLeg] = []
        for (leg, label, side, girdle) in groups {
            let l = leg!
            let hip = rest[l.thigh].t, knee = rest[l.shin].t, ankle = rest[l.foot].t
            let length = norm(knee - hip) + norm(ankle - knee)
            let line = ankle - hip, n = max(1e-9, norm(line))
            let off = dotD(knee - hip - line * (dotD(knee - hip, line) / (n * n)), body.forward)
            let pole: Double = abs(off) > 0.01 * length ? (off > 0 ? 1 : -1) : (girdle == 1 ? -1 : 1)
            // A biped stands on the ground under its ankle; a quadruped on its toe.
            let toe = quadruped ? l.toe.map { rest[$0].t } : nil
            let base = toe ?? ankle
            let contact = D3(base.x, groundY, base.z)
            legs.append(TravelLeg(label: label, thigh: l.thigh, shin: l.shin, foot: l.foot, toe: l.toe, side: side, girdle: girdle,
                                  contact: contact, lift: ankle - contact, pole: pole, length: length))
            if quadruped {
                for (suffix, joint) in [("Thigh", l.thigh), ("Shin", l.shin), ("Foot", l.foot)] {
                    roles[(girdle == 0 ? "hind" : "front") + label.dropFirst(girdle == 0 ? 4 : 5) + suffix] = rig.links[joint].name
                }
                if let toe = l.toe { roles[(girdle == 0 ? "hind" : "front") + label.dropFirst(girdle == 0 ? 4 : 5) + "Toe"] = rig.links[toe].name }
            }
        }
        self.limbs = limbs
        self.body = body
        self.legs = legs
        self.quadruped = quadruped
        self.groundY = groundY
        if quadruped {
            let hips = legs.filter { $0.girdle == 0 }.map { rest[$0.thigh].t }, shoulders = legs.filter { $0.girdle == 1 }.map { rest[$0.thigh].t }
            girdleSpan = max(0.05, dotD((shoulders[0] + shoulders[1]) * 0.5 - (hips[0] + hips[1]) * 0.5, body.forward))
        } else {
            girdleSpan = 0
        }
        tail = rig.links.indices.filter { rig.links[$0].name?.lowercased().contains("tail") == true }
        for (n, i) in tail.enumerated() { roles["tail\(n)"] = rig.links[i].name }
        self.roles = roles
    }

    var legLength: Double { body.legLength }

    /// How far a quadruped's paw can sit ahead of or behind its hip with the
    /// girdle dropped a little: half the longest ground stroke a stance can take.
    var stanceReach: Double {
        legs.map { leg in
            let h = (body.rest[leg.thigh].t.y - groundY) * 0.94, full = 0.96 * (leg.length + norm(leg.lift))
            return (max(0, full * full - h * h)).squareRoot()
        }.min() ?? 0
    }
    var hipsHeight: Double { body.rest[limbs.hips].t.y - groundY }
}
