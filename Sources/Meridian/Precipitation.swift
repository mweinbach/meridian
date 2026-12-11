import Foundation

/// A repeating world-space volume. Positions use wrapped Double precision,
/// so moving the camera does not drag the drops with it. One draw serves all
/// renderers. Build the coarse shelter map once per visible volume.
struct RainField {
    let camera: Camera
    let weather: Weather
    let tick: Int
    let draw: Draw?
    let shelters: [WeatherShelter]
    static let side = 18.0

    private static let drops: [V3] = {
        var rng = SoundNoise(seed: 0xd20f)
        return (0..<12800).map { _ in
            let a = rng.stereo(), b = rng.stereo()
            return V3(a.x, a.y, b.x) * Float(side * 0.5)
        }
    }()

    init(_ game: Game, camera: Camera, weather: Weather, shelters: [WeatherShelter]) {
        self.camera = camera
        self.weather = weather
        self.shelters = shelters
        tick = game.tick
        let eye = camera.position
        let sea = game.environment.ocean
        let waves = sea.map { WaveField($0,anchor:SIMD2(eye.x,eye.z),seconds:Double(game.tick)*Game.timeStep,
                                        returning:game.breakerStates,beds:game.breakerBeds) }
        let level = Float((game.waterLevel ?? -.infinity) - eye.y)
        let highWater = level + (waves?.reach(at:.zero,radius:13) ?? 0)
        let half = Float(Self.side / 2)
        let simulated = game.environment.weatherSystem != nil
        let limit = simulated ? Self.drops.count : 3000
        let count = min(limit, max(0, Int(saturate(weather.rain) * Float(limit))))
        let rate = game.physics.rainSpeedScale
        let wind = weather.dropVelocity(rate)
        guard wind != .zero else { draw = nil; return }
        let halfGravity = 0.5 * Float(game.physics.gravity)
        let tail = wind * -0.012
        let up = V3(0, 1, 0)
        let across = normalized(cross(camera.forward, tail))
        let width = across == .zero ? camera.right : across
        let forward = camera.forward
        let phase = game.rainPhase - eye
        let offset = V3(Float(phase.x.remainder(dividingBy: Self.side)),
                        Float(phase.y.remainder(dividingBy: Self.side)),
                        Float(phase.z.remainder(dividingBy: Self.side)))
        var vertices: [Vertex] = [], indices: [UInt32] = []
        vertices.reserveCapacity(count)
        indices.reserveCapacity(count)
        // Refine only the two-metre columns touching a shelter. A jamb or
        // an eave should not dry out the street beyond a door, nor should
        // approaching a room shift the rain on distant roofs.
        let detail: [Bool] = shelters.isEmpty ? [] : (0..<81).map { index in
            let x = Float(2 * (index % 9) - 8), z = Float(2 * (index / 9) - 8)
            return shelters.contains { $0.intersects(V3(x, -half, z), V3(x, half, z), radius: 1.5) }
        }
        var heights = [Double](repeating: .nan, count: detail.isEmpty ? 81 : 81 + 27 * 27)
        func roof(_ p: V3) -> Double {
            let i = min(8, max(0, Int((p.x + half) * 0.5)))
            let j = min(8, max(0, Int((p.z + half) * 0.5)))
            var index = j * 9 + i
            var x = Double(2 * i - 8), z = Double(2 * j - 8)
            if !detail.isEmpty && detail[index] {
                let u = min(26, max(0, Int((p.x + half) * 1.5)))
                let v = min(26, max(0, Int((p.z + half) * 1.5)))
                index = 81 + v * 27 + u
                x = Double(u - 13) * (2.0 / 3.0)
                z = Double(v - 13) * (2.0 / 3.0)
            }
            if !heights[index].isNaN { return heights[index] }
            let point = eye + D3(x, 0, z)
            let terrain = game.groundHeight(x: point.x, z: point.z) ?? -.infinity
            let hit = game.castSegment(from: point + D3(0, 48, 0), to: point - D3(0, 10, 0))
            heights[index] = max(terrain, hit?.point.y ?? -.infinity) - eye.y
            return heights[index]
        }
        for i in 0..<count {
            var p = Self.drops[i] + offset
            for axis in 0..<3 {
                if p[axis] > half { p[axis] -= 2 * half }
                else if p[axis] < -half { p[axis] += 2 * half }
            }
            let distance = dot(p, forward)
            guard distance > max(0.45, camera.near), distance < camera.far else { continue }
            let land = Float(roof(p))
            var height = land
            if land < highWater && p.y <= highWater {
                height = max(land,level + (waves?.height(V2(p.x,p.z)) ?? 0))
            }
            let random = Float((i &* 73856093) & 1023) / 1024
            let size = 0.64 + random * 0.73
            var streak = tail * (simulated ? 0.57 * size : 1)
            var radius: Float = (simulated ? 0.00072 * size : 0.0013) + 0.00036 * distance
            if p.y <= height {
                // Reuse each drop's trajectory after impact. Its upward arc
                // starts at the intersection, then falls back under gravity.
                guard simulated, height.isFinite, wind.y < 0, halfGravity > 0, i.isMultiple(of: 3) else { continue }
                let age = (p.y - height) / wind.y
                let lift = (0.56 + 0.65 * random) * rate * age - halfGravity * age * age
                guard lift > 0 else { continue }
                let direction = V3(sinf(random * 97), 0, cosf(random * 97))
                p += (direction * (0.73 * rate) - wind) * age
                // The drop travels horizontally while airborne. Follow
                // the wave at the new point, not a two-metre roof cell.
                if height > land, let waves {
                    height = max(land,level+waves.height(V2(p.x,p.z)))
                }
                p.y = height + lift
                streak = (direction + up) * 0.006
                radius *= 1.28
            }
            if shelters.contains(where: { $0.intersects(p, p + streak, radius: radius) }) { continue }
            let r = width * radius
            let base = UInt32(vertices.count)
            vertices.append(Vertex(position: p - r, normal: up, uv: V2(0, 1)))
            vertices.append(Vertex(position: p + r, normal: up, uv: V2(1, 1)))
            vertices.append(Vertex(position: p + streak, normal: up, uv: V2(0.5, 0)))
            indices.append(contentsOf: [base, base + 1, base + 2])
        }
        draw = indices.isEmpty ? nil : Draw(mesh: Mesh(vertices: vertices, indices: indices),
            material: Material(color: V3(0.46, 0.58, 0.71), roughness: 0.74, kind: .rain), offset: .zero)
    }
}

extension WorldPhysics {
    // At fixed radius, quadratic air drag balances the immersed weight.
    var rainSpeedScale: Float {
        let standardAir = Self.standardPressure / (287.05 * 293.15)
        let contrast = max(0, waterDensity - airDensity) / (1000 - standardAir)
        return Float(sqrt(gravity / Self.standardGravity * contrast * (standardAir / airDensity)))
    }
}

extension Weather {
    func dropVelocity(_ rate: Float) -> V3 {
        V3(wind.x * 0.65, min(-4 * rate, wind.y * 0.3 - 9.2 * rate), wind.z * 0.65)
    }
}

extension Game {
    func advanceWeather() {
        let weather = environment.cycle == nil && environment.weatherSystem == nil && playback == nil
            ? environment.weather : currentEnvironment.weather
        if let system = environment.weatherSystem, let weather {
            surfaceWater = system.advance(max(surfaceWater, Double(weather.wetness)), rain: weather.rain)
        }
        // Integrate wind. Multiplying the current velocity by world uptime
        // would teleport the cloud field every time the wind turns.
        let drift = weather.map { SIMD2(Double($0.wind.x), Double($0.wind.z)) * 0.003 } ?? SIMD2(0.012, 0.004)
        cloudPhase += drift * Game.timeStep
        guard let weather, weather.rain > 0 else { return }
        rainPhase += D3(weather.dropVelocity(physics.rainSpeedScale)) * Game.timeStep
        for i in 0..<3 { rainPhase[i].formRemainder(dividingBy: RainField.side) }
    }

    func rainDraw(camera: Camera, weather: Weather?) -> Draw? {
        guard let weather, weather.rain > 0 else { rainField = nil; return nil }
        let shelters = rainShelters(around: camera.position)
        if let rainField, rainField.camera == camera, rainField.weather == weather, rainField.tick == tick,
           rainField.shelters == shelters {
            return rainField.draw
        }
        rainField = RainField(self, camera: camera, weather: weather, shelters: shelters)
        return rainField?.draw
    }
}
