import Foundation

/// Shared by the software renderer, CPU rays, bounced illumination and both GPU
/// APIs. The three packed vectors use camera-relative metres, inverse squared
/// radius, RGB radiant intensity and the cosine-space spotlight transition.
@_spi(MeridianShaders) public struct LocalLight: Sendable, BitwiseCopyable {
    public let position, power, cone: V4

    public init(_ light: PointLight, eye: D3) {
        position = V4(V3(light.position - eye), 1 / (light.radius * light.radius))
        let rgb = light.color * light.intensity
        if let spot = light.cone {
            let outside = cosf(spot.outer)
            cone = V4(normalized(spot.direction), outside)
            power = V4(rgb, 1 / max(1e-7, cosf(spot.inner) - outside))
        } else {
            cone = .zero
            power = V4(rgb, 0)
        }
    }

    var center: V3 { V3(position.x, position.y, position.z) }
    var radiance: V3 { V3(power.x, power.y, power.z) }

    func weight(towardLight l: V3) -> Float {
        if power.w == 0 { return 1 }
        let t = saturate((-dot(l, V3(cone.x, cone.y, cone.z)) - cone.w) * power.w)
        return t * t * (3 - 2 * t)
    }
}

/// One 32-bit light mask per screen tile. Project a conservative bounding
/// box clipped to the near plane, including lights whose center is behind
/// the camera. The final spherical and cone falloffs are evaluated per pixel.
@_spi(MeridianShaders) public struct LightGrid: Sendable {
    public static let columns = 16, rows = 9
    public private(set) var masks = [UInt32](repeating: 0, count: columns * rows)

    public init(_ scene: RenderScene, aspect: Float) {
        self.init(scene.camera, aspect: aspect,
                  spheres: scene.lights.map { (V3($0.position - scene.camera.position), $0.radius) })
    }

    /// Up to 32 spheres of influence, each centred in metres from the eye.
    init(_ camera: Camera, aspect: Float, spheres: [(center: V3, radius: Float)]) {
        let vertical = camera.verticalExtent, horizontal = vertical * aspect
        let right = camera.right, up = camera.up, forward = camera.forward
        for (i, sphere) in spheres.enumerated() {
            let p = sphere.center, z = dot(p, forward)
            let radius = sphere.radius + 0.001
            let near = max(z - radius, camera.near), far = min(z + radius, camera.far)
            guard far >= near else { continue }

            func range(_ c: Float, _ extent: Float, _ count: Int) -> ClosedRange<Int>? {
                let low = (c - radius) / (camera.isOrthographic ? 1 : (c < radius ? near : far))
                let high = (c + radius) / (camera.isOrthographic ? 1 : (c < -radius ? far : near))
                guard low <= extent, high >= -extent else { return nil }
                func tile(_ v: Float) -> Int { min(count - 1, Int(saturate(0.5 + 0.5 * v / extent) * Float(count))) }
                return tile(low)...tile(high)
            }
            guard let x = range(dot(p, right), horizontal, Self.columns),
                  let y = range(-dot(p, up), vertical, Self.rows) else { continue }
            for row in y {
                for col in x { masks[row * Self.columns + col] |= 1 << i }
            }
        }
    }

    /// The tiles each emitter light reaches before it has faded out.
    init(_ camera: Camera, aspect: Float, lights: [SurfaceLight]) {
        self.init(camera, aspect: aspect, spheres: lights.map { ($0.position, (1 / $0.range.x).squareRoot()) })
    }

    func mask(at uv: V2) -> UInt32 {
        let col = min(Self.columns - 1, Int(saturate(uv.x) * Float(Self.columns)))
        let row = min(Self.rows - 1, Int(saturate(uv.y) * Float(Self.rows)))
        return masks[row * Self.columns + col]
    }
}
