import Foundation

/// One instant of the contact manifold. The force solver and radiation
/// model must both use the fluid that actually covered this patch.
struct ContactSurface {
    let pair: ContactMaterial?
    let water: FluidContact?
    let wetness: Float
    /// The radius the pair rolls on, and the lever arms in metres that the
    /// normal load resists rolling and spinning with. Zero resists nothing.
    let rollingRadius, rollingLimit: Double
    var spinLimit = 0.0
    /// A body standing still is held against starting to roll.
    var holdsStill = false
    /// With `rollingLoad`: how the travel of the point of contact takes its
    /// share of the slide, the one direction a line contact rolls along,
    /// the load in newtons the patch was sized for and its half-width in
    /// metres. See `RollingPatch`.
    var travels = false
    var lean = 0.0, load = 0.0, width = 0.0
    var track: D3?
    /// With `held`: a point that travels slower than one substep of its
    /// loads would carry it is held, not rolled. See `TurningResistance`.
    var catches = false
    /// With `shared`: a corner resists spin only with the friction its
    /// slide leaves. See `PhysicsConstraint.solve`.
    var shares = false
}

/// Immutable geometry and fluid arrays for one mechanical tick. Never
/// query the live entity table while the solver has it open for writeback.
struct ContactSurfaces {
    struct Tank {
        let id: String
        let frame: Basis
        let position: D3
        let settings: LiquidSettings
        let state: LiquidState
    }

    var profiles: [String: PhysicalMaterial] = [:]
    var terrain: TerrainStream?
    var wetness: Double = 0
    var shelters: [Entity] = []
    var sea: Ocean?
    var seconds = 0.0
    var settings = WorldPhysics()
    var tanks = [Tank]()
    var beds = BreakerBeds()
    /// Measurement only. False resists rolling as before: by relief and
    /// loss alone, once a body is already rolling, and spinning not at all.
    var resists = true
    /// Measurement only. False sizes the patch by relief alone, whatever it
    /// bears, and resists every turn about a tangent as rolling. Only with
    /// `resists`. See `RollingPatch`.
    var grows = true
    /// Measurement only. False lets the travel left at a point decide the
    /// axis however slow it is. Only with `grows`. See `TurningResistance`.
    var catches = true
    /// Measurement only. False gives two bodies that do not roll no
    /// friction against spin where they touch at one point. Only with
    /// `resists`.
    var corners = true
    /// Measurement only. False lets a corner resist spin with the whole of
    /// its friction however fast it slides. Only with `corners`.
    var shared = true
    /// Measurement only. False leaves every pair with a triangle mesh in it
    /// out of `corners`. Only with `corners`.
    var meshCorners = true

    private func fluid(at point: D3, basins: [BasinDomain]) -> FluidContact? {
        for tank in tanks {
            let p = V3(tank.frame.inverse(point - tank.position))
            let liquid = tank.settings
            guard (pointwiseMax(p, -p) - liquid.size * 0.5).max() <= 0.002,
                  let hit = tank.state.contact(at: p, settings: liquid) else { continue }
            return FluidContact(kind: .liquid, entity: tank.id, depth: hit.depth,
                                velocity: V3(tank.frame.rotate(D3(hit.velocity))), density: liquid.massDensity,
                                gravity: Double(length(liquid.gravity)),
                                surfaceTension: liquid.surfaceTension.map(Double.init) ?? settings.interfaceTension,
                                dynamicViscosity: liquid.dynamicViscosity)
        }
        var highest = -Double.infinity, selection: FluidContact?
        for basin in basins {
            let p = basin.frame.inverse(point - basin.origin)
            guard let s = basin.state.sample(at: V2(Float(p.x), Float(p.z)), settings: basin.grid),
                  Double(s.bed) <= p.y + 0.002, basin.origin.y + Double(s.bed) > highest else { continue }
            highest = basin.origin.y + Double(s.bed)
            selection = nil
            if s.depth > BasinState.dryDepth, p.y < Double(s.elevation) {
                let flow = basin.frame.rotate(D3(Double(s.velocity.x), 0, Double(s.velocity.y)))
                selection = FluidContact(kind: .basin, entity: basin.id,
                    depth: min(s.depth, Float(Double(s.elevation) - p.y)), velocity: V3(flow),
                    density: settings.waterDensity, gravity: settings.gravity, surfaceTension: settings.interfaceTension,
                    dynamicViscosity: settings.dynamicViscosity)
            }
        }
        if let selection { return selection }
        var waterline = 0.0, velocity = V3.zero
        if let sea {
            let location = SIMD2(point.x, point.z)
            if let field=sea.field3D,field.covers(location) { return field.contact(at:point,physics:settings) }
            guard point.y <= sea.level + Double(sea.reach(at: location, radius: 0, seconds: seconds)) else { return nil }
            let hit = sea.sample(x: point.x, z: point.z, seconds: seconds, beds: beds)
            waterline = hit.elevation
            velocity = hit.velocity
        } else if terrain == nil { return nil }
        guard point.y < waterline, point.y + 0.002 >= (terrain?.height(x: point.x, z: point.z) ?? -.infinity) else {
            return nil
        }
        return FluidContact(kind: .ocean, entity: nil, depth: Float(waterline - point.y), velocity: velocity,
                            density: settings.waterDensity, gravity: settings.gravity, surfaceTension: settings.interfaceTension,
                            dynamicViscosity: settings.dynamicViscosity)
    }

    /// `normal` runs from b to a. `load` is what the pair bore a moment ago,
    /// in newtons, over `rows` points of contact.
    func contact(a: RigidBody, b: RigidBody, at point: D3, basins: [BasinDomain], normal: D3? = nil,
                 load: Double = 0, rows: Int = 1) -> ContactSurface {
        let water = fluid(at: point, basins: basins)
        var film = wetness
        if water != nil { film = 1 }
        else if film > 0 && shelters.contains(where: { WeatherShelter($0, relativeTo: point).contains(.zero) }) {
            film = 0
        }
        let lhs = profiles[a.id], rhs = profiles[b.id]
        // Untagged dry contacts keep their authored rigid coefficients.
        let legacy = lhs == nil && rhs == nil && film == 0 && basins.isEmpty && sea == nil
        let patch = resists && grows ? normal.map { RollingPatch(a, b, normal: $0) } : nil
        let ra = a.rollingRadius, rb = b.rollingRadius
        let radius = patch?.radius ?? (ra > 0 && rb > 0 ? ra * rb / (ra + rb) : max(ra, rb))
        // With `corners`: a corner, or any point two bodies that do not roll
        // touch at alone, is taken as rounded on the thinner of the two, as
        // the relief of the pair flattens it: the patch a ball of that size
        // would rest on, and the friction against spin that patch gives.
        // On a triangle mesh one point is as often a vertex of the mesh
        // under a face of the body as a corner of the body. With
        // `meshCorners` it is a corner where the body meets the mesh with a
        // corner or an edge of its own, and not where a face of the body
        // rests on a peak or a ridge (Docs/Settling.md); without, a pair
        // with a mesh is left out.
        // A triangle mesh is a surface, not a thin body; a flat sheet's
        // `half` is clamped to 0.01 m for solver tolerances (PhysicsShapeBuild).
        let spanA = a.mesh == nil && a.half.min() > 0 ? a.half.min() : .infinity
        let spanB = b.mesh == nil && b.half.min() > 0 ? b.half.min() : .infinity
        let size = min(spanA, spanB)
        var corner = resists && corners && radius == 0 && rows == 1 && size.isFinite
        if corner && (a.mesh != nil || b.mesh != nil) {
            if meshCorners, let normal, (a.mesh == nil) != (b.mesh == nil) {
                corner = a.mesh == nil ? !a.flat(along: -normal) : !b.flat(along: normal)
            } else {
                corner = false
            }
        }
        if legacy && radius == 0 && !corner {
            return ContactSurface(pair: nil, water: nil, wetness: 0, rollingRadius: 0, rollingLimit: 0)
        }
        func fallback(_ rigid: RigidBody) -> PhysicalMaterial {
            var material = PhysicalMaterial.preset(.stone)
            material.friction = Double(rigid.material.friction)
            material.restitution = Double(rigid.material.restitution)
            return material
        }
        let one = lhs ?? fallback(a)
        let two = rhs ?? (b.id.isEmpty ? .preset(terrain?.footing(at: point) ?? .stone) : fallback(b))
        let pair = ContactMaterial(one, two, wetness: film)
        if corner {
            let slope = pair.roughness > 0 ? min(0.25, sqrt(pair.roughness / size)) : 0
            let spin = size * min(pair.friction, pair.spin ?? slope * pair.friction * 2 / 3)
            return ContactSurface(pair: legacy ? nil : pair, water: water, wetness: Float(film), rollingRadius: 0,
                                  rollingLimit: 0, spinLimit: spin, shares: shared)
        }
        // A deformed rolling patch shifts the center of pressure forward.
        // Bound the lever arm by local relief, material loss and traction.
        // The half-width of the patch over the rolling radius: what the
        // relief of the two surfaces flattens, to a quarter at most.
        var limit = 0.0, spin = 0.0
        if let patch {
            let slopes = patch.slopes(pair, load: load, rows: rows)
            if radius > 0 {
                limit = radius * min(pair.friction, pair.rolling ?? slopes.rolling * pair.lossFactor)
                spin = radius * min(pair.friction, pair.spin ?? slopes.spin * pair.friction)
            }
            return ContactSurface(pair: legacy ? nil : pair, water: water, wetness: Float(film), rollingRadius: radius,
                                  rollingLimit: limit, spinLimit: spin, holdsStill: true, travels: true, lean: patch.lean,
                                  load: load, width: slopes.width, track: patch.track, catches: catches)
        }
        let slope = radius > 0 && pair.roughness > 0 ? min(0.25, sqrt(pair.roughness / radius)) : 0
        if !resists {
            if slope > 0 { limit = radius * min(pair.friction, slope * pair.lossFactor) }
        } else if radius > 0 {
            // Neither can exceed what sliding friction gives at the full radius.
            let rolling = pair.rolling ?? slope * pair.lossFactor
            limit = radius * min(pair.friction, rolling)
            spin = radius * min(pair.friction, pair.spin ?? slope * pair.friction * 2 / 3)
        }
        return ContactSurface(pair: legacy ? nil : pair, water: water, wetness: Float(film),
                              rollingRadius: radius, rollingLimit: limit, spinLimit: spin, holdsStill: resists)
    }
}

extension Game {
    func contactSurfaces() -> ContactSurfaces {
        if colliderMaterials == nil {
            var profiles: [String: PhysicalMaterial] = [:]
            for id in colliders {
                guard let e = entities[id], physicalMaterialName(of: e) != nil ||
                      surfaceTag(of: e) != nil || surfaceMaterial(of: e) == .metal else { continue }
                profiles[id] = physicalMaterial(of: e)
            }
            colliderMaterials = profiles
        }
        let moisture = Double(currentEnvironment.weather?.wetness ?? 0)
        let rooms = moisture > 0 ? roomVolumeIDs.compactMap { id in
            entities[id]?.reverb?.shelter == true ? presentedEntity(id) : nil
        } : []
        if liquidIDs == nil { liquidIDs = orderedIDs.filter { entities[$0]?.liquid != nil } }
        let tanks = (liquidIDs ?? []).compactMap { id -> ContactSurfaces.Tank? in
            guard let e = entities[id], let recipe = e.liquid, let state = liquidState(id) else { return nil }
            return ContactSurfaces.Tank(id: id, frame: Basis(e), position: e.position,
                                        settings: effectiveLiquidSettings(recipe), state: state)
        }
        return ContactSurfaces(profiles: colliderMaterials ?? [:], terrain: terrain, wetness: moisture,
                               shelters: rooms, sea: liveOcean, seconds: Double(tick) * Self.timeStep,
                               settings: physics, tanks: tanks, beds: breakerBeds)
    }
}
