import Foundation

/// Verlet particles in groom space, advanced only by the fixed simulation.
/// Current and previous positions preserve velocity across a save or replay.
struct HairMotion: Codable, Sendable {
    struct Particle: Codable, Sendable {
        var point, prior: V3
    }
    private var previous: D3?
    private var speed = V3.zero
    private var previousAngles, rotationStep: V3?
    private(set) var particles: [Particle]?

    /// The particles are already local. Drop only the carrier's derivative.
    mutating func placeAfterCut() {
        previous = nil
        previousAngles = nil
        rotationStep = nil
        speed = .zero
    }

    func valid(guideCount: Int) -> Bool {
        guard previous?.inWorld != false, dot(speed, speed) <= 40001,
              length(previousAngles ?? .zero).isFinite, length(rotationStep ?? .zero) <= 1.01 else { return false }
        guard let particles else { return true } // Legacy single-guide saves rebind on the next tick.
        return particles.count == guideCount * GroomRig.knots &&
            particles.allSatisfy { length($0.point) <= 1e8 && length($0.prior) <= 1e8 }
    }

    mutating func step(_ entity: Entity, rig: HairBinding, tick: Int, wind: V3, wetness: Float, worldGravity: Float,
                       contacts: WearableContacts? = nil) {
        let basis = Basis(entity)
        let settings = entity.hair ?? HairSettings()
        let anchor = entity.position + basis.y * Double(rig.anchorHeight * entity.scale.y)
        let velocity = V3((anchor - (previous ?? anchor)) * 60)
        let oldBasis = previousAngles.map { Basis(pitch: $0.x, yaw: $0.y, roll: $0.z) } ?? basis
        let oldAnchor = previous ?? anchor
        previous = anchor.inWorld ? anchor : nil
        let jump = dot(velocity, velocity) > 40000
        let v = jump ? V3.zero : velocity
        let inertia = jump ? V3.zero : (speed - v) * (0.62 / 60)
        speed = v
        var angular = V3.zero
        if rig.locks != nil || contacts != nil {
            let angles = V3(entity.pitch ?? 0, entity.yaw, entity.roll ?? 0)
            if let old = previousAngles, !jump, rig.locks != nil {
                let prior = Basis(pitch: old.x, yaw: old.y, roll: old.z)
                let x = V3(basis.inverse(prior.x)), y = V3(basis.inverse(prior.y)), z = V3(basis.inverse(prior.z))
                let turn = V3(y.z - z.y, z.x - x.z, x.y - y.x) * 0.5
                angular = (turn - (rotationStep ?? .zero)) * 0.75
                rotationStep = turn
            } else { rotationStep = nil }
            previousAngles = angles
        }
        if particles == nil || jump { particles = rig.points.map { Particle(point: $0, prior: $0) } }
        let gravity = V3(0, -worldGravity * settings.gravity * (1 + wetness * 0.3), 0)
        let air = (wind * settings.windResponse - v) * (3.2 - 1.15 * wetness)
        let force = V3(basis.inverse(D3(gravity / 3600 + inertia))) / entity.scale
        let drag = V3(basis.inverse(D3(air / 3600))) / entity.scale
        let time = Float(tick % 216000) / 60
        let damping = (1 - settings.damping) * (1 - wetness * 0.25)
        let spans = GroomRig.spans, knots = GroomRig.knots
        // Sweep from the old world position, expressed in today's carrier.
        // Reuse the saved anchor and angles so forks need no contact history.
        func start(_ p: V3) -> V3 {
            if jump { return p }
            let arm = (p - V3(0, rig.anchorHeight, 0)) * entity.scale
            let relative = (oldAnchor - entity.position) + oldBasis.rotate(D3(arm))
            return V3(basis.inverse(relative)) / entity.scale
        }
        let solve = contacts?.solve
        var hits = [WearableHit?](repeating: nil, count: solve == nil ? 0 : knots)
        let free = rig.points.count / knots * spans
        // A guide represents a share of the whole hairstyle. Increasing
        // density must not turn a groom into a progressively heavier object.
        let mass = 0.045 * (1 + 0.3 * wetness) / Float(max(1, free))
        if let solve {
            solve.friction *= 0.55 + 0.3 * wetness
            solve.volumes = settings.capsules.map {
                let prior = HairCapsule(start: start($0.start), end: start($0.end), radius: $0.radius)
                return WearableVolume($0, from: prior)
            }
        }
        particles!.withUnsafeMutableBufferPointer { state in
            for lock in 0..<(rig.points.count / knots) {
                let root = lock * knots
                let flex = rig.locks?[lock]
                let radius = flex?.radius ?? rig.radius
                let phase = 2.3999632 * Float(lock)
                let gust = 1 + 0.24 * sinf(time * 3 + phase) + 0.11 * cosf(time * 8 - phase)
                let acceleration = (force + drag * gust) * (flex?.response ?? 1)
                state[root] = Particle(point: rig.points[root], prior: rig.points[root])
                for j in 1...spans {
                    let i = root + j, t = Float(j) / Float(spans)
                    if solve != nil { hits[j] = nil }
                    let p = state[i].point
                    let spin = flex == nil ? V3.zero : cross(angular, p * entity.scale) / entity.scale
                    let delta = (p - state[i].prior) * damping + (acceleration + spin) * t
                    // Limit a single prediction after a discontinuity, before
                    // projecting the segment lengths and the contact volume.
                    let predicted = p + delta * min(1, (2 * rig.lengths[i]) / max(1e-12, length(delta)))
                    let recovery = (0.006 + 0.18 * settings.stiffness) * (1.25 - 0.65 * t)
                    state[i] = Particle(point: mix(predicted, rig.points[i], recovery), prior: p)
                }
                for pass in 0..<4 {
                    for j in 1...spans {
                        let i = root + j
                        let delta = state[i].point - state[i - 1].point
                        let distance = length(delta)
                        let direction = distance > 1e-10 ? delta / distance : normalized(rig.points[i] - rig.points[i - 1])
                        let correction = delta - direction * rig.lengths[i]
                        let share: Float = j == 1 || pass == 3 ? 1 : 0.5
                        if share < 1 { state[i - 1].point += correction * (1 - share) }
                        var point = state[i].point - correction * share
                        for volume in settings.capsules where solve == nil {
                            point = volume.project(point, padding: radius * (1 - Float(j) / Float(spans)))
                        }
                        if let contacts, pass == 1 || pass == 3 {
                            let skin = max(0.001, radius * (1 - 0.85 * Float(j) / Float(spans)))
                            // A narrow rail may pass between the knots. Share
                            // one midpoint correction before the final length
                            // pass, without releasing the fixed root.
                            if solve != nil {
                                let previous = start(state[i].prior)
                                if pass == 1 {
                                    let push = contacts.probeEdge(point, attachedTo: state[i - 1].point, from: previous,
                                                                 priorBase: start(state[i - 1].prior), pinned: j == 1,
                                                                 padding: skin, hit: &hits[j])
                                    if j > 1 { state[i - 1].point += push }
                                    point += push
                                }
                                point = contacts.resolve(point, from: previous, padding: skin, hit: &hits[j])
                            } else if pass == 1 {
                                let mid = (state[i - 1].point + point) * 0.5
                                let old = (state[i - 1].prior + state[i].prior) * 0.5
                                let push = contacts.project(mid, from: start(old), padding: skin) - mid
                                if j > 1 { state[i - 1].point += push }
                                point += push * (j == 1 ? 2 : 1)
                            }
                            if solve == nil {
                                point = contacts.project(point, from: start(state[i].prior), padding: skin)
                            }
                            // A pinned root trapped in a solid cannot satisfy
                            // both constraints. Keep the lock within reach.
                            let arm = point - state[i - 1].point
                            let limit = 1.25 * rig.lengths[i]
                            if length(arm) > limit { point = state[i - 1].point + normalized(arm) * limit }
                        }
                        state[i].point = point
                    }
                }
                if let solve, let contacts {
                    for j in 1...spans {
                        guard let hit = hits[j] else { continue }
                        let i = root + j, old = state[i].prior
                        // Verlet history is local. Subtract actual carrier
                        // travel, including parent rotation, exactly once.
                        let step = contacts.local(solve.velocity(hit, mass: mass)) - (old - start(old))
                        let limit = 2 * rig.lengths[i]
                        state[i].prior = state[i].point - step * min(1, limit / max(1e-12, length(step)))
                    }
                }
            }
        }
    }

    /// One shortest-arc rotation per ring per lock transports all neighbouring
    /// fibres together. UV seam duplicates and cap disks use identical frames.
    func deform(_ rig: GroomRig, fibers: Int) -> Mesh {
        let mesh = rig.geometry(fibers: fibers)
        guard let particles else { return mesh }
        var vertices = mesh.vertices
        let spanCount = rig.ringCount - 1
        for lock in 0..<rig.recipe.segments {
            let first = lock * GroomRig.knots
            for ring in 1...spanCount {
                let parameter = Float(ring * GroomRig.spans) / Float(spanCount)
                let j = min(Int(parameter), GroomRig.spans - 1)
                let i = first + j, t = parameter - Float(j)
                let pivot = mix(rig.points[i], rig.points[i + 1], t)
                let center = mix(particles[i].point, particles[i + 1].point, t)
                let a = normalized(rig.points[i + 1] - rig.points[i])
                let b = normalized(particles[i + 1].point - particles[i].point)
                let axis = cross(a, b), denominator = 1 + dot(a, b)
                func turn(_ p: V3) -> V3 {
                    if denominator < 0.0001 {
                        let perpendicular = RayFrame(a).x
                        return 2 * dot(perpendicular, p) * perpendicular - p
                    }
                    let spin = cross(axis, p)
                    return p + spin + cross(axis, spin) / denominator
                }
                let start = ring * (Groom.sides + 1) + Groom.sides
                let count = ring == spanCount ? Groom.sides : Groom.sides + 1
                for fiber in 0..<fibers {
                    let base = (lock * fibers + fiber) * rig.fiberSize + start
                    for k in base..<(base + count) {
                        vertices[k].position = center + turn(vertices[k].position - pivot)
                        vertices[k].normal = normalized(turn(vertices[k].normal))
                    }
                }
            }
        }
        return Mesh(deforming: mesh, vertices: vertices)
    }
}

extension Game {
    func rig(for key: String, rest: Mesh, recipe: ShapeRecipe) -> GroomRig {
        if let rig = groomRigs[key], rig.rest === rest { return rig }
        let rig = GroomRig(recipe, rest)
        groomRigs[key] = rig
        return rig
    }

    func updateHair(layers: [WearableSurface] = [], frame: WearableFrame = WearableFrame()) {
        if groomIDs == nil { groomIDs = orderedIDs.filter { (assets.dynamicGuideCount(entities[$0]!.mesh) ?? 0) > 0 } }
        guard let groomIDs, !groomIDs.isEmpty else { return }
        groomMeshes.removeAll(keepingCapacity: true)
        var fabric = layers, swept = layers
        if groomIDs.contains(where: { entities[$0]?.hair?.clothCollisions == true && entities[$0]?.hair?.contactResponse == nil }) {
            appendSheetSurfaces(to: &fabric)
        }
        if groomIDs.contains(where: { entities[$0]?.hair?.clothCollisions == true && entities[$0]?.hair?.contactResponse != nil }) {
            appendSheetSurfaces(to: &swept, starts: frame.sheetStarts)
        }
        let outside = currentEnvironment.weather
        for id in groomIDs {
            guard let entity = presentedEntity(id) else { continue }
            let binding: HairBinding
            if let groom = assets.grooms[entity.mesh] { binding = groom.binding }
            else if let recipe = shapes[entity.mesh], let rest = mesh(entity.mesh) {
                binding = rig(for: entity.mesh, rest: rest, recipe: recipe).binding
            } else { continue }
            let weather = localWeather(outside, at: entity.position)
            let wind = weather?.wind ?? (terrainEnabled ? V3(1.2, 0, 0.35) : .zero)
            var contacts: WearableContacts?
            if let hair = entity.hair, hair.collisions || hair.clothCollisions || hair.contactResponse != nil {
                var reach: Float = 0
                for root in stride(from: 0, to: binding.points.count, by: GroomRig.knots) {
                    var extent = length(binding.points[root])
                    for j in 1...GroomRig.spans { extent += binding.lengths[root + j] }
                    reach = max(reach, extent)
                }
                contacts = WearableContacts(entity, game: self, reach: reach * entity.scale.max(), solids: hair.collisions,
                                             surfaces: hair.clothCollisions ? (hair.contactResponse == nil ? fabric : swept) : [],
                                             response: hair.contactResponse, frame: frame)
            }
            groomMotion[id, default: HairMotion()].step(entity, rig: binding, tick: tick, wind: wind,
                                                       wetness: weather?.wetness ?? 0, worldGravity: Float(physics.gravity),
                                                       contacts: contacts)
            frame.reports[id] = contacts?.solve?.report
        }
    }

    func hairMesh(_ entity: Entity, rest: Mesh, eye: D3? = nil, fovY: Float = 1.05) -> Mesh {
        if let groom = assets.grooms[entity.mesh] {
            let distance = eye.map { Float((entity.position - $0).norm) } ?? 0
            let size = rest.radius * entity.scale.max() / max(0.001, distance * tanf(fovY * 0.5))
            let detail = size > 0.13 ? 2 : (size > 0.042 ? 1 : 0)
            if let cached = groomMeshes[entity.id], cached.fibers == detail { return cached.mesh }
            let geometry: RibbonGeometry
            if detail == 2 { geometry = groom.full }
            else if let lod = groomLevels[entity.mesh], lod.detail == detail { geometry = lod.geometry }
            else {
                geometry = RibbonGeometry(groom.source, detail: detail)
                groomLevels[entity.mesh] = (detail, geometry)
            }
            guard let motion = groomMotion[entity.id] else { return geometry.mesh }
            let mesh = geometry.deform(motion, binding: groom.binding, wetness: weather(at: entity.position)?.wetness ?? 0)
            groomMeshes[entity.id] = (detail, mesh)
            return mesh
        }
        guard let recipe = shapes[entity.mesh], recipe.kind == "hair" else { return rest }
        let rig = rig(for: entity.mesh, rest: rest, recipe: recipe)
        let fibers = eye.map { rig.detail(for: entity, eye: $0, fovY: fovY) } ?? Groom.fibers
        guard let pose = groomMotion[entity.id] else { return rig.geometry(fibers: fibers) }
        if let cached = groomMeshes[entity.id], cached.fibers == fibers { return cached.mesh }
        let mesh = pose.deform(rig, fibers: fibers)
        groomMeshes[entity.id] = (fibers, mesh)
        return mesh
    }

    func resetHair(_ id: String) {
        wearableReports[id] = nil
        groomIDs = nil
        groomMotion[id] = nil
        groomMeshes[id] = nil
    }
}
