import Foundation

/// One compact record drives both the render-only microfragments and the initial
/// sound. The large chunks remain ordinary rigid bodies, including in saved games.
struct FractureEvent: Codable, Sendable {
    static let capacity = 12
    static let lifetime = 72
    let tick: Int
    let point: D3
    let color: V3
    let intensity: Float
    let seed: UInt32

    func valid(at now: Int) -> Bool {
        tick >= 0 && tick <= now && now - tick < Self.lifetime && point.inWorld &&
            color.validRadiance && (0...1).contains(intensity)
    }

    // Alpha-to-coverage approximation for backends without a transparent pass:
    // the same fixed coverage pattern follows a puff as it expands and thins.
    private static let dust: Texture2D = {
        let side = 128
        var pixels: [V4] = []
        pixels.reserveCapacity(side * side)
        var source = SoundNoise(seed: 41)
        for y in 0..<side {
            for x in 0..<side {
                let st = (V2(Float(x), Float(y)) + 0.5) * (2 / Float(side)) - 1
                let noise = source.stereo()
                let falloff = saturate(1 - st.x * st.x - st.y * st.y)
                let v = 0.83 + 0.13 * noise.y
                pixels.append(V4(v, v, v, saturate(falloff * (0.6 + 0.4 * noise.x))))
            }
        }
        return try! Texture2D(width: side, height: side, pixels: pixels)
    }()

    func append(to draws: inout [Draw], tick now: Int, camera: Camera) {
        let origin = V3(point - camera.position)
        let distance = length(origin)
        guard distance < min(camera.far + 4, 160), dot(origin, camera.forward) > -4 else { return }
        let time = Float(now - tick) / 60
        var rng = SoundNoise(seed: UInt64(seed))
        let right = camera.right, up = camera.up
        let count = 12 + Int(48 * intensity)
        let strength = 0.2 + 0.8 * intensity
        var chips = MeshBuilder(vertices: count * 3, triangles: count)
        var plume = MeshBuilder(vertices: 32, triangles: 16)
        for i in 0..<count {
            let a = rng.stereo(), b = rng.stereo(), c = rng.stereo()
            let direction = V3(a.x, a.y, b.x)
            if i < 8 {
                let center = direction * ((0.18 + time * 0.8) * strength) + V3(0, time * 0.44, 0)
                let size = (0.27 + 0.32 * time) * strength
                let u = (right * c.x + up * c.y) * size
                let v = (up * c.x - right * c.y) * size
                let j = UInt32(plume.vertices.count)
                let n = normalized(-camera.forward + 0.45 * direction)
                plume.vertices.append(Vertex(position: center - u - v, normal: n, uv: V2(0, 1)))
                plume.vertices.append(Vertex(position: center + u - v, normal: n, uv: V2(1, 1)))
                plume.vertices.append(Vertex(position: center + u + v, normal: n, uv: V2(1, 0)))
                plume.vertices.append(Vertex(position: center - u + v, normal: n, uv: V2(0, 0)))
                plume.quad(j, j + 1, j + 2, j + 3)
            }
            let remaining = saturate((0.49 + 0.23 * b.y - time) * 5)
            guard remaining > 0 else { continue }
            let center = direction * ((0.06 + 3.65 * time) * strength) + V3(0, time * (1.5 - 4.905 * time), 0)
            let size = (0.025 + 0.017 * c.y) * remaining * strength
            let roll = time * (22 * c.x) + 5 * a.x
            let u = (right * cosf(roll) + up * sinf(roll)) * size
            let v = (up * cosf(roll) - right * sinf(roll)) * size
            let normal = normalized(direction + 0.45 * v)
            let j = UInt32(chips.vertices.count)
            for p in [center - u - v, center + u, center + 0.4 * v] {
                chips.vertices.append(Vertex(position: p, normal: normal, uv: .zero))
            }
            chips.triangle(j, j + 1, j + 2)
        }
        if !chips.indices.isEmpty {
            draws.append(Draw(mesh: chips.build(), material: Material(color: color * 0.7, roughness: 0.97), offset: origin))
        }
        let chalk = mix(color, V3(0.74, 0.68, 0.56), 0.6)
        let material = Material(color: chalk, roughness: 1, albedo: Self.dust, alphaCutoff: min(1, 0.43 + time * 0.48))
        draws.append(Draw(mesh: plume.build(), material: material, offset: origin))
    }
}

extension Game {
    func recordFracture(at point: D3, released: Int, energy: Float, color: V3) {
        let salt = UInt32(truncatingIfNeeded: tick) &+ (fractureEvents.last?.seed ?? UInt32(truncatingIfNeeded: seed))
        let strength = min(1, energy * 0.095 + Float(released).squareRoot() * 0.24)
        if fractureEvents.count == FractureEvent.capacity { fractureEvents.removeFirst() }
        fractureEvents.append(FractureEvent(tick: tick, point: point, color: color, intensity: strength,
                                            seed: salt &* 1_664_525 &+ 1_013_904_223))
    }
}
