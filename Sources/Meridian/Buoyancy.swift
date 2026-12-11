import Foundation

/// Hydrostatic load at the current pose. Center and current are in world
/// coordinates. An omitted basin identifies the landscape ocean.
public struct WaterLoad: Sendable, Equatable, Codable {
    public internal(set) var basin: String?
    public let submergedFraction: Double
    public let displacedMass: Double
    public let buoyantForce: Double
    public let center: D3
    public let current: D3
}

struct Immersion {
    var fraction = 0.0
    var moment = D3.zero
    var flow = D3.zero
    var waterplane = [(arm: D3, velocity: Double, area: Double)]()
}

struct WaterDrag {
    var impulse = D3.zero
    var spinImpulse = 0.0
    var viscousImpulse = D3.zero
    var dissipated = 0.0
    var relativeSpeed = 0.0
    var viscousHeat = 0.0
    var waveWork = 0.0
}

extension RigidBody {
    private func immersion(_ ocean: Ocean, seconds: Double, beds: BreakerBeds) -> Immersion {
        let band = ocean.reach(at:SIMD2(position.x,position.z),radius:Float(half.norm),seconds:seconds)
        guard position.y - extent.y < ocean.level + Double(band) else { return Immersion() }
        let field = WaveField(ocean, anchor: SIMD2(position.x, position.z), seconds: seconds, beds: beds)
        var wet = Immersion()
        if radius > 0 {
            let sample = field.sample(.zero)
            let d = max(0, min(1, 0.5 + (sample.elevation - position.y) / (2 * radius)))
            wet = cap(d)
            wet.flow = D3(sample.velocity) * wet.fraction
            if (material.waveDamping ?? 0) > 0, d > 0, d < 1 {
                wet.waterplane.append((.zero, Double(sample.velocity.y), 4 * .pi * radius * radius * d * (1 - d)))
            }
            return wet
        }
        if material.displacement != nil { return integratedColumns(field, level: ocean.level) }
        // Preserve the sampled response of existing ratio-authored hulls.
        let cell = max(0.000001, extent.y / 3)
        for z in -1...1 {
            for y in -1...1 {
                for x in -1...1 {
                    let arm = basis.rotate(D3(Double(x), Double(y), Double(z)) * half * (2.0 / 3.0))
                    let sample = field.sample(V2(Float(arm.x), Float(arm.z)))
                    let depth = sample.elevation - position.y - arm.y
                    let displaced = max(0, min(1, 0.5 + depth / (2 * cell))) / 27
                    wet.fraction += displaced
                    wet.moment += arm * displaced
                    wet.flow += D3(sample.velocity) * displaced
                }
            }
        }
        return wet
    }

    /// Exact volume fraction and normalized first moment of a spherical cap
    /// of height d times the diameter, measured from the bottom.
    func cap(_ d: Double) -> Immersion {
        Immersion(fraction: d * d * (3 - 2 * d), moment: D3(0, -3 * radius * (1 - d) * (1 - d) * d * d, 0))
    }

    /// Three-point Gauss quadrature around the steepest local axis.
    /// A level cut integrates exactly on an upright box.
    func hullColumns(_ visit: (D3, D3, Double) -> Void) {
        let down = basis.inverse(D3(0, -1, 0)).absolute
        let k = down.x >= max(down.y, down.z) ? 0 : (down.y >= down.z ? 1 : 2)
        let i = (k + 1) % 3, j = (k + 2) % 3
        let up = basis[k] * copysign(half[k], basis[k].y)
        let u = basis[i] * (half[i] * sqrt(0.6)), v = basis[j] * (half[j] * sqrt(0.6))
        for x in -1...1 {
            for z in -1...1 {
                let weight = Double((x == 0 ? 8 : 5) * (z == 0 ? 8 : 5)) / 324
                visit(u * Double(x) + v * Double(z), up, weight)
            }
        }
    }

    private func integratedColumns(_ field: WaveField, level: Double) -> Immersion {
        func depth(_ arm: D3) -> Double {
            (level - position.y) - arm.y + Double(field.height(V2(Float(arm.x), Float(arm.z))))
        }
        var wet = Immersion()
        hullColumns { mid, up, weight in
            let low = depth(mid - up), high = depth(mid + up)
            if low <= 0 && high <= 0 { return }
            let fill: Double
            let center: D3
            if low >= 0 && high >= 0 {
                fill = 1
                center = mid
            } else {
                fill = max(low, high) / abs(low - high)
                center = mid + up * copysign(1 - fill, high - low)
            }
            let displaced = fill * weight
            wet.fraction += displaced
            wet.moment += center * displaced
            wet.flow += D3(field.sample(V2(Float(center.x), Float(center.z))).velocity) * displaced
            if (material.waveDamping ?? 0) > 0, fill < 1 {
                let arm = mid + up * (2*fill-1)
                let sample = field.sample(V2(Float(arm.x),Float(arm.z)))
                let area = 4 * half.x * half.y * half.z * weight / up.y
                wet.waterplane.append((arm,Double(sample.velocity.y),area))
            }
        }
        return wet
    }

    private var ballastOffset: D3 { basis.y * (Double(material.ballast ?? 0) * (radius > 0 ? radius : half.y)) }

    func waterLoad(_ ocean: Ocean, seconds: Double, beds: BreakerBeds, settings: WorldPhysics) -> WaterLoad {
        waterLoad(immersion(ocean, seconds: seconds, beds: beds), settings: settings)
    }

    func waterLoad(_ wet: Immersion, settings: WorldPhysics) -> WaterLoad {
        let mass = material.displacedMass(scale: V3(2 * half), in: settings) * wet.fraction
        return WaterLoad(submergedFraction: wet.fraction, displacedMass: mass, buoyantForce: mass * settings.gravity,
                         center: wet.fraction > 0 ? position + wet.moment / wet.fraction : position,
                         current: wet.fraction > 0 ? wet.flow / wet.fraction : .zero)
    }

    @discardableResult
    mutating func displaceWater(_ ocean: Ocean, seconds: Double, dt: Double, beds: BreakerBeds = [:],
                                settings: WorldPhysics = WorldPhysics()) -> (Immersion, WaterDrag)? {
        guard inverseMass > 0, material.displacesWater else { return nil }
        let wet = immersion(ocean, seconds: seconds, beds: beds)
        guard wet.fraction > 0 else { return nil }
        var loss = applyWaterLoad(wet, settings: settings, dt: dt, inverseWaterMass: 0)
        if !wet.waterplane.isEmpty {
            loss.waveWork = dampWaterplane(wet, settings: settings, dt: dt)
        }
        return (wet,loss)
    }

    /// Approximate the linear radiation term with a distributed heave
    /// damper. Each wet column follows the local vertical orbital velocity.
    /// Apply two mirrored half sweeps to avoid a preferred roll direction.
    mutating func dampWaterplane(_ wet: Immersion, settings: WorldPhysics, dt: Double) -> Double {
        let area = wet.waterplane.reduce(0.0) { $0 + $1.area }
        guard area > 0, let ratio = material.waveDamping, let fraction = material.displacement else { return 0 }
        let stiffness = settings.waterDensity * settings.gravity * area * Double(fraction)
        let halfStep = Double(ratio) * sqrt(stiffness / inverseMass) * dt / area
        var work = 0.0
        for k in 0..<(2 * wet.waterplane.count) {
            let p = wet.waterplane[min(k,2*wet.waterplane.count-1-k)]
            let torque = D3(-p.arm.z, 0, p.arm.x)
            let angle = inverseInertia(torque)
            let inverse = inverseMass + torque.projected(on: angle)
            let slip = p.velocity - motion.velocity(at: p.arm).y
            let impulse = slip * -expm1(-halfStep * p.area * inverse) / inverse
            motion.linear.y += impulse * inverseMass
            motion.angular += angle * impulse
            work += impulse * (slip - 0.5 * impulse * inverse)
        }
        return work
    }

    mutating func applyWaterLoad(_ wet: Immersion, settings: WorldPhysics, dt: Double,
                                 inverseWaterMass: Double) -> WaterDrag {
        let ratio = material.buoyancy.map(Double.init) ??
            material.displacedMass(scale: V3(half * 2), in: settings) * inverseMass
        let lift = settings.gravity * ratio * dt
        motion.linear.y += lift * wet.fraction
        let center = wet.moment + ballastOffset * wet.fraction
        motion.angular += inverseInertia(center.crossed(with: D3(0, lift / inverseMass, 0)))
        let current = wet.flow / wet.fraction
        let viscosity = settings.dynamicViscosity ?? 0
        if material.displacement != nil || inverseWaterMass > 0 {
            return applyWaterDrag(current: current, arm: center / wet.fraction, fraction: wet.fraction,
                                  density: settings.waterDensity, viscosity: viscosity,
                                  dt: dt, inverseWaterMass: inverseWaterMass)
        } else {
            let drag = 1 - exp(-4.7 * wet.fraction * dt)
            let slip = current - motion.linear
            let omega = basis.inverse(motion.angular)
            motion.linear += slip * drag
            motion.angular *= exp(-5.6 * wet.fraction * dt)
            let work = slip.projected(on: slip) * drag * (1 - 0.5 * drag) / inverseMass
            let spin = rotationLoss(from: omega)
            var result = WaterDrag(impulse: slip * (drag / inverseMass), dissipated: work + spin,
                                   relativeSpeed: hypot(slip.norm, omega.norm * half.min()))
            if spin > 0 { result.spinImpulse = rotationImpulse(from: omega) }
            if viscosity > 0 {
                let v = current - motion.linear
                let fraction = -expm1(-6 * .pi * viscosity * viscousRadius * wet.fraction * dt * inverseMass)
                motion.linear += v * fraction
                result.viscousImpulse = v * (fraction / inverseMass)
                result.impulse += result.viscousImpulse
                result.viscousHeat = v.projected(on: v) * fraction * (1 - 0.5 * fraction) / inverseMass
                result.viscousHeat += dampSpin(viscosity: viscosity, time: dt * wet.fraction)
            }
            return result
        }
    }

    private var viscousRadius: Double {
        radius > 0 ? radius : cbrt(6 * half.x * half.y * half.z / .pi)
    }

    private mutating func dampSpin(viscosity: Double, time: Double) -> Double {
        guard motion.angular != .zero else { return 0 }
        let omega = basis.inverse(motion.angular), r = viscousRadius
        let torque = 8 * Double.pi * viscosity * r * r * r * time
        let attenuation = D3(exp(-torque * inverseMoments.x), exp(-torque * inverseMoments.y), exp(-torque * inverseMoments.z))
        motion.angular = basis.rotate(omega * attenuation)
        return rotationLoss(from: omega)
    }

    private func rotationLoss(from initial: D3) -> Double {
        let final = basis.inverse(motion.angular)
        return max(0, 0.5 * ((initial * initial - final * final) / inverseMoments).sum())
    }

    /// Opposing pressures on a spinning solid can cancel in the net
    /// linear impulse. Its measured angular impulse divided by the
    /// longest lever is a lower bound on the impulse at those faces.
    private func rotationImpulse(from initial: D3) -> Double {
        ((initial - basis.inverse(motion.angular)) / inverseMoments).norm / half.norm
    }

    /// Drag at the wet centroid. The effective mass includes rotation at
    /// that point. Integrating dv/dt = -k v |v| analytically along the
    /// relative velocity prevents a light body from overshooting the flow.
    private mutating func applyWaterDrag(current: D3, arm: D3, fraction: Double, density: Double, viscosity: Double, dt: Double,
                                         inverseWaterMass: Double) -> WaterDrag {
        let k = 0.5 * density * Double(material.effectiveWaterDrag) * fraction * dt
        var result = WaterDrag()
        guard k > 0 else { return result }
        let velocity = current - motion.velocity(at: arm)
        let speed = velocity.norm
        result.relativeSpeed = speed
        if speed > 0 {
            let axis = velocity / speed
            let projected = basis.inverse(axis).absolute
            let area = radius > 0 ? Double.pi * radius * radius :
                4 * projected.projected(on: D3(half.y * half.z, half.x * half.z, half.x * half.y))
            let r = arm.crossed(with: axis), angular = inverseInertia(r)
            let inverse = inverseMass + r.projected(on: angular) + inverseWaterMass * (axis.x * axis.x + axis.z * axis.z)
            // Exact half steps of linear Stokes drag around a quadratic
            // drag step. Both share the same effective contact mass.
            let linear = viscosity > 0 ? 3 * Double.pi * viscosity * sqrt(area / .pi) * fraction * dt : 0
            let halfLoss = -expm1(-linear * inverse)
            let entering = speed * (1 - halfLoss)
            let factor = k * area * entering
            let pressure = entering * factor / (1 + factor * inverse)
            let leaving = max(0, entering - pressure * inverse)
            let impulse = pressure + (speed + leaving) * halfLoss / inverse
            result.impulse = axis * impulse
            result.viscousImpulse = axis * (impulse - pressure)
            result.dissipated = pressure * max(0, entering - 0.5 * pressure * inverse)
            result.viscousHeat = (speed * speed + leaving * leaving) * halfLoss * (1 - 0.5 * halfLoss) / inverse
            motion.linear += result.impulse * inverseMass
            motion.angular += angular * impulse
        }
        if viscosity > 0 { result.viscousHeat += dampSpin(viscosity: viscosity, time: dt * fraction) }
        guard radius == 0, motion.angular != .zero else { return result }
        // Integrate the squared normal velocity of each rotating box
        // face over its lever arm, separately around the principal axes.
        let h4 = half * half * half * half
        let moment = half * D3(h4.y + h4.z, h4.x + h4.z, h4.x + h4.y)
        let omega = basis.inverse(motion.angular)
        motion.angular = basis.rotate(omega / (1 + k * inverseMoments * omega.absolute * moment))
        let lost = rotationLoss(from: omega)
        result.dissipated += lost
        if lost > 0 {
            result.spinImpulse = rotationImpulse(from: omega)
            result.relativeSpeed = hypot(speed, omega.norm * half.min())
        }
        return result
    }
}

extension Game {
    public func waterLoad(_ id: String) -> WaterLoad? {
        guard let entity = worldEntity(id), entity.body?.displacesWater == true else { return nil }
        let body = RigidBody(entity)
        for domain in physicsBasins() {
            if let wet = domain.contact(body) {
                var load = body.waterLoad(wet.immersion, settings: physics)
                load.basin = domain.id
                return load
            }
        }
        guard let ocean = liveOcean else { return nil }
        if let d=ocean.field3D?.report.bodies[id] {
            return WaterLoad(submergedFraction:d.fraction,displacedMass:d.displacedVolume*physics.waterDensity,
                             buoyantForce:d.buoyantForce,center:d.center,current:d.current)
        }
        return body.waterLoad(ocean, seconds: Double(tick) * Self.timeStep, beds: breakerBeds, settings: physics)
    }
}
