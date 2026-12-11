import Foundation

extension FabricGrid {
    /// Weight boundary and seam samples by their share of the sheet's
    /// undeformed area, just as in the constraint mass matrix.
    func submergedFraction(_ samples: [FabricWater.Sample]) -> Float {
        var total: Float = 0
        for t in triangles {
            total += samples[t.a].fraction + samples[t.b].fraction + samples[t.c].fraction
        }
        return saturate(total / Float(3 * triangles.count))
    }

    func step(_ particles: inout [ClothMotion.Particle], entity: Entity, settings: ClothSettings, frame: ClothFrame,
              ground: TerrainStream?, saturation: Float, samples: [FabricWater.Sample]?,
              previousAngles: V3, shift: V3, radius: Float,
              anchor: (Int) -> V3) {
        let steps = material.substeps, dt = Float(Game.timeStep) / Float(steps)
        let density = material.arealDensity(at: saturation)
        let waterFraction = 1 - material.arealDensity / density
        let damping = powf((1 - settings.damping) * (1 - 0.075 * waterFraction), 1 / Float(steps))
        let wind = (frame.weather?.wind ?? .zero) * settings.windResponse
        let limit = max(0.01, min(1, radius * 0.4)) / Float(steps)
        // A small scarf's prediction limit can be slower than its wearer.
        // Bound fold motion relative to the moving attachment so translating
        // the entire sheet cannot consume its per-substep travel allowance.
        let carrier = hasRestProfile ? -shift / Float(steps) : .zero
        let time = Float(frame.tick % 216000) * Float(Game.timeStep)
        let capsules = settings.capsules ?? []
        let targets = pins.map(anchor)
        let rotation = Basis(entity)
        let previous = Basis(pitch: previousAngles.x, yaw: previousAngles.y, roll: previousAngles.z)
        let volumes = capsules.map { cap in
            (from: cap.inClothFrame(previous, scale: entity.scale, offset: shift),
             to: cap.inClothFrame(rotation, scale: entity.scale))
        }
        var air = [V3](repeating: .zero, count: particles.count)
        var normals = samples == nil ? [] : [V3](repeating: .zero, count: particles.count)
        particles.withUnsafeMutableBufferPointer { points in
            // Rebase both Verlet samples together. Only the seam is carried
            // by the new pose. A free vertex keeps its world-space velocity.
            if shift != .zero {
                for i in points.indices {
                    points[i].point += shift
                    points[i].prior += shift
                }
            }
            for substep in 0..<steps {
                let remaining = steps - substep - 1
                for (j, i) in pins.enumerated() {
                    let p = points[i].point
                    let q = remaining == 0 ? targets[j] : mix(p, targets[j], 1 / Float(remaining + 1))
                    points[i] = ClothMotion.Particle(point: q, prior: p)
                }
                let remainingTime = Float(remaining) * dt
                if material.drag > 0 {
                    airflow(points, wind: wind, time: time - remainingTime, dt: dt,
                            density: density, airDensity: frame.airDensity, damping: damping, change: &air)
                }
                // Compute all normals from the same pose, before advancing
                // any vertices, so water drag has no traversal-order bias.
                if let samples {
                    for i in points.indices where weight[i] > 0 && samples[i].fraction > 0 {
                        let column = i % side
                        let du = points[column + 1 < side ? i + 1 : i].point - points[column == 0 ? i : i - 1].point
                        let dv = points[i + side < points.count ? i + side : i].point - points[i < side ? i : i - side].point
                        normals[i] = normalized(cross(dv, du))
                    }
                }
                for i in points.indices where weight[i] > 0 {
                    let p = points[i].point
                    let motion = (p - points[i].prior) * damping
                    let windStep = air[i] * (dt * weight[i])
                    let delta: V3
                    if let wet = samples?[i], wet.fraction > 0 {
                        let load = FabricWaterLoad(material: material, massPerArea: density,
                                                   waterDensity: wet.density, porosity: frame.water?.porosity)
                        // Tank gravity changes the pressure gradient. The
                        // cloth itself still has weight in the game's field.
                        let lift = load.buoyancy * wet.fraction
                        let gravity = wet.pressureGravity.map { frame.gravity - $0 * (settings.gravity * lift) }
                            ?? (frame.gravity * (1 - lift))
                        let travel = motion + windStep * (1 - wet.fraction) + gravity * (dt * dt)
                        delta = load.damp(travel, normal: normals[i], current: wet.current, fraction: wet.fraction, dt: dt)
                    } else {
                        delta = motion + windStep + frame.gravity * (dt * dt)
                    }
                    let relative = delta - carrier
                    let travel = length(relative)
                    let step = travel > limit ? carrier + relative * (limit / travel) : delta
                    points[i] = ClothMotion.Particle(point: p + step, prior: p)
                }
                let moving = volumes.map { FabricContacts.Capsule(from: $0.from, to: $0.to, steps: steps,
                                                                  remaining: remaining) }
                let contacts = FabricContacts(obstacles: frame.obstacles, capsules: moving,
                                              ground: ground,
                                              origin: entity.position, dt: dt, remainingTime: remainingTime)
                solve(points, density: density, dt: dt) { final in
                    contacts.project(points, fabric: self, final: final)
                }
            }
        }
    }

    /// Integrate two-sided quadratic pressure and weaker tangential skin drag
    /// on each deformed triangle. For constant local air velocity the change
    /// along either component is r * k|r|h / (1 + k|r|h). This keeps a light
    /// fabric from overshooting the wind in a strong gust.
    private func airflow(_ points: Points, wind: V3, time: Float, dt: Float, density: Float, airDensity: Float,
                         damping: Float, change: inout [V3]) {
        let direction = normalized(wind), transverse = V3(-wind.z, 0, wind.x)
        let coefficient = 0.5 * airDensity * material.drag * dt / density
        let cellArea = spacing.x * spacing.y
        for i in change.indices { change[i] = .zero }
        for t in triangles {
            let a = points[t.a], b = points[t.b], c = points[t.c]
            let area = cross(b.point - a.point, c.point - a.point)
            let size = length(area)
            guard size > 1e-16 && size.isFinite else { continue }
            let normal = area / size
            let center = (a.point + b.point + c.point) / 3
            let phase = 3.2 * time - 1.7 * dot(center, direction) + 2.1 * center.y
            let air = wind * (1 + 0.14 * sinf(phase)) + transverse * (0.075 * sinf(2.13 * phase))
            let travel = (a.point - a.prior) + (b.point - b.prior) + (c.point - c.prior)
            let relative = air - travel * (damping / (3 * dt))
            let speed = dot(relative, normal)
            let tangent = relative - normal * speed
            let k = coefficient * (size / cellArea)
            let pressure = k * abs(speed), drag = 0.035 * k * length(tangent)
            let impulse = normal * (speed * (pressure / (1 + pressure))) + tangent * (drag / (1 + drag))
            change[t.a] += impulse
            change[t.b] += impulse
            change[t.c] += impulse
        }
    }
}

extension CollisionCapsule {
    func inClothFrame(_ basis: Basis, scale: V3, offset: V3 = .zero) -> CollisionCapsule {
        CollisionCapsule(start: V3(basis.rotate(D3(start * scale))) + offset,
                         end: V3(basis.rotate(D3(end * scale))) + offset, radius: radius * scale.max())
    }
}
