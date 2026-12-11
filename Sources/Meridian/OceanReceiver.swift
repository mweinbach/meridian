import Foundation

/// Pressure on a particular piece of coast. The local load is expressed in
/// metres from origin with world axes. The response point is in world space.
public struct OceanReceiver: Encodable, Sendable {
    public let origin: D3
    public let body: String?
    public let breaker: Int?
    public let water: FluidRadiation
    public let response: LiquidResonance
    var propagation: AcousticPath?
}

package struct OceanTransfers {
    package var receivers = [OceanReceiver]()
    package var returns = [(slot: Int, flow: FluidRadiation)]()
    package var spent = [String: Double]()
    var boundariesOnly = false

    /// Evaluate direct occlusion in descending order of unobstructed level.
    /// Once the next upper bound cannot enter the mix, no later one can.
    /// Trace reflected paths only for the audible set. One ray solution
    /// serves the fluid pressure and the member vibrating at that point.
    mutating func select(in game: Game, listener: D3) {
        guard !receivers.isEmpty else { return }
        let medium = game.soundMedium(at: listener)
        var ranked = [(index: Int, upper: Float)]()
        for (i, hit) in receivers.enumerated() {
            let distance = Float((hit.water.point - listener).norm)
            guard distance < 64 else { continue }
            let wet = FluidSoundSource.level(hit.water, distance: distance, physics: game.physics,
                                             submerged: medium.isLiquid)
            let dry = ContactResonator(hit.response, air: game.physics, seed: 1).strength / max(1,distance)
            let upper = hypotf(wet,dry)
            if upper > 1e-6 { ranked.append((i,upper)) }
        }
        ranked.sort { $0.upper == $1.upper ? $0.index < $1.index : $0.upper > $1.upper }
        var selected = [(level: Float, hit: OceanReceiver)]()
        let limit = FluidMixer.maximumSources
        for (i, upper) in ranked {
            if selected.count == limit && upper <= selected[limit-1].level { break }
            var hit = receivers[i]
            let path = game.acousticPath(from: listener, to: hit.water.point, clearance: 0.12,
                                         excluding: hit.body, and: hit.response.input.collider,
                                         includeReflections: false, atInterface: true)
            let level = upper * path.transmission.gain
            if selected.count == limit && level <= selected[limit-1].level { continue }
            hit.propagation = path
            let at = selected.firstIndex { $0.level < level } ?? selected.endIndex
            selected.insert((level,hit),at:at)
            if selected.count > limit { selected.removeLast() }
        }
        receivers = selected.map { item in
            var hit = item.hit
            hit.propagation?.reflections = game.reflectedPaths(from: listener, to: hit.water.point, excluding: hit.body,
                and: hit.response.input.collider, medium: medium, emittingNormal: D3(0,medium.isLiquid ? -1 : 1,0))
            return hit
        }
    }
}

extension OceanPressure {
    func radiation(at origin: D3, in physics: WorldPhysics, scale: Double = 1,
                   coupling: Double = 1) -> FluidRadiation? {
        guard let volume = flow.effectiveVolume else { return nil }
        // The active cross-section is Q/v. A spreading sheet breaks up at
        // its shorter scale, not the length of the whole shoreline.
        let rate = volume * scale / Game.timeStep
        let power = flow.energy * scale / Game.timeStep
        let area = rate / sqrt(2 * power / (physics.waterDensity * rate))
        return FluidRadiation(point: origin + D3(flow.center), power: power, volumeRate: rate,
                              head: head, density: physics.waterDensity, gravity: physics.gravity,
                              surfaceTension: physics.interfaceTension,
                              lengthScale: max(0.001, min(sqrt(area), 2*head)),
                              exposure: flow.exposure, coupling: coupling, airPressure: physics.airPressure,
                              dynamicViscosity: physics.dynamicViscosity)
    }
}

extension Game {
    var contactOcean: Ocean? {
        guard var sea = liveOcean else { return nil }
        if !sea.hasCoastalSurface, sea.gravity > 0 { sea.hasReceivers = !oceanMembers.isEmpty }
        return sea
    }

    /// Use authored physical properties, including inherited material maps.
    /// A visual surface label alone can still drive the legacy surf ambience.
    package var oceanMembers: [String] {
        if let cachedOceanMembers { return cachedOceanMembers }
        let ids = orderedIDs.filter { id in
            guard let e = entities[id], !e.isFluid, e.body?.kind != .trigger else { return false }
            return physicalMaterialName(of: e) != nil || e.wallThickness != nil || e.vibration != nil ||
                   e.body?.displacesWater == true
        }
        cachedOceanMembers = ids
        return ids
    }

    func resolvesShore(_ bed: BreakerBed) -> Bool {
        !bed.struckObjects.isDisjoint(with: oceanMembers)
    }

    public func oceanReceivers(involving filter: String? = nil) -> [OceanReceiver] {
        oceanTransfers(involving: filter).receivers
    }

    /// The submerged drag of a moving assembly is already paid by the rigid
    /// solver. Split out only the part intercepted by its wet contact lines.
    /// The rest remains a single wake at the measured drag centroid.
    package func oceanTransfers(involving filter: String?, listener: D3? = nil,
                                contacts: Set<String>? = nil) -> OceanTransfers {
        var result = OceanTransfers(boundariesOnly: contacts != nil)
        guard let ocean = contactOcean, ocean.gravity > 0,
              ocean.field3D != nil || !oceanMembers.isEmpty else { return result }
        let clock = poseClock
        let selected = contacts ?? filter.map { Set([$0]) }
        // Even when listening to one fixture, apportion its owner's
        // finite drag budget over every sibling at the waterline.
        let owners = Set((selected ?? []).compactMap { id in
            entities[id].flatMap { Physics.dynamicOwner($0, in: entities) }
        })
        let beds = breakerBeds
        var active = [Int:BreakerFlow]()
        for index in beds.keys.sorted() {
            let bed = beds[index]!
            let age = bed.wave.age(at: tick)
            guard age > 0, age <= bed.wave.duration + 3.58,
                  listener.map({ ($0-bed.origin).norm < 64 + Double(bed.cell)*128 }) ?? true else { continue }
            let localTick = Int((age*60).rounded())
            var state = breakerStates.removeValue(forKey: index) ?? BreakerFlow(bed: bed)
            state.advance(to: localTick, ocean: ocean, strike: tick-localTick, beds: beds)
            breakerStates[index] = state
            active[index] = state
        }

        func receive(_ work: OceanPressure, on id: String, at origin: D3, fraction: Double = 1,
                     owner: String? = nil, breaker: Int? = nil) {
            // Solo follows a whole dynamic assembly. Explicit face lists
            // can isolate the shell beneath a separate rubber fixture.
            if let contacts, !contacts.contains(id) { return }
            if let filter, filter != id && filter != owner { return }
            guard let face = presentedEntity(id) else { return }
            let material = physicalMaterial(of: face)
            let coupling = material.liquidTransfer(density: physics.waterDensity).splash
            guard let load = work.load(on: id, fraction: fraction, coupling: coupling),
                  let water = work.radiation(at: origin, in: physics, scale: fraction, coupling: coupling) else { return }
            let point = origin + D3(load.point)
            let member = oceanRadiator(face, owner: owner, at: point, normal: load.normal)
            let source = breaker.map { "ocean/sheet/\($0)" } ?? "ocean"
            let immersion=owner.flatMap { ocean.field3D?.report.bodies[$0]?.fraction ?? dragWork[$0]?.oceanImmersion }
            let response = LiquidResonance(source: source, load: load, point: point, normal: D3(load.normal),
                                           receiver: member, density: physics.waterDensity, physics: physics,
                                           immersion: immersion ?? 0)
            result.receivers.append(OceanReceiver(origin: origin, body: owner, breaker: breaker,
                                                  water: water, response: response))
        }

        var sites = [OceanPressureSite]()
        if let grid=ocean.field3D {
            for impact in grid.report.impacts {
                let work=OceanPressure(impact)
                if let id=impact.entity {
                    receive(work,on:id,at:impact.point,owner:impact.body)
                } else if selected==nil, let water=work.radiation(at:impact.point,in:physics) {
                    result.returns.append((-1,water))
                }
            }
        }
        for id in oceanMembers {
            if ocean.field3D?.participating.contains(id)==true { continue }
            guard let e = entities[id] else { continue }
            let owner = Physics.dynamicOwner(e, in: entities)
            if let selected, !selected.contains(id), !(owner.map(owners.contains) ?? false) { continue }
            if let owner {
                guard (dragWork[owner]?.oceanEnergy ?? 0) > 0 else { continue }
                result.spent[owner] = 0
            }
            guard let solid = presentedEntity(id), solid.hidden != true else { continue }
            // Model coordinates can be relative to a remote export pivot.
            // Centre the local pressure survey on the actual geometry.
            var pivot = solid.position
            if let bounds = shellBounds(solid.mesh) {
                let local = (bounds.low+bounds.high)*solid.visualScale*0.5
                pivot += Basis(solid).rotate(D3(local))
            }
            let origin = D3(pivot.x, ocean.level, pivot.z)
            if let listener, let mesh = assets.meshes[e.mesh],
               (listener-origin).norm > 64 + Double(mesh.radius * solid.visualScale.max()) { continue }
            let walls = oceanObstacles(ocean, eye: origin, clock: clock, candidates: [id])
            guard !walls.isEmpty else { continue }
            sites.append(OceanPressureSite(id:id,owner:owner,origin:origin,walls:walls))
        }
        let pressure = OceanPressureSite.measure(sites,sea:ocean,seconds:Double(tick)*Self.timeStep,
                                                 returning:active,beds:beds)
        typealias Entry = (id: String, origin: D3, pressure: OceanPressure)
        var moving = [String:[Entry]]()
        for (site,work) in zip(sites,pressure) where work.flow.energy > 0 {
            if let owner = site.owner {
                moving[owner, default: []].append((site.id,site.origin,work))
            } else {
                receive(work, on: site.id, at: site.origin)
            }
        }
        for owner in moving.keys.sorted() {
            guard let drag = dragWork[owner], let hits = moving[owner] else { continue }
            let total = hits.reduce(0.0) { $0 + $1.pressure.flow.energy }
            let impulse = hits.reduce(0.0) { $0 + $1.pressure.impulse }
            let share = min(1, drag.oceanEnergy/total, drag.oceanImpulse/impulse)
            result.spent[owner] = share*total
            for hit in hits { receive(hit.pressure, on: hit.id, at: hit.origin, fraction: share, owner: owner) }
        }
        for index in active.keys.sorted() {
            let flow = active[index]!, bed = flow.bed
            guard resolvesShore(bed) else { continue }
            for owner in flow.shoreWork.keys.sorted() {
                let surface = bed.surfaces[owner]
                if !surface.isTerrain {
                    receive(flow.shoreWork[owner]!, on: surface.id, at: bed.origin, breaker: index)
                }
            }
            if selected == nil, let water = flow.returnWork.radiation(at: bed.origin, in: physics) {
                result.returns.append((index,water))
            }
        }
        if let listener { result.select(in: self, listener: listener) }
        return result
    }

    /// A rubber tire can transfer pressure to the same shell as the metal
    /// float. Use the coating for transmission and the member for bending.
    private func oceanRadiator(_ face: Entity, owner: String?, at point: D3, normal: V3) -> ContactRadiator {
        let body = owner.flatMap { presentedEntity($0) }
        let member: Entity
        if let body, body.wallThickness != nil || body.vibration != nil { member = body }
        else { member = face }
        let response = radiator(member.id, at: point, direction: normal)
        if response.meshStrike != nil || response.wallThickness != nil {
            if face.id == member.id { return response }
            return ContactRadiator(physicalMaterial(of: face), size: response.size, localPoint: response.localPoint,
                                   radius: response.radius, wallThickness: response.wallThickness,
                                   ringRadius: response.ringRadius, substrate: response.resonantMaterial,
                                   shellID: member.id, meshStrike: response.meshStrike)
        }
        guard let bounds = shellBounds(face.mesh) else { return response }
        let span = (bounds.high-bounds.low)*face.visualScale
        let local = V3(Basis(face).inverse(point-face.position)) - (bounds.high+bounds.low)*face.visualScale*0.5
        return ContactRadiator(physicalMaterial(of: face), size: span, localPoint: local, radius: response.radius)
    }
}
