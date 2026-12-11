#if os(macOS)
import XCTest
import func Metal.MTLCreateSystemDefaultDevice
@_spi(MeridianShaders) @testable import Meridian

final class MetalRayCoastTests: XCTestCase {
    private let tint = V3(0.019,0.067,0.066)
    private let pressure = V4(0.058,0.86,0.064,0.77)
    private let runoff = V4(0.9,0.62,0.77,0.51)

    private func renderer() throws -> MetalRayRenderer {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
              device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2 else {
            throw XCTSkip("No ray-tracing Metal device")
        }
        return try MetalRayRenderer()
    }

    private func chart(_ value: V4) throws -> Texture2D {
        try Texture2D(width: 4, height: 4, pixels: Array(repeating: value, count: 16))
    }

    private func sheet(_ y: Float, _ material: Material, span: Float = 9) -> Draw {
        let corners = [V2(-1,1), V2(1,1), V2(1,-1), V2(-1,-1)]
        let vertices = corners.map {
            Vertex(position: V3($0.x*span,y-1,$0.y*9),normal: V3(0,1,0),uv: .zero)
        }
        return Draw(mesh: Mesh(vertices: vertices, indices: [0,1,2,0,2,3]), material: material, offset: .zero)
    }

    private func tank(wind: Float? = nil, foam: Float = 1, wash: V4 = .zero,
                      bubbles: V4 = .zero, sky: Float = 0.85, origin: Double = 0,
                      objects: [Draw] = []) throws -> RenderScene {
        let wave = Ocean.Breaker(center: .zero,direction: V2(1,0),width: 2,height: 1,firstTick: 120)
        let ocean = Ocean(height: 0,foam: foam,color: tint,reflections: false,windSpeed: wind,breakers: [wave])
        let map = try Texture2D(width: 2,height: 1,pixels: Array(repeating: V4(V3(repeating:sky),1),count:2))
        let water = try Material(color: tint,roughness: 0.14,albedo: chart(wash),
                                 normalMap: chart(V4(repeating: 0.5)),kind: .water,orm: chart(bubbles))
        var scene = RenderScene(camera: Camera(position: D3(origin,1,0),pitch: -1.42,fovY: 0.61),
                                draws: [sheet(0,water)]+objects,sunColor: .zero,fogDensity: 0,time: 0.35,waterLevel: 0)
        scene.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: map),sky: SkyLight(map: "uniform"))
        scene.ocean = ocean
        return scene
    }

    func testCalmBreakerUsesTheContactAndFoamChartsAndClearsStaleBindings() throws {
        let ray = try renderer()
        let settings = try RenderSettings(width: 39, height: 23)
        func image(_ scene: RenderScene) throws -> [V3] {
            try ray.render(scene, settings: settings, samples: 32, bounces: 1).pixels
        }
        let cells = V4(0.44,0.25,0.50,0.28)
        var sea = try tank(bubbles: cells)
        let quiet = try image(sea)
        // Only the chart changes. The acceleration structure is reused.
        sea.oceanContact = try chart(pressure)
        let crest = try image(sea)
        sea.oceanContact = nil
        XCTAssertEqual(try image(sea), quiet)
        func mean(_ values: [V3]) -> Float { values.reduce(0) { $0+$1.y } / Float(values.count) }
        var bare = try tank()
        bare.oceanContact = try chart(pressure)
        XCTAssertGreaterThan(mean(crest), try mean(image(bare))+0.07)
        XCTAssertGreaterThan(mean(crest), mean(quiet)+0.15)
        var wrapped = try tank(bubbles: cells,origin: 4096)
        wrapped.oceanContact = try chart(pressure)
        XCTAssertEqual(try image(wrapped),crest)
        let dry = try image(tank(foam: 0))
        var noFoam = try tank(foam: 0,wash: V4(0,1,0,0),bubbles: cells)
        noFoam.oceanContact = try chart(pressure)
        XCTAssertEqual(try image(noFoam),dry)
    }

    func testReturningWaterSharesRasterResponseWithoutCoveringThePost() throws {
        let ray = try renderer(), raster = try MetalRenderer()
        let settings = try RenderSettings(width: 39,height: 23)
        let post = sheet(0.6,Material(color: .zero,metallic: 1,emission: V3(0.52,0.02,0.009)),span: 0.038)
        let quiet = try tank(wind: 8.4,objects: [post])
        let churning = try tank(wind: 8.4,wash: runoff,objects: [post])
        let before = try ray.render(quiet, settings: settings, samples: 64,bounces: 1)
        let after = try ray.render(churning, settings: settings, samples: 64,bounces: 1)
        let reference = try raster.render(churning,settings: settings)
        let center = after.pixels.count/2
        XCTAssertEqual(before.pixels[center],after.pixels[center])
        XCTAssertGreaterThan(after.pixels[center].x,0.50)
        func mean(_ frame: HDRFrame) -> V3 { frame.pixels.reduce(.zero,+)/Float(frame.pixels.count) }
        XCTAssertGreaterThan(mean(after).y,mean(before).y+0.12)
        XCTAssertLessThan(length(mean(after)-mean(reference)),0.022)
        let stone = sheet(0.045,Material(color: V3(0.29,0.13,0.075),roughness: 0.82))
        var wall = try tank(objects: [stone])
        let dry = try ray.render(wall,settings: settings,samples: 32,bounces: 1)
        wall.oceanContact = try chart(pressure)
        let wet = try ray.render(wall,settings: settings,samples: 32,bounces: 1)
        XCTAssertGreaterThan(mean(wet).z,mean(dry).z+0.08)
    }

    func testWaterColumnAttenuatesSubmergedLightAndDoesNotGlowInTheDark() throws {
        let ray = try renderer(), settings = try RenderSettings(width: 9,height: 9)
        let white = Material(color: .zero,metallic: 1,emission: V3(repeating: 1))
        func average(_ scene: RenderScene) throws -> V3 {
            let frame = try ray.render(scene,settings: settings,samples: 64,bounces: 1)
            return frame.pixels.reduce(.zero,+) / Float(frame.pixels.count)
        }
        var unlit = try tank(wash: runoff,sky: 0)
        unlit.oceanContact = try chart(pressure)
        XCTAssertLessThan(try average(unlit).max(),0.0001)
        let close = try average(tank(foam: 0,sky: 0,objects: [sheet(-0.025,white)]))
        let far = try average(tank(foam: 0,sky: 0,objects: [sheet(-0.9,white)]))
        XCTAssertGreaterThan(close.min(),0.78)
        XCTAssertLessThan(far.max(),0.15)
        XCTAssertGreaterThan(far.z,2*far.x)
        var submerged = RenderScene(camera: Camera(position: D3(0,-1,0),pitch: -1.42,fovY: 0.61),
                                    draws: [sheet(0.1,white)],sunColor: .zero,fogDensity: 0,waterLevel: 0)
        submerged.imageLighting = unlit.imageLighting
        submerged.ocean = unlit.ocean
        XCTAssertLessThan(try average(submerged).max(),0.15)
    }
}
#endif
