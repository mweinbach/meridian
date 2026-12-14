import Foundation

/// Steers the root along a route: the travel direction chases a point a
/// little ahead on the route at a limited turn rate, so corners round off;
/// the speed follows the profile, eases up from rest and brakes to stop
/// at the end, slows on slopes, and drops while the body turns to face a
/// new direction, so a sharp reversal becomes a turn on the spot.
struct TravelRouteSim {
    let path: RecipePath
    let ground: TravelGround
    let gaits: TravelGaits
    let recipe: TravelRecipe
    /// Model forward as a facing yaw: entity yaw = facing yaw − this.
    let modelYaw: Double
    let quadruped: Bool
    /// Radius the feet sit from the root, for stepping while turning in place.
    let footRadius: Double

    static let maximumTicks = 36_000

    func cruise(at s: Double) -> Double {
        if let table = recipe.speeds, !table.isEmpty {
            if s <= table[0][0] { return table[0][1] }
            for (a, b) in zip(table, table.dropFirst()) where s <= b[0] {
                let u = (s - a[0]) / max(1e-9, b[0] - a[0])
                return a[1] + (b[1] - a[1]) * u
            }
            return table[table.count - 1][1]
        }
        return recipe.speed ?? gaits.cruise
    }

    /// The fastest the root may go at route distance `s` and still follow
    /// the bends ahead within the turn rate: each bend's speed is the turn
    /// rate times its radius, and the root brakes in time to reach it.
    func cornerSpeed(from s: Double, speed v: Double, turnRate: Double, decel: Double) -> Double {
        let chord = 0.25, window = v * v / (2 * decel) + 1
        var best = Double.infinity, a = s, last: Double?
        while a + chord <= min(path.total, s + window) {
            let d = (path.point(at: a + chord) - path.point(at: a)) * D3(1, 0, 1)
            if norm(d) > 1e-6 {
                let yaw = headingYaw(d)
                if let last {
                    let bend = abs(wrapAngle(yaw - last))
                    if bend > 1e-4 { best = min(best, (pow(turnRate * chord / bend, 2) + 2 * decel * max(0, a - s)).squareRoot()) }
                }
                last = yaw
            }
            a += chord
        }
        return best
    }

    /// Simulate from the entity's place and facing until the root stops at the end.
    func run(start: D3, yaw startYaw: Double, lookAt: D3?) throws -> TravelRoot {
        let dt = 1.0 / 60
        let accel = recipe.acceleration ?? (quadruped ? 2.5 : 1.6), decel = recipe.deceleration ?? (quadruped ? 3 : 2)
        let turnRate = recipe.turnRate ?? (quadruped ? 2.2 : 2.6)
        guard accel > 0, decel > 0, turnRate > 0, accel.isFinite, decel.isFinite, turnRate.isFinite else {
            throw TrackError("acceleration, deceleration and turnRate must be positive")
        }
        let stop = recipe.stopAtEnd ?? true
        let offset = recipe.facingOffset ?? 0
        var root = TravelRoot()
        var p = start
        var facing = startYaw + modelYaw
        // Facing the route, travel starts along the body and the body turns first;
        // facing a target or a held yaw, travel starts straight along the route.
        var heading = facing - offset
        if (recipe.facing ?? .path) != .path {
            let first = (path.point(at: min(path.total, 0.3)) - start) * D3(1, 0, 1)
            if norm(first) > 1e-4 { heading = headingYaw(first) }
        }
        var v = (recipe.startFromRest ?? true) ? 0 : cruise(at: 0)
        var s = 0.0
        let total = path.total
        let fixedYaw = (recipe.yaw ?? startYaw) + modelYaw
        var k = 0
        while true {
            // Progress: the nearest route point just ahead of the last one.
            var best = s, bestD = Double.infinity
            var probe = max(0, s - 0.3)
            while probe <= min(total, s + 1.5) {
                let d = norm((path.point(at: probe) - p) * D3(1, 0, 1))
                if d < bestD { bestD = d; best = probe }
                probe += 0.02
            }
            s = max(s, best)
            let lookahead = 0.3 + 0.45 * v
            let endPoint = path.point(at: total)
            let flatGap = (endPoint - p) * D3(1, 0, 1)
            let remaining = total - s < lookahead + 0.2 ? norm(flatGap) : total - s + norm((path.point(at: s) - p) * D3(1, 0, 1))
            let aim = total - s < lookahead ? endPoint : path.point(at: s + lookahead)
            let toward = (aim - p) * D3(1, 0, 1)
            var desired = heading
            if norm(toward) > 1e-4 { desired = headingYaw(toward) }
            // Facing: along the travel direction, at a target, or held.
            var wantFacing: Double
            switch recipe.facing ?? .path {
            case .path: wantFacing = desired + offset
            case .target:
                let look = ((lookAt ?? p) - p) * D3(1, 0, 1)
                wantFacing = norm(look) > 1e-3 ? headingYaw(look) : facing
            case .fixed: wantFacing = fixedYaw
            }
            let turnStep = turnRate * dt
            let facingError = wrapAngle(wantFacing - facing)
            let newFacing = facing + min(turnStep, max(-turnStep, facingError))
            let headingError = wrapAngle(desired - heading)
            heading += min(turnStep, max(-turnStep, headingError))
            // Speed: profile, slowed by heading error and slopes, braking to the end.
            let ahead = headingDirection(heading)
            let here = ground.height(p, near: p.y), there = ground.height(p + ahead * 0.5, near: p.y)
            let slope = (there - here) / 0.5
            let slopeFactor = slope > 0 ? max(0.55, 1 / (1 + 1.6 * slope)) : max(0.7, 1 / (1 - 0.8 * slope))
            let align = max(0, cos(headingError)), body = (recipe.facing ?? .path) == .path ? max(0, cos(facingError)) : 1
            var cap = cruise(at: s) * slopeFactor * align * align * body
            cap = min(cap, cornerSpeed(from: s, speed: v, turnRate: turnRate, decel: decel))
            if stop { cap = min(cap, (2 * decel * max(0, remaining - 0.004)).squareRoot()) }
            v = v < cap ? min(cap, v + accel * dt) : max(cap, v - decel * 1.5 * dt)
            root.position.append(p)
            root.yaw.append(facing - modelYaw)
            root.speed.append(v)
            root.spin.append((newFacing - facing) / dt)
            facing = newFacing
            var move = ahead * (v * dt)
            if stop, remaining <= v * dt + 0.004 { move = flatGap; v = 0 }
            p += move
            p.y = path.point(at: s).y
            k += 1
            let settled = abs(facingError) < 0.01 || (recipe.facing ?? .path) == .path
            if stop && remaining < 0.005 && v < 1e-6 && settled { root.stop = k; break }
            if !stop && (s >= total - 0.02 || norm(flatGap) <= v * dt) { root.stop = k; break }
            guard k < Self.maximumTicks else { throw TrackError("The route takes longer than \(Self.maximumTicks) ticks; shorten it or raise speed") }
        }
        root.position.append(p)
        root.yaw.append(facing - modelYaw)
        root.speed.append(stop ? 0 : v)
        root.spin.append(0)
        return root
    }
}
