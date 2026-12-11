import Foundation

/// Store the launch conditions of a short sheet of water. Its shape and the
/// droplets shed by its edge can then be rebuilt at any camera or playback rate.
struct HullSplash: Codable, Equatable, Sendable {
    static let lifetime = 30
    static let capacity = 48

    let tick: Int
    let seed: UInt32
    let point: D3
    let outward, drift, wind: V3
    let speed, width: Float
    /// Only a new water entry tears into a short crown. Omit for hull and shore sheets.
    var plunge: Bool?

    func valid(at now: Int) -> Bool {
        tick >= 0 && tick <= now && now - tick < Self.lifetime && point.inWorld &&
            abs(length(outward) - 1) < 0.001 && outward.y == 0 &&
            length(drift) <= 6.001 && length(wind) <= 100 && (0...3).contains(speed) &&
            (0...0.24).contains(width)
    }

    /// Probe the waterline on the rotated hull. A wave can run up one side
    /// even when the center is moving with the swell. Only closing flow counts.
    static func launch(_ body: RigidBody, rounded: Bool, field: WaveField, tick: Int, wind: V3,
                       breakage: Float = 1, profile: [V2] = []) -> Self? {
        var seed = UInt32(truncatingIfNeeded: tick) &* 0x9e3779b9
        for byte in body.id.utf8 { seed = (seed ^ UInt32(byte)) &* 16_777_619 }
        var random = SceneryRandom(seed)
        let phase = random.unit()
        let sphere = body.radius > 0
        // Choose the steepest box axis for the vertical waterline solve.
        var x = body.basis.x * body.half.x, z = body.basis.z * body.half.z
        var y = body.basis.y * body.half.y
        if !sphere {
            if abs(body.basis.y.y) < abs(body.basis.x.y) { swap(&x, &y) }
            if abs(y.y) / y.norm < abs(body.basis.z.y) { swap(&z, &y) }
        }
        let round = rounded && abs(body.basis.y.y) >= 0.71
        // Along a tilted rim, changing height also changes XZ. Solve on the
        // posed side or meridian so each accepted point still lies on the hull.
        let vertical = sphere ? D3(0,body.radius,0) : y
        let lathed = round && !sphere && profile.count >= 2
        func crossing(_ rim: D3) -> (D3,OceanSample,D3)? {
            var low = lathed ? 0.0 : -1.0
            var high = lathed ? Double(profile.count-1) : 1.0
            var t = (low+high)*0.5
            for _ in 0..<8 {
                let arm, tangent: D3
                if lathed {
                    // A lathe profile uses literal (radius,Y) model coordinates.
                    // The rigid body's basis vectors already include half scale.
                    let i = min(Int(t),profile.count-2)
                    let a = profile[i], d = profile[i+1]-a
                    tangent = rim*Double(2*d.x) + vertical*Double(2*d.y)
                    arm = rim*Double(2*a.x) + vertical*Double(2*a.y) + tangent*(t-Double(i))
                } else {
                    let radius = sphere ? sqrt(1-t*t) : 1
                    arm = rim*radius + vertical*t
                    tangent = sphere ? vertical-rim*(t/radius) : vertical
                }
                let wave = field.sample(V2(Float(arm.x),Float(arm.z)))
                let gap = body.position.y-wave.elevation+arm.y
                if abs(gap) < 0.00001 { return (arm,wave,tangent) }
                if (gap < 0) == (vertical.y > 0) { low = t } else { high = t }
                // Newton step along the surface, falling back to bisection at
                // a grazing contact or when the tangent leaves the contour.
                let slope = dot(wave.normal,V3(tangent))
                let next = t-gap*Double(wave.normal.y/slope)
                t = next > low && next < high ? next : (low+high)*0.5
            }
            return nil
        }
        var best: Float = 0.22
        var splash: Self?
        for i in 0..<16 {
            let a = (Double(i) + Double(phase)) * (.pi / 8)
            let u = cos(a), v = sin(a)
            var rim = sphere ? D3(u,0,v)*body.radius : x*u + z*v
            if !sphere && !round { rim /= max(abs(u),abs(v)) }
            guard let (arm,wave,tangent) = crossing(rim) else { continue }
            // A box presents a flat face even at a corner. An ellipse uses
            // the inverse-scaled radial direction for its surface normal.
            let face: D3
            if sphere { face = arm }
            else if lathed {
                // Cross the meridian with the azimuth tangent before projecting.
                // On a tilted shoulder the change in radius also turns the normal.
                face = tangent.crossed(with: z*u-x*v)
                guard hypot(face.x,face.z) > 1e-6*face.norm else { continue }
            }
            else if round { face = x * (u / (x * x).sum()) + z * (v / (z * z).sum()) }
            else { face = abs(u) > abs(v) ? x * u : z * v }
            let outward = normalized(V3(Float(face.x), 0, Float(face.z)))
            let velocity = V3(body.motion.velocity(at: arm))
            let flow = wave.velocity - velocity
            let closing = max(0, -dot(flow, outward))
            let rise = max(0, dot(flow, wave.normal))
            let speed = min(3, closing + 0.85 * rise) * breakage
            // Bias toward the highest pressure, scattering adjacent sheets
            // over the impacted arc instead of emitting a ring or a fixed jet.
            let score = speed * (0.55 + 0.45 * random.unit())
            guard score > best, (body.position + arm).inWorld else { continue }
            best = score
            // A plunging rim redirects the water upward. Its downward speed
            // already drives the impact and must not also pull the spray down.
            var carry = mix(velocity, wave.velocity, 0.32)
            carry.y = wave.velocity.y
            let drift = carry * (6 / max(6, length(carry)))
            let width = min(0.24, Float(hypot(arm.x, arm.z)) * 0.31)
            splash = Self(tick: tick, seed: seed, point: body.position + arm, outward: outward,
                          drift: drift, wind: wind, speed: speed, width: width)
        }
        return splash
    }

    /// A breaking lip leaves air at the surface after the droplets fall.
    /// Stamp a spreading, advected footprint into the same crest channel
    /// the water shader uses. This survives occlusion and camera cuts.
    func depositFoam(at now: Int, anchor: SIMD2<Double>, vertices: inout [Vertex], slices: Int) {
        let age = Float(Double(now - tick) * Game.timeStep)
        let amount = softwareSmooth(0, 0.06, age) * (1 - softwareSmooth(0.14, 0.5, age))
            * softwareSmooth(0.20, 1.48, speed)
        guard amount > 0 else { return }
        let normal = V2(outward.x, outward.z)
        let velocity = V2(drift.x, drift.z) * 0.38 + normal * (0.26 + 0.39 * speed)
        let center = V2(SIMD2(point.x, point.z) - anchor) + velocity * age
        let distance = (center * center).sum().squareRoot()
        guard distance < 22 else { return }
        let span = width * (1.25 + age) + 0.13
        let depth = 0.14 + 0.38 * age + 0.04 * speed
        let radius = max(span, depth)
        let units = Float(slices) / (2 * .pi)
        let facing = Int((atan2f(center.x, center.y) * units).rounded())
        let arc = distance <= radius ? slices / 2 : Int(asinf(radius / distance) * units) + 1
        let start = facing - arc + slices
        let end = min(start + slices, start + 2 * arc + 1)
        let tangent = V2(-normal.y, normal.x)
        for row in stride(from: 1, to: vertices.count, by: slices) {
            let r = vertices[row].position.z
            if r < distance - radius { continue }
            if r > distance + radius { break }
            for column in start..<end {
                let index = row + (column % slices)
                let p = vertices[index].position
                let q = V2(p.x, p.z) - center
                let a = (q * tangent).sum() / span, b = (q * normal).sum() / depth
                let coverage = amount * (1 - softwareSmooth(0.04, 1, a*a + b*b))
                let current = vertices[index].uv.x
                vertices[index].uv.x = current + (1 - current) * coverage * 0.62
            }
        }
    }

    /// Closed form of dv/dt = gravity + drag * (wind - v). Tiny droplets
    /// entrain faster than the heavier sheet. Time is measured from launch.
    func flight(_ initial: V3, drag: Float, time: Float,
                gravity: Float = Float(WorldPhysics.standardGravity)) -> (position: V3, velocity: V3) {
        let terminal = wind - V3(0, gravity / drag, 0)
        let loss = -expm1f(-drag * time)
        let position = initial * (loss / drag) + terminal * (time - loss / drag)
        return (position, mix(initial, terminal, loss))
    }

    func append(to mesh: inout MeshBuilder, at now: Int, camera: Camera, field: WaveField, amount: Float) {
        let origin = V3(point - camera.position)
        guard now > tick, length(origin) < min(24, camera.far + 3), dot(camera.forward, origin) > -3 else { return }
        let t = Float(Double(now - tick) * Game.timeStep)
        let strength = amount * softwareSmooth(0.2, 1.2, speed)
        let size = strength.squareRoot() * (1 - softwareSmooth(0.32, 0.5, t))
        guard size > 0 else { return }
        var random = SceneryRandom(seed)
        let up = V3(0, 1, 0), side = cross(up, outward)
        let lift = min(1.9, 0.4 + speed * 0.83)
        let ejection = min(1.8, 0.22 + speed * 0.52)
        let jet = drift + outward * ejection
        // A hard hit opens laterally. The supporting film tears before its
        // airborne drops fall back, instead of holding a triangular sheet.
        let burst = plunge == true ? softwareSmooth(0.69, 1.55, speed) : 0
        let span = width * (0.55 + 0.45 * random.unit()) * (1 + t)
        // u selects the local coverage in the precipitation pass. Hold that
        // fraction across the cross section as v fades through the two ends.
        func coverage(_ opacity: Float, _ v: Float) -> V2 {
            V2(0.5 + 0.5 * v * (1 - opacity), v)
        }

        // Loft an irregular, translucent lip from the current surface to
        // the ballistic leading edge. Fade into the sea and across the tip.
        if t < 0.32 {
            var previous: Float = 0
            for i in 0...12 {
                let u = Float(i) / 6 - 1
                let tear = random.signed()
                let taper = (1 - u * u) * (0.78 + (0.38 + 0.34 * burst) * tear)
                var launch = jet + up * (lift * (0.45 + 0.55 * taper))
                launch += (side * u - outward * (0.4 * u * u + 0.22 * tear)) * (burst * ejection * 0.48)
                let flight = flight(launch, drag: 0.48, time: t, gravity: field.sea.gravity)
                let arc = side * (span * u) - outward * (0.15 * span * u * u)
                let tip = origin + arc + flight.position
                let water = field.sample(V2(tip.x, tip.z))
                let surface = Float(water.elevation - camera.position.y)
                let height = max(0, tip.y - surface) * size * (1 - u * u)
                // Keep the trailing edge in the wake as the leading edge
                // travels outward. A spent sheet contracts to zero area.
                let run = min(0.25, ejection * t * (0.8 - 0.46 * burst)) * softwareSmooth(0.005, 0.045, height)
                var root = tip - outward * run
                let base = field.sample(V2(root.x, root.z))
                root.y = Float(base.elevation - camera.position.y) - 0.006
                let crown = V3(tip.x, surface + height, tip.z)
                let ridge = mix(root, crown, 0.61) + (up * 0.12 - outward * (0.16 * burst)) * height
                let opacity = (0.32 - 0.235 * burst) * taper * size * softwareSmooth(0.004, 0.029, height)
                    * (1 - softwareSmooth(0.17 - 0.13 * burst, 0.32 - 0.19 * burst, t))
                let i0 = UInt32(mesh.vertices.count)
                mesh.vertices.append(Vertex(position: root, normal: base.normal, uv: V2(0.5, 0)))
                mesh.vertices.append(Vertex(position: ridge, normal: up, uv: coverage(opacity, 0.59)))
                mesh.vertices.append(Vertex(position: crown, normal: up, uv: coverage(opacity, 1)))
                if i > 0 && (opacity > 0 || previous > 0) {
                    mesh.quad(i0 - 3, i0 - 2, i0 + 1, i0)
                    mesh.quad(i0 - 2, i0 - 1, i0 + 2, i0 + 1)
                }
                previous = opacity
            }
        }

        // Closed, velocity-aligned drops retain their shape and parallax
        // when the camera changes. Use a separate stream so the end of the
        // sheet cannot change the flight of drops still in the air.
        var drops = SceneryRandom(seed ^ 0x847f2a51)
        for _ in 0..<12 {
            let u = drops.signed()
            let launch = jet + up * (lift * (0.78 + drops.unit() * 0.78))
                + side * (u * 0.48) + outward * (0.37 * drops.signed())
            let r = (0.0018 + 0.0035 * drops.unit()) * size * (1 - 0.18 * burst)
            let flight = flight(launch, drag: 0.7 + drops.unit() * 1.5, time: t, gravity: field.sea.gravity)
            let p = origin + side * (span * u) + flight.position
            guard p.y > Float(field.sample(V2(p.x, p.z)).elevation - camera.position.y) else { continue }
            let axis = normalized(flight.velocity)
            let a = normalized(cross(axis, abs(axis.y) > 0.9 ? side : up)) * r
            let b = cross(axis, a)
            let stretch = axis * (r + min(r * 2, length(flight.velocity) * 0.003))
            let i = UInt32(mesh.vertices.count)
            mesh.vertices.append(Vertex(position: p - stretch, normal: -axis, uv: V2(0.5, 0)))
            let opacity = 0.44 * size
            mesh.vertices.append(Vertex(position: p + stretch, normal: axis, uv: coverage(opacity, 1)))
            for j: UInt32 in 0..<4 {
                let delta: V3 = j == 0 ? a : j == 1 ? b : j == 2 ? -a : -b
                mesh.vertices.append(Vertex(position: p + delta, normal: delta / r, uv: coverage(opacity, 0.58)))
                let k = i + 2 + j, next = i + 2 + (j + 1) % 4
                mesh.triangle(i, next, k)
                mesh.triangle(i + 1, k, next)
            }
        }
    }
}

extension Game {
    // Match the shoreline's opaque-surface filter without building render
    // meshes on the physics clock. The buoyant collider belongs to the root.
    private func hasSprayHull(_ hull: Entity) -> Bool {
        guard hull.hair == nil, hull.garment == nil, (hull.alphaCutoff ?? 0) == 0 else { return false }
        guard let model = assets.models[hull.mesh] else {
            return hull.shading == nil || hull.shading == .standard
        }
        return model.parts.enumerated().contains { index, part in
            let profile = hull.partShading?[index] ?? hull.shading
            return (profile?.kind ?? part.material.kind) == .standard &&
                (hull.alphaCutoff ?? part.material.alphaCutoff) == 0
        }
    }

    func advanceOceanSpray(from previous: CharacterController?, entries: [OceanEntry]) {
        guard let ocean = liveOcean, (ocean.spray ?? 0) > 0 else { return }
        oceanSpray.removeAll { tick - $0.tick >= HullSplash.lifetime }
        if let previous, let entry = playerEntry(from: previous, sea: ocean) { splash(entry) }
        for entry in entries { splash(entry) }
        guard tick.isMultiple(of: 2), oceanSpray.count < HullSplash.capacity else { return }
        let ids = colliders
        var probes = 0, launches = 0
        for n in ids.indices {
            // Rotate priority so crowded scenes share the finite probe budget.
            let id = ids[(tick / 2 + n) % ids.count]
            guard let entity = entities[id], entity.body?.displacesWater == true,
                  entity.hidden != true, entity.fragment == nil else { continue }
            if ocean.field3D?.report.bodies[id] != nil {continue}
            let breakage = shoreResponse(entity, surface: surfaceMaterial(of: entity)).breakage
            guard breakage > 0, hasSprayHull(entity) else { continue }
            var body = RigidBody(entity)
            body.motion = Physics.inheritedMotion(entity, in: entities)
            let band = ocean.reach(at:SIMD2(body.position.x,body.position.z),radius:Float(body.half.norm),
                                   seconds:Double(tick)*Game.timeStep)
            guard abs(body.position.y - ocean.level) < body.extent.y + Double(band) else { continue }
            let center = SIMD2(body.position.x,body.position.z)
            let assembly = compoundWaterline(id)
            let field = WaveField(ocean, anchor: center, seconds: Double(tick) * Game.timeStep,
                                  returning: assembly == nil ? [:] : runoff(near:center,in:ocean), beds: breakerBeds)
            let shape = shapes[entity.mesh], kind = shape?.kind ?? entity.mesh
            let wind = weather(at: body.position)?.wind ?? .zero
            let splash: HullSplash?
            if let assembly {
                splash = compoundSpray(body, members:assembly, field:field, wind:wind)
            } else {
                splash = HullSplash.launch(body, rounded: kind == "lathe" || kind == "cylinder",
                                            field: field, tick: tick, wind: wind, breakage: breakage,
                                            profile: kind == "lathe" ? shape?.profile ?? [] : [])
            }
            if let splash {
                oceanSpray.append(splash)
                launches += 1
            }
            probes += 1
            if probes == 12 || launches == 3 || oceanSpray.count >= HullSplash.capacity { break }
        }
    }

    /// A bare hull rim may be inside a tire. Use an exposed pressure
    /// segment as the origin, never a centroid buried between two faces.
    private func compoundSpray(_ body: RigidBody, members: [String], field: WaveField, wind: V3) -> HullSplash? {
        guard (dragWork[body.id]?.oceanEnergy ?? 0) > 0 else { return nil }
        let faces = oceanObstacles(field.sea,eye:body.position,clock:poseClock,candidates:members)
        let origin = D3(body.position.x,field.sea.level,body.position.z)
        var best = 0.0
        var jet: HullSplash?
        for face in faces {
            let work = OceanContact.pressure([face],field:field)
            let energy = work.flow.energy * Double(face.response.breakage)
            let n = work.peakNormal, p = work.peakPoint
            guard energy > best, abs(n.y) < 0.96 else { continue }
            let position = origin + D3(p)
            let arm = position-body.position
            let velocity = V3(body.motion.velocity(at:arm))
            let wave = field.sample(V2(p.x,p.z))
            let relative = wave.velocity-velocity
            let lift = max(0,dot(relative,wave.normal))
            let speed = min(3,max(0,-dot(relative,n)) + 0.85*lift) * face.response.breakage
            guard speed > 0.22, position.inWorld else { continue }
            var carry = mix(velocity,wave.velocity,0.32)
            carry.y = wave.velocity.y
            let seed = face.id.utf8.reduce(UInt32(truncatingIfNeeded:tick) &* 0x9e3779b9) {
                ($0 ^ UInt32($1)) &* 16_777_619
            }
            best = energy
            jet = HullSplash(tick:tick,seed:seed,point:position,outward:normalized(V3(n.x,0,n.z)),
                             drift:carry*(6/max(6,length(carry))),wind:wind,speed:speed,
                             width:min(0.24,Float(hypot(arm.x,arm.z))*0.31))
        }
        return jet
    }

    func oceanSprayDraw(camera: Camera) -> Draw? {
        let coast = oceanSurface?.contact?.spray ?? []
        guard !oceanSpray.isEmpty || !coast.isEmpty, let ocean = liveOcean,
              let amount = ocean.spray, amount > 0 else { return nil }
        let field = WaveField(ocean, anchor: SIMD2(camera.position.x, camera.position.z),
                              seconds: Double(tick) * Game.timeStep, returning: breakerStates, beds: breakerBeds)
        var mesh = MeshBuilder(vertices: 960, triangles: 1248)
        for splash in oceanSpray {
            splash.append(to: &mesh, at: tick, camera: camera, field: field, amount: amount)
        }
        for splash in coast {
            splash.append(to: &mesh, at: tick, camera: camera, field: field, amount: amount * 0.84)
        }
        guard !mesh.indices.isEmpty else { return nil }
        return Draw(mesh: mesh.build(), material: Material(kind: .rain), offset: .zero)
    }
}
