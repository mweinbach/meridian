import Foundation

/// A one-tick crossing. Only its HullSplash records need to survive a save.
struct OceanEntry {
    let point: D3
    let water: OceanSample
    let velocity: V3
    let width: Float
    var body: String?
    var bootSide: V3?

    /// A fast stone can be entirely above the surface at one tick and below
    /// it at the next. Sweep the sphere bottom or the oriented box corners
    /// against the incoming wave on the accepted physics step.
    static func crossing(from entity: Entity, to body: RigidBody, sea: Ocean, seconds: Double,
                         beds: BreakerBeds = [:]) -> Self? {
        guard !body.material.displacesWater, entity.hidden != true, entity.fragment == nil else { return nil }
        let location = SIMD2(body.position.x,body.position.z)
        let band = Double(sea.reach(at:location,radius:Float(body.half.norm),seconds:seconds + Game.timeStep))
        guard body.position.y - body.extent.y <= sea.level + band,
              entity.position.y + body.half.norm >= sea.level - band else { return nil }
        let old = RigidBody(entity)
        let field = WaveField(sea, anchor: SIMD2(body.position.x, body.position.z), seconds: seconds + Game.timeStep, beds: beds)
        func gap(_ p: D3, ago: Float) -> Double {
            let q = p - body.position
            return p.y - sea.level - Double(field.height(V2(Float(q.x), Float(q.z)), history: ago))
        }

        // Start with the bottom centre so a flat box striking level water
        // doesn't throw a splash from an arbitrary corner.
        let sphere = body.radius > 0
        var fraction = Double.infinity, point = D3.zero, velocity = V3.zero
        for i in 0..<(sphere ? 1 : 9) {
            let local = i == 0 ? D3(0, -body.half.y, 0) :
                body.half * D3(i & 1 == 0 ? -1 : 1, i & 2 == 0 ? -1 : 1, i & 4 == 0 ? -1 : 1)
            let a = old.position + (sphere ? D3(0, -body.radius, 0) : old.basis.rotate(local))
            let b = body.position + (sphere ? D3(0, -body.radius, 0) : body.basis.rotate(local))
            let start = gap(a, ago: Float(Game.timeStep))
            guard start >= 0 else { return nil } // already partly immersed
            let end = gap(b, ago: 0)
            guard end < 0 else { continue }
            let t = start / (start - end)
            if t < fraction {
                fraction = t
                point = a + (b - a) * t
                velocity = V3((b - a) / Game.timeStep)
            }
        }
        guard fraction.isFinite else { return nil }
        let wave = sea.sample(x: point.x, z: point.z, seconds: seconds + fraction * Game.timeStep, beds: beds)
        let radius = sphere ? body.radius : min(body.half.x, body.half.z)
        return Self(point: D3(point.x, wave.elevation, point.z), water: wave, velocity: velocity,
                    width: min(0.20, Float(radius) * 0.72), body: body.id)
    }
}

extension Game {
    func playerEntry(from before: CharacterController, sea: Ocean) -> OceanEntry? {
        guard let player, !before.swimming else { return nil }
        let delta = player.feet - before.feet
        let velocity = V3(delta / Game.timeStep)
        let now = Double(tick) * Self.timeStep
        if !before.grounded || !player.grounded {
            // Swimming engages at chest depth. Detect the feet breaking
            // through the surface first, without changing controller motion.
            let band = sea.reach(at:SIMD2(player.feet.x,player.feet.z),radius:0.17,seconds:now)
            guard delta.y < 0, player.feet.y <= sea.level + Double(band) else { return nil }
            let a = sea.sample(x: before.feet.x, z: before.feet.z, seconds: now - Self.timeStep, beds: breakerBeds)
            let b = sea.sample(x: player.feet.x, z: player.feet.z, seconds: now, beds: breakerBeds)
            let start = before.feet.y - a.elevation, end = player.feet.y - b.elevation
            guard start >= 0, end < 0 else { return nil }
            let t = start / (start - end)
            let p = before.feet + delta * t
            let wave = sea.sample(x: p.x, z: p.z, seconds: now + (t - 1) * Self.timeStep, beds: breakerBeds)
            return OceanEntry(point: D3(p.x, wave.elevation, p.z), water: wave, velocity: velocity, width: 0.17)
        }

        guard let step = lastFootfall, step.tick == tick, !step.landing else { return nil }
        let p = step.point
        let wave = sea.sample(x: p.x, z: p.z, seconds: now, beds: breakerBeds)
        let depth = Float(wave.elevation - p.y)
        guard depth > 0, depth < 0.48 else { return nil }
        // A skim displaces little water. A deep plant dissipates underwater.
        let strength = softwareSmooth(0, 0.045, depth) * (1 - softwareSmooth(0.22, 0.48, depth))
        let stamp = V3(velocity.x * 0.22, -step.force * 1.32, velocity.z * 0.22) * strength
        let yaw = player.gait.heading ?? camera.yaw
        let right = V3(cosf(yaw), 0, sinf(yaw))
        return OceanEntry(point: D3(p.x, wave.elevation, p.z), water: wave, velocity: stamp,
                          width: 0.075, bootSide: step.left ? -right : right)
    }

    func splash(_ entry: OceanEntry) {
        let relative = entry.velocity - entry.water.velocity
        let closing = -dot(relative, entry.water.normal)
        guard closing > 0.22, entry.point.inWorld else { return }
        let response = entry.body.flatMap { entities[$0] }.map { shoreResponse($0, surface: surfaceMaterial(of: $0)).breakage } ?? 1
        let horizontal = V3(relative.x, 0, relative.z)
        let energy = min(3, 0.84 * closing + 0.14 * length(horizontal)) * response
        guard energy > 0.20 else { return }
        var carry = mix(entry.velocity, entry.water.velocity, 0.58)
        carry.y = entry.water.velocity.y
        let drift = carry * (6 / max(6, length(carry)))
        let wind = weather(at: entry.point)?.wind ?? .zero
        var id = UInt32(truncatingIfNeeded: tick) &* 0x9e3779b9
        for byte in (entry.body ?? "player").utf8 { id = (id ^ UInt32(byte)) &* 16777619 }
        var random = SceneryRandom(id)
        // A boot ejects to the outside. A plunge opens an irregular crown,
        // swept forward by the incoming velocity. Use the shared spray cap.
        let count = entry.bootSide == nil ? min(6, 3 + Int(entry.width * 23)) : 1
        let sector = 2 * Float.pi / Float(count)
        let phase = sector * random.unit()
        for i in 0..<count {
            guard oceanSpray.count < HullSplash.capacity else { return }
            let angle = phase + (Float(i) + 0.23 * random.signed()) * sector
            let radial = entry.bootSide ?? V3(cosf(angle), 0, sinf(angle))
            let outward = normalized(radial + horizontal * (0.32 / max(1, length(horizontal))))
            let speed = count == 1 ? energy : energy * (0.61 + 0.22 * random.signed())
            guard speed > 0.20 else { continue }
            let width = count == 1 ? entry.width : entry.width * (0.90 + 0.14 * random.signed())
            oceanSpray.append(HullSplash(tick: tick, seed: id, point: entry.point, outward: outward,
                                         drift: drift, wind: wind, speed: speed, width: width,
                                         plunge: entry.bootSide == nil ? true : nil))
            id &+= 0x9e3779b9
        }
    }
}
