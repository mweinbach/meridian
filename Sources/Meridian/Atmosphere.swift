import Foundation

/// Render-only life around the inlet. The flock flies in a fixed local frame;
/// swimmer effects use their own origin, even far outside the inlet.
enum Atmosphere {
    private static let harbor = D3(0, 0, -150)
    private static let formation: [(trail: Float, lane: Float, lift: Float, phase: Float)] = [
        (0, 0, 0, 0), (0.122, -5.8, -1.25, 1.7), (0.113, 3, 1.1, 4.2), (0.22, 5.8, 3.5, 2.8),
    ]
    private static let swimmers = 2
    private static let flockSize = formation.count + swimmers
    private static let topology = AtmosphereGull.topology(count: flockSize)

    static func draws(camera: Camera, time: Float, player: CharacterController?, field: TerrainStream) -> [Draw] {
        let delta = harbor - camera.position
        let nearby = max(abs(delta.x), abs(delta.y), abs(delta.z)) < 580
        guard nearby || player?.swimming == true else { return [] }
        var result = [Draw]()
        result.reserveCapacity(2)
        var wash = AtmosphereWash()
        if nearby {
            let origin = V3(delta)
            var birds = [Vertex]()
            birds.reserveCapacity(flockSize * AtmosphereGull.vertexCount)
            func append(_ bird: AtmosphereGull) {
                let relative = origin + bird.position
                guard dot(relative, relative) > 4 else { return }
                bird.append(to: &birds)
            }
            for i in formation.indices { append(soaring(i, time)) }
            for i in 0..<swimmers {
                let bird = launching(i, time, player, field)
                append(bird)
                if bird.position.y < 0.42 {
                    var center = origin + bird.position
                    center.y = origin.y
                    let strength = 1 - smooth((bird.position.y - 0.06) / 0.36)
                    wash.wake(at: center, forward: normalized(bird.direction), phase: time * 1.3 + Float(i),
                              motion: bird.spread * 0.72, scale: 0.43 * strength)
                }
            }
            // A free camera can pass through the flock. Only trim the shared
            // index buffer when a bird actually enters the near exclusion zone.
            let count = birds.count / AtmosphereGull.vertexCount
            let indices = count == flockSize ? topology : Array(topology.prefix(count * (topology.count / flockSize)))
            let mesh = Mesh(vertices: birds, indices: indices)
            result.append(Draw(mesh: mesh, material: AtmosphereGull.material, offset: origin))
        }
        if let player, player.swimming {
            let pose = player.gait
            let heading = pose.heading ?? camera.yaw
            var center = V3(player.feet - camera.position)
            center.y = -Float(camera.position.y)
            wash.wake(at: center, forward: V3(sinf(heading), 0, -cosf(heading)),
                      phase: pose.cycle / (2 * .pi), motion: pose.stride, scale: 1)
        }
        wash.append(to: &result)
        return result
    }

    private static func smooth(_ x: Float) -> Float {
        let u = saturate(x)
        return u * u * (3 - 2 * u)
    }

    private static func soaring(_ i: Int, _ time: Float) -> AtmosphereGull {
        let slot = formation[i]
        let drift = time * 0.74 + slot.phase
        let angle = 0.32 + time * 0.189 - slot.trail
        let c = cosf(angle), s = sinf(angle)
        let lane = slot.lane + 0.58 * sinf(drift)
        let rx = 38 + lane, rz = 49 + lane
        let thermal = 2 * angle + 0.85
        let altitude = 22.4 - 6.1 * s + 1.2 * sinf(thermal) + slot.lift + 0.48 * sinf(drift * 1.3)
        let tangent = V3(-rx * s, 0, rz * c)
        let slope = (-6.1 * c + 2.4 * cosf(thermal)) / length(tangent)
        // Ease into short bursts of powered flight between long glides.
        let effort = smooth((sinf(drift * 1.21) - 0.43) * 2.7)
        let beat = time * (14.3 + Float(i) * 0.41) + slot.phase
        let bank = 0.16 + 0.1 * cosf(thermal) + 0.093 * sinf(drift * 1.62)
        let p = V3(-26 + rx * c, altitude - 0.04 * effort * sinf(beat), -4 + rz * s)
        return AtmosphereGull(position: p, direction: tangent, bank: bank, pitch: slope + 0.045,
                              phase: beat, effort: effort * 0.78, size: 1.13 - 0.035 * Float(i))
    }

    private static func launching(_ i: Int, _ time: Float, _ player: CharacterController?,
                                  _ field: TerrainStream) -> AtmosphereGull {
        let lane = Float(i)
        let t = (time - 0.86 * lane).remainder(dividingBy: 18)
        let elapsed = abs(t)
        // Integrate a smooth speed ramp so paddling, takeoff, a full circuit
        // and the return to water join without a velocity jump at either seam.
        let run = saturate((elapsed - 1) / 1.8)
        let acceleration = 1.8 * run * run * run * (1 - 0.5 * run)
        let travel = 0.055 * elapsed + 0.945 * (acceleration + max(0, elapsed - 2.8))
        let angle = 2.27 + copysignf(travel * (.pi / (9 - 0.945 * 1.9)), t)
        let rx = 16 - 3.9 * lane, rz = 15 - 3.4 * lane
        let x = 21 + rx * cosf(angle), z = 40.5 + rz * sinf(angle)
        let direction = V3(-rx * sinf(angle), 0, rz * cosf(angle))
        let lift = smooth(run), climb = smooth((elapsed - 1.85) / 5.7)
        var height = 0.061 + 0.012 * sinf(3.8 * time + lane) + 0.82 * lift + (7.3 - lane) * climb
        if height < 1 {
            height += max(0, Float(field.height(x: harbor.x + Double(x), z: harbor.z + Double(z))))
        }
        // Flush a resting bird ahead of a swimmer, not ahead of the camera.
        var alarm: Float = 0
        if let player, height < 6 {
            let distance = length(V3(player.feet - harbor) - V3(x, height, z))
            alarm = smooth((10 - distance) / 7) * smooth((6 - height) / 3)
            height += alarm * 5.5
        }
        let spread = max(alarm, smooth((elapsed - 0.52) / 0.84))
        let beat = time * 16.6 + lane * 2.2
        let power = t > 0 ? 1 - smooth((elapsed - 4.2) / 1.8) : 0.42 * (1 - lift)
        let effort = max(alarm, power * smooth(height / 0.62))
        let bank = lift * (0.27 + 0.095 * sinf(2 * angle + lane))
        let pitch = copysignf(0.27 * spread * (1 - climb), t) + 0.17 * spread * (1 - lift)
        return AtmosphereGull(position: V3(x, height, z), direction: direction, bank: bank, pitch: pitch,
                              phase: beat, effort: effort, spread: spread, size: 1 - 0.07 * lane)
    }
}
