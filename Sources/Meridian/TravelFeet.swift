import Foundation

/// Where one foot is at a moment of the take, in the world: the ankle, the
/// foot's turn (from its rest orientation in model axes), the ground turn
/// under it, whether it is planted flat, and the ground height it carries.
struct TravelFootState {
    var ankle: D3
    var turn: TrackRotation
    var ground: TrackRotation
    var flat: Bool
    var support: Double
    /// Planted progress 0…1, or nil in swing.
    var stance: Double?
    var rolled: Double
}

/// Turns a footstep plan into continuous foot motion: planted feet hold
/// still except for heel and toe roll about the heel or toe on the ground;
/// swinging feet travel on an eased arc high enough to clear the ground
/// under them, turning from one footprint's facing to the next.
struct TravelFeet {
    let body: TravelBody
    let steps: [[TravelFootstep]]
    let ground: TravelGround
    let scale: Double
    /// Per leg, per step: the lift needed to reach it, and the nominal stance in ticks.
    private(set) var heights: [[Double]] = []
    private(set) var stances: [[Double]] = []
    /// Per leg, per step: how far a paw folds in the swing into it (four legs).
    private(set) var folds: [[Double]] = []
    let heel, toe: [[Double]]

    init(body: TravelBody, plan: TravelPlan, ground: TravelGround, scale: Double, variation: Double, seed: UInt64) {
        self.body = body
        steps = plan.steps
        self.ground = ground
        self.scale = scale
        let natural = 0.75 * body.legLength * scale
        func gaitAt(_ t: Double) -> TravelGaitState { plan.gait[min(plan.gait.count - 1, max(0, Int(t.rounded())))] }
        func along(_ a: TravelFootstep, _ b: TravelFootstep) -> Double {
            let d = D3(b.position[0] - a.position[0], 0, b.position[2] - a.position[2])
            let f = headingDirection(b.yaw + headingYaw(body.body.forward))
            return min(1, max(-1, dotD(d, f) / natural))
        }
        var heel: [[Double]] = [], toe: [[Double]] = []
        for (i, list) in steps.enumerated() {
            heel.append(list.indices.map { j in j == 0 ? 0 : gaitAt(list[j].land).heel * along(list[j - 1], list[j]) })
            toe.append(list.indices.map { j in j + 1 < list.count ? gaitAt(list[j + 1].lift).toe * along(list[j], list[j + 1]) : 0 })
            stances.append(list.map { s in let g = gaitAt(s.land); return g.duty / g.rate * 60 })
            folds.append(list.map { gaitAt($0.lift).fold })
            heights.append(list.indices.map { j in
                let g = gaitAt(list[j].lift)
                var h = g.stepHeight * scale
                if variation > 0 { h *= 1 + 0.25 * variation * (2 * GeneratorSignal.unit(seed &+ 31, i * 100_003 + j) - 1) }
                return h
            })
        }
        self.heel = body.multi ? heel.map { $0.map { _ in 0 } } : heel
        self.toe = body.multi ? toe.map { $0.map { _ in 0 } } : toe
        for i in steps.indices { for j in steps[i].indices.dropFirst() { heights[i][j] = clearance(i, j) } }
    }

    func groundTurn(_ s: TravelFootstep) -> TrackRotation {
        let yaw = TravelRoot.turn(s.yaw)
        guard let n = s.normal, n.count == 3 else { return yaw }
        return (TrackRotation.arc(D3(0, 1, 0), D3(n[0], n[1], n[2])) * yaw).normalized
    }

    func point(_ s: TravelFootstep) -> D3 { D3(s.position[0], s.position[1], s.position[2]) }

    /// Ankle offset caused by rolling the foot `theta` about its heel (θ ≥ 0) or toe, in model axes.
    func pivot(_ theta: Double) -> D3 {
        guard !body.multi, theta != 0 else { return D3(0, 0, 0) }
        let b = body.body
        let v = theta >= 0 ? b.forward * b.heelBack + b.up * b.ankleHeight : b.forward * -b.toeFront + b.up * b.ankleHeight
        return b.pitch(-theta).rotate(v) - v
    }

    func flatAnkle(_ i: Int, _ s: TravelFootstep) -> D3 { point(s) + groundTurn(s).rotate(body.legs[i].lift * scale) }

    static func ease(_ u: Double) -> Double { let u = min(1, max(0, u)); return u * u * (3 - 2 * u) }

    /// Horizontal and vertical progress through a swing. Between footprints
    /// at different heights the foot rises before it moves forward when
    /// stepping up, and moves forward before it drops when stepping down.
    func progress(_ u: Double, rise: Double) -> (along: Double, up: Double) {
        let s = min(1, abs(rise) / (0.08 * scale)), a = 0.15 * s, lead = 0.4 * s
        let along = Self.ease((u - a) / (1 - 2 * a))
        let up = rise >= 0 ? Self.ease(u / (1 - lead)) : Self.ease((u - lead) / (1 - lead))
        return (along, up)
    }
    static func bump(_ u: Double) -> Double { 16 * u * u * (1 - u) * (1 - u) }

    /// Lift for the swing into step j: the gait's step height, raised so the
    /// sole clears every bit of ground between the footprints.
    private func clearance(_ i: Int, _ j: Int) -> Double {
        let a = steps[i][j - 1], b = steps[i][j]
        let from = point(a), to = point(b)
        var need = heights[i][j]
        let ahead = (to - from) * D3(1, 0, 1)
        let dir = norm(ahead) > 1e-6 ? ahead / norm(ahead) : D3(0, 0, 0)
        let reach = body.multi ? 0.03 * scale : body.body.toeFront * scale
        let back = body.multi ? 0.03 * scale : body.body.heelBack * scale
        var u = 0.05
        while u <= 0.9501 {
            let e = progress(u, rise: to.y - from.y)
            var sole = from + (to - from) * e.along
            sole.y = from.y + (to.y - from.y) * e.up
            for p in body.hexapod ? [sole] : [sole, sole + dir * reach, sole - dir * back] {
                // Full clearance mid-swing, none where the foot leaves or meets its own ground.
                let margin = 0.025 * scale * min(1, min(u, 1 - u) / 0.25)
                let groundHeight = ground.height(p, near: max(from.y, to.y))
                if body.hexapod {
                    // A six-legged swing keeps its own step height: the margin
                    // is clearance at that point, not an amplitude divided by
                    // the arc, so a low spiny body does not fold its knees up.
                    need = max(need, (groundHeight - sole.y) / Self.bump(u) + margin)
                } else {
                    need = max(need, (groundHeight + margin - sole.y) / Self.bump(u))
                }
            }
            u += 0.0125
        }
        return min(need, 0.7 * body.legLength * scale)
    }

    func state(_ i: Int, at t: Double) -> TravelFootState {
        let list = steps[i]
        var j = 0
        var lo = 0, hi = list.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if list[mid].land <= t { j = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        let leg = body.legs[i]
        if j + 1 < list.count, t >= list[j + 1].lift {
            // Swinging from j to j+1.
            let a = list[j], b = list[j + 1]
            let u = min(1, max(0, (t - b.lift) / max(1e-6, b.land - b.lift)))
            let (e, rise) = progress(u, rise: b.position[1] - a.position[1])
            let theta = -toe[i][j] + (heel[i][j + 1] + toe[i][j]) * e
            let turn = groundTurn(a).slerp(groundTurn(b), e)
            let from = flatAnkle(i, a), to = flatAnkle(i, b)
            var ankle = from + (to - from) * e
            ankle.y = from.y + (to.y - from.y) * rise + heights[i][j + 1] * Self.bump(u)
            ankle += turn.rotate(pivot(theta)) * scale
            var foot = (turn * body.body.pitch(-theta)).normalized
            if body.quadruped {
                foot = (turn * body.body.pitch((leg.girdle == 1 ? 0.7 : 0.35) * folds[i][j + 1] * Self.bump(u))).normalized
            } else if body.hexapod {
                foot = turn
            }
            return TravelFootState(ankle: ankle, turn: foot, ground: turn, flat: false,
                                   support: a.position[1] + (b.position[1] - a.position[1]) * rise, stance: nil, rolled: theta)
        }
        let s = list[j], start = s.land, end = j + 1 < list.count ? list[j + 1].lift : Double.infinity
        let span = end - start
        let heelTicks = min(0.15 * stances[i][j], 0.3 * span), toeTicks = min(0.35 * stances[i][j], 0.3 * span)
        var theta = 0.0, flat = false
        if j > 0, t - start < heelTicks { theta = heel[i][j] * (1 - (t - start) / heelTicks) }
        else if end.isFinite, end - t < toeTicks { theta = -toe[i][j] * (1 - (end - t) / toeTicks) }
        else { flat = (j == 0 || t - start >= heelTicks + 1) && (!end.isFinite || end - t >= toeTicks + 1) }
        if body.multi { theta = 0; flat = true }
        let turn = groundTurn(s)
        let ankle = flatAnkle(i, s) + turn.rotate(pivot(theta)) * scale
        let progress = end.isFinite ? min(1, max(0, (t - start) / max(1e-6, span))) : 0.5
        return TravelFootState(ankle: ankle, turn: (turn * body.body.pitch(-theta)).normalized, ground: turn, flat: flat,
                               support: s.position[1], stance: progress, rolled: theta)
    }
}
