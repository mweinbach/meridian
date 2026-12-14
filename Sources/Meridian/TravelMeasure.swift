import Foundation

extension Game {
    /// Refuse a recipe with impossible numbers before anything is planned.
    func validate(_ r: TravelRecipe) throws {
        func point(_ v: [Double]?, _ name: String) throws {
            guard let v else { return }
            guard v.count == 3, v.allSatisfy({ $0.isFinite && abs($0) < 1e7 }) else { throw TrackError("\(name) must be [x,y,z]") }
        }
        guard (r.points?.count ?? 0) <= 4096 else { throw TrackError("points: at most 4096") }
        for (n, p) in (r.points ?? []).enumerated() { try point(p, "points[\(n)]") }
        try point(r.to, "to")
        try point(r.lookAt, "lookAt")
        if r.to != nil, r.points != nil { throw TrackError("Give points or to, not both") }
        if r.to == nil, (r.points ?? []).isEmpty { throw TrackError("Give a route: points or to") }
        if let s = r.spline, s != "catmullRom", s != "linear" { throw TrackError("spline is catmullRom or linear") }
        func range(_ v: Double?, _ name: String, _ bounds: ClosedRange<Double>) throws {
            guard let v else { return }
            guard v.isFinite, bounds.contains(v) else { throw TrackError("\(name) must be \(bounds.lowerBound)...\(bounds.upperBound)") }
        }
        try range(r.speed, "speed", 0.05...30)
        try range(r.variation, "variation", 0...1)
        try range(r.load, "load", 0...1)
        try range(r.settle, "settle", 0...600)
        try range(r.stepHeight, "stepHeight", 0...2)
        try range(r.bank, "bank", 0...4)
        try range(r.spineFlex, "spineFlex", 0...1)
        try range(r.turnRate, "turnRate", 0.1...20)
        try range(r.acceleration, "acceleration", 0.05...50)
        try range(r.deceleration, "deceleration", 0.05...50)
        try range(r.facingOffset, "facingOffset", -7...7)
        try range(r.yaw, "yaw", -1e6...1e6)
        for v in r.limp ?? [] { try range(v, "limp", 0...1) }
        if let table = r.speeds {
            guard !table.isEmpty, table.count <= 1024 else { throw TrackError("speeds: 1...1024 [distance, speed] pairs") }
            var last = -Double.infinity
            for pair in table {
                guard pair.count == 2, pair[0].isFinite, pair[0] >= 0, pair[0] > last, pair[1].isFinite, (0...30).contains(pair[1]) else {
                    throw TrackError("speeds: [distance, speed] pairs with increasing distances and speeds 0...30")
                }
                last = pair[0]
            }
        }
    }

    /// An edited footstep plan, checked and grouped per leg in time order.
    static func footsteps(_ list: [TravelFootstep], legs: [TravelLeg]) throws -> [[TravelFootstep]] {
        var out: [[TravelFootstep]] = legs.map { _ in [] }
        for s in list {
            guard out.indices.contains(s.leg) else { throw TrackError("footsteps: leg \(s.leg) is not one of 0...\(legs.count - 1)") }
            guard s.position.count == 3, s.position.allSatisfy(\.isFinite), s.lift.isFinite, s.land.isFinite, s.yaw.isFinite,
                  s.lift >= 0, s.land >= s.lift else { throw TrackError("footsteps: each needs position [x,y,z], yaw, and lift ≤ land") }
            if let n = s.normal, n.count != 3 || !n.allSatisfy(\.isFinite) || norm(D3(n[0], n[1], n[2])) < 1e-6 {
                throw TrackError("footsteps: normal must be a direction [x,y,z]")
            }
            out[s.leg].append(s)
        }
        for i in out.indices {
            out[i].sort { $0.land < $1.land }
            guard let first = out[i].first else { throw TrackError("footsteps: leg \(i) has no footsteps") }
            guard first.lift == first.land else { throw TrackError("footsteps: a leg's first footstep is where it starts; lift equals land") }
            for (a, b) in zip(out[i], out[i].dropFirst()) where b.lift < a.land || b.land <= b.lift {
                throw TrackError("footsteps: leg \(i) lifts at \(b.lift) before landing at \(a.land), or lands before it lifts")
            }
        }
        return out
    }

    /// Play the stored take back and measure the soles against the real
    /// ground: drift while planted flat, sinking in, floating, knees and limits.
    func measureTravel(_ request: TravelRequest, body: TravelBody, feet: TravelFeet, ground: TravelGround, duration: Int,
                       report: inout GeneratedTravel) throws {
        guard let mesh = entities[request.entity]?.mesh, let scene = assets.models[mesh]?.scene, let rig = scene.rig else { return }
        let rest = PoseFrames(rig, local: scene.poses)
        let b = body.body
        // Sole points per leg, in the foot joint's own frame.
        let soles: [[V3]] = body.legs.map { leg in
            let frame = rest.frames[leg.foot]
            let ankle = b.rest[leg.foot].t
            let points: [D3] = body.multi ? [leg.contact]
                : [ankle - b.up * b.ankleHeight - b.forward * b.heelBack, ankle - b.up * b.ankleHeight + b.forward * b.toeFront]
            return points.map { p in
                let d = V3(p) - frame.t
                return V3(dot(d, frame.x) / dot(frame.x, frame.x), dot(d, frame.y) / dot(frame.y, frame.y), dot(d, frame.z) / dot(frame.z, frame.z))
            }
        }
        var slide = Array(repeating: 0.0, count: body.legs.count), anchors: [D3?] = Array(repeating: nil, count: body.legs.count)
        var sink = 0.0, float = 0.0, backwards = 0, violations = 0
        let n = body.legs.count
        var legSink = Array(repeating: 0.0, count: n), legFloat = legSink, legBack = Array(repeating: 0, count: n)
        for k in 0...duration {
            let clock = try evaluationClock(sequence: request.sequence, tick: request.at + k)
            let (entity, _, local) = try evaluatedPose(request.entity, clock: clock)
            let frames = PoseFrames(rig, local: local), basis = Basis(entity)
            let s = Double(entity.scale.x)
            func world(_ p: V3) -> D3 { entity.position + basis.rotate(D3(p) * s) }
            for (i, leg) in body.legs.enumerated() {
                let frame = frames.frames[leg.foot]
                let points = soles[i].map { world(frame.point($0)) }
                var lowest = Double.infinity
                for p in points {
                    let h = ground.height(p, near: p.y)
                    sink = max(sink, h - p.y)
                    legSink[i] = max(legSink[i], h - p.y)
                    lowest = min(lowest, p.y - h)
                }
                if feet.state(i, at: Double(k)).flat {
                    float = max(float, lowest)
                    legFloat[i] = max(legFloat[i], lowest)
                    let p = world(frame.t)
                    if let a = anchors[i] { slide[i] = max(slide[i], norm(p - a)) } else { anchors[i] = p }
                } else {
                    anchors[i] = nil
                }
                let hip = D3(frames.frames[leg.thigh].t), knee = D3(frames.frames[leg.shin].t), ankle = D3(frame.t)
                if leg.bentBackwards(hip: hip, knee: knee, ankle: ankle, left: b.left) { backwards += 1; legBack[i] += 1 }
            }
            for limit in scene.jointLimits {
                guard let i = rig.byName[limit.joint] else { continue }
                let angles = JointOffset(rest: scene.poses[rig.links[i].node], posed: local[rig.links[i].node]).rotation
                if (0..<3).contains(where: { angles[$0] < limit.min[$0] - 1e-3 || angles[$0] > limit.max[$0] + 1e-3 }) { violations += 1 }
            }
        }
        report.footSlide = slide
        report.penetration = max(0, sink)
        report.float = max(0, float)
        report.kneeBackwards = backwards
        report.limitViolations = violations
        if body.multi {
            report.legPenetration = legSink.map { max(0, $0) }
            report.legFloat = legFloat.map { max(0, $0) }
            report.legKneeBackwards = legBack
            report.fewestPlanted = Self.fewestPlanted(feet, legs: n)
        }
    }

    /// The fewest feet planted at any tick between the first lift and the last landing.
    static func fewestPlanted(_ feet: TravelFeet, legs n: Int) -> Int {
        let lifts = feet.steps.compactMap { $0.dropFirst().first?.lift }, lands = feet.steps.compactMap { $0.last?.land }
        guard let first = lifts.min(), let last = lands.max(), last > first else { return n }
        var fewest = n
        for k in Int(first.rounded(.down))...Int(last.rounded(.up)) {
            fewest = min(fewest, (0..<n).filter { feet.state($0, at: Double(k)).stance != nil }.count)
        }
        return fewest
    }
}
