import XCTest
@testable import Meridian

/// The dense sphere, the light one without maps and the light one with its
/// baked normal map, drawn by the software renderer from one camera.
final class DetailBakePictureTests: XCTestCase {
    typealias F = DetailBakeFixtures

    /// Fine, shallow bumps: the silhouette barely moves, so the difference is shading.
    static func radius(_ d: V3) -> Float { 1 + 0.008 * sinf(17 * d.x) * sinf(17 * d.y) * sinf(17 * d.z) }

    /// The true normal from the surface's own derivatives along two directions across `d`.
    static func normal(_ d: V3) -> V3 {
        let u = normalized(cross(abs(d.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0), d)), v = cross(d, u), e: Float = 1e-3
        func point(_ q: V3) -> V3 { normalized(q) * radius(normalized(q)) }
        let n = normalized(cross(point(d + u * e) - point(d - u * e), point(d + v * e) - point(d - v * e)))
        return dot(n, d) < 0 ? -n : n
    }

    func testBakedNormalsBringTheLightModelsPictureCloseToTheDenseOne() throws {
        let high = F.sphere(segments: 1024, rings: 512, radius: Self.radius, normal: Self.normal)
        let low = F.sphere(segments: 48, rings: 24)
        var options = DetailBakeOptions()
        options.maps = [.normal]
        options.width = 2048
        options.height = 1024
        let bake = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)], options: options)
        let mapped = Material(normalMap: try Texture2D(data: try bake.png(.normal, bits: 16), sRGB: false))

        let settings = try RenderSettings(width: 320, height: 320)
        let camera = Camera(fovY: 0.75)
        func render(_ mesh: Mesh, _ material: Material) -> HDRFrame {
            var scene = RenderScene(camera: camera, draws: [Draw(mesh: mesh, material: material, offset: V3(0, 0, -3.4), yaw: 0.4)],
                                    sunColor: V3(repeating: 3), fogDensity: 0)
            scene.sunDirection = normalized(V3(-0.8, 0.35, 0.45))
            return SoftwareRenderer().render(scene, settings: settings)
        }
        let truth = render(high, Material()), plain = render(low, Material()), baked = render(low, mapped)

        // Compare only where all three cover the pixel, so the bumpy silhouette does not count.
        let background = truth.pixels[0]
        func difference(_ a: HDRFrame) -> (mean: Float, worst: Float) {
            var sum: Float = 0, worst: Float = 0, count = 0
            for i in 0..<a.pixels.count where [truth, plain, baked].allSatisfy({ length($0.pixels[i] - background) > 1e-3 }) {
                let d = length(a.pixels[i] - truth.pixels[i])
                sum += d
                worst = max(worst, d)
                count += 1
            }
            XCTAssertGreaterThan(count, 40_000)
            return (sum / Float(count), worst)
        }
        let without = difference(plain), with = difference(baked)
        print("PICTURE without maps mean \(without.mean) worst \(without.worst); with maps mean \(with.mean) worst \(with.worst)")
        XCTAssertLessThan(with.mean, without.mean * 0.25)
        XCTAssertLessThan(with.mean, 0.008)

        if let folder = ProcessInfo.processInfo.environment["MERIDIAN_BAKE_PICTURES"] {
            let url = URL(fileURLWithPath: folder)
            for (name, frame) in [("high", truth), ("low", plain), ("low-mapped", baked)] {
                try frame.png(settings: settings).write(to: url.appendingPathComponent("\(name).png"))
            }
            try bake.png(.normal).write(to: url.appendingPathComponent("normal-map.png"))
        }
    }
}
