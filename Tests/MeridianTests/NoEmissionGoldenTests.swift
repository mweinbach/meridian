import XCTest
@testable import Meridian

/// Nothing in this scene emits, so emission maps and light sampling must not
/// move a single bit of it. The digests were taken from the commit before
/// emission maps existed; the rasterised one was taken again when software
/// sun shadows started looking up off the surface, and again when the near
/// shadow volume began fitting bounded scenes and clamping receiver-plane PCF
/// offsets at concave corners. Both digests were taken again when Software
/// switched to Metal's daytime procedural sky and height-attenuated fog (and
/// the rasteriser matched Metal's indirect ambient, grazing Fresnel and
/// height-correlated Smith masking). The rasterised digest was updated again
/// when Software matched Metal's fixed 2048 near shadow map size instead of
/// scaling down to 256 at 48 x 32, and again when Software switched its compact
/// sun shadow lookup from 1 bilinear tap to Metal's 4-tap rotated bilinear PCF.
final class NoEmissionGoldenTests: XCTestCase {
    private func quad(_ corners: [V3], normal: V3) -> Mesh {
        let uvs = [V2(0, 0), V2(1, 0), V2(1, 1), V2(0, 1)]
        let vertices = zip(corners, uvs).map { Vertex(position: $0, normal: normal, uv: $1) }
        return Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3])
    }

    private func scene() throws -> RenderScene {
        let checker = try Texture2D(width: 2, height: 2, pixels: [V4(0.9, 0.2, 0.1, 1), V4(0.1, 0.3, 0.8, 1),
                                                                  V4(0.2, 0.7, 0.3, 1), V4(0.8, 0.8, 0.7, 1)])
        let floor = quad([V3(-4, -1, 1), V3(4, -1, 1), V3(4, -1, -9), V3(-4, -1, -9)], normal: V3(0, 1, 0))
        let wall = quad([V3(-2, -1, -6), V3(2, -1, -6), V3(2, 2, -6), V3(-2, 2, -6)], normal: V3(0, 0, 1))
        let block = quad([V3(-0.5, -1, -3), V3(0.5, -1, -3), V3(0.5, 0, -3), V3(-0.5, 0, -3)], normal: V3(0, 0, 1))
        let draws = [Draw(mesh: floor, material: Material(color: V3(0.6, 0.55, 0.5), roughness: 0.8), offset: .zero),
                     Draw(mesh: wall, material: Material(roughness: 0.6, albedo: checker), offset: .zero),
                     Draw(mesh: block, material: Material(color: V3(0.9, 0.7, 0.3), metallic: 1, roughness: 0.25),
                          offset: V3(0.8, 0, 0), yaw: 0.4)]
        let lamp = PointLight(position: D3(-1.5, 0.5, -2), color: V3(1, 0.8, 0.6), intensity: 12, radius: 20)
        return RenderScene(camera: Camera(position: D3(0, 0.2, 0), fovY: 0.9), draws: draws, lights: [lamp])
    }

    static func digest(_ frame: HDRFrame) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for pixel in frame.pixels {
            for value in [pixel.x, pixel.y, pixel.z] {
                hash = (hash ^ UInt64(value.bitPattern)) &* 1099511628211
            }
        }
        return hash
    }

    func testPathTracedSceneWithoutEmissionKeepsItsBytes() throws {
        try skipUnlessRecordedHere()
        let frame = try RayRenderer().render(scene(), settings: RenderSettings(width: 24, height: 16), samples: 4, bounces: 3)
        XCTAssertEqual(Self.digest(frame), Self.traced)
    }

    func testRasterisedSceneWithoutEmissionKeepsItsBytes() throws {
        try skipUnlessRecordedHere()
        let frame = try SoftwareRenderer().render(scene(), settings: RenderSettings(width: 48, height: 32))
        XCTAssertEqual(Self.digest(frame), Self.rasterised)
    }

    static let traced: UInt64 = 8876475624623032372
    static let rasterised: UInt64 = 9250782787334049520
}
