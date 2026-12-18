import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class SoftwareCoastTests: XCTestCase {
    private let wave = Ocean.Breaker(center: .zero, direction: V2(0, 1), width: 2.35,
                                     height: 1.32, firstTick: 91, duration: 0.91, seed: 401)

    private func field(_ value: V4) throws -> Texture2D {
        try Texture2D(width: 4, height: 4, pixels: Array(repeating: value, count: 16))
    }

    private func sheet(_ material: Material, y: Float = -1, halfWidth: Float = 2,
                       flow: V2 = .zero, normal: V3 = V3(0, 1, 0)) -> Draw {
        let points = [V3(-halfWidth,y,2), V3(halfWidth,y,2), V3(halfWidth,y,-2), V3(-halfWidth,y,-2)]
        let vertices = points.map { Vertex(position: $0, normal: normal, uv: flow) }
        return Draw(mesh: Mesh(vertices: vertices, indices: [0,1,2,0,2,3]), material: material, offset: .zero)
    }

    private func view(pool: Texture2D? = nil, contact: Texture2D? = nil, foam: Float = 1,
                      wind: Float = 0, waveUV: V2 = .zero, bubbles: Texture2D? = nil,
                      eye: D3 = D3(0,1,0), foreground: [Draw] = []) throws -> RenderScene {
        let sea = Ocean(height: 0, foam: foam, direction: V2(1,0), reflections: false,
                        windSpeed: wind, breakers: [wave])
        let water = Material(color: sea.color, roughness: 0.14, albedo: pool, kind: .water, orm: bubbles)
        let camera = Camera(position: eye, pitch: -.pi/2, fovY: 0.8)
        var result = RenderScene(camera: camera, draws: [sheet(water, flow: waveUV)] + foreground,
                                 sunColor: .zero, fogDensity: 0, time: 1.75, waterLevel: 0)
        result.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: try field(V4(0.72,0.84,1,1))),
                                             sky: SkyLight(map: "studio"))
        result.ocean = sea
        result.oceanContact = contact
        return result
    }

    private func render(_ scene: RenderScene, side: Int = 13) throws -> [V3] {
        let settings = try RenderSettings(width: side, height: side)
        let a = SoftwareRenderer().render(scene, settings: settings)
        let b = try RayRenderer().render(scene, settings: settings, samples: 4, bounces: 1)
        return a.pixels + b.pixels
    }

    private func means(_ pixels: [V3]) -> V2 {
        let n = pixels.count / 2
        return V2(pixels.prefix(n).reduce(0) { $0 + $1.y }, pixels.suffix(n).reduce(0) { $0 + $1.y }) / Float(n)
    }

    func testAnchoredChartsClampAtTheirEdgesAndRejectTheFallback() throws {
        let colors = [V4(1,0,0,0), V4(0,1,0,0), V4(0,0,1,0), V4(0,0,0,1)]
        let chart = try Texture2D(width: 2, height: 2, pixels: colors)
        let eye = D3(-4096.0625, 1, 1e9 + 0.09375)
        func lighting(_ chart: Texture2D) throws -> SoftwareLighting {
            try SoftwareLighting(view(contact: chart, eye: eye), extent: V2(repeating: 1), shadows: nil, reflection: nil)
        }
        let l = try lighting(chart), reach = OceanContact.reach
        let center = V3(-0.0625, 0, -0.09375)
        XCTAssertEqual(l.coast(at: center), V4(repeating: 0.25))
        XCTAssertEqual(l.coast(at: center + V3(0.001-reach,0,0.001-reach)), colors[0])
        XCTAssertEqual(l.coast(at: center + V3(reach-0.001,0,reach-0.001)), colors[3])
        XCTAssertEqual(l.coast(at: center + V3(reach,0,0)), .zero)
        let fallback = try Texture2D(width: 1, height: 1, pixels: [V4(repeating: 1)])
        XCTAssertEqual(try lighting(fallback).coast(at: center), .zero)
    }

    func testCalmBreakersReadReturningWaterButShelterAndSpentWetnessStayClear() throws {
        let base = means(try render(view()))
        let sheltered = means(try render(view(pool: field(V4(0,1,0,0)), contact: field(V4(0,0,0.3,1)))))
        XCTAssertEqual(sheltered, base)
        for signal in [V4(1,0,0,0), V4(0,0,1,0), V4(0,0,0,1)] {
            let lit = means(try render(view(pool: field(signal), bubbles: field(V4(repeating: 0.6)))))
            XCTAssertGreaterThan((lit - base).min(), 0.01)
        }
        let impact = means(try render(view(contact: field(V4(0.05,1,0,0.6)), bubbles: field(V4(repeating: 0.6)))))
        XCTAssertGreaterThan((impact - base).min(), 0.05)
    }

    func testRealReturnChartUsesTheSnappedAnchorAfterCameraMoves() throws {
        let sea = Ocean(height: 0, foam: 1, windSpeed: 0, breakers: [wave])
        let step = Draw(mesh: .cube(), material: Material(), offset: V3(0, 0.14, 0.315),
                        scale: V3(2.7, 1, 1.91))
        let bed = try XCTUnwrap(BreakerBed(wave: wave, level: 0, obstacles: [OceanObstacle(draw: step, surface: .stone)]))
        var flow = BreakerFlow(bed: bed)
        flow.advance(to: 120, ocean: sea, strike: wave.firstTick)
        XCTAssertTrue(flow.wake.active)
        let pass = BreakerPass(states: [0: flow])
        func chart(_ eye: D3) throws -> Texture2D {
            try XCTUnwrap(pass.washMap(ocean: sea, camera: Camera(position: eye), tick: wave.firstTick + 120))
        }
        let first = try chart(D3(0,1,0))
        let level = first.levels[0]
        XCTAssertEqual(level.height, level.width * 2)
        let peak = try XCTUnwrap((0..<(level.width*level.width)).max { level.pixels[$0].x < level.pixels[$1].x })
        let pitch = 2 * OceanContact.reach / Float(level.width)
        let q = V2(Float(peak % level.width), Float(peak / level.width))
        let point = (q + 0.5) * pitch - OceanContact.reach
        let eye = D3(Double(point.x), 1, Double(point.y))
        let pool = try chart(eye)
        let a = try view(pool: pool, eye: eye)
        let clear = means(try render(view(eye: eye)))
        let foam = means(try render(a))
        XCTAssertGreaterThan(level.pixels[peak].x, 0.1)
        XCTAssertGreaterThan((foam-clear).min(), 0.01)
        // Compare against the solver's projection on both sides of a grid
        // boundary, including negative relative Z.
        for delta in [D3.zero, D3(0.27,0,-0.239), D3(0.27,0,-0.268)] {
            let shifted = eye + delta, map = try chart(shifted)
            let scene = try view(pool: map, eye: shifted)
            let l = SoftwareLighting(scene, extent: V2(repeating: 1), shadows: nil, reflection: nil)
            let actual = l.washSample(map, l.shoreUV(V3(eye - shifted)))
            let scale = Double(OceanContact.density)
            let origin = (SIMD2(shifted.x, shifted.z) * scale).rounded(.down) / scale
            let target = V2(SIMD2(eye.x, eye.z) - origin)
            let uv = (target / (2 * OceanContact.reach) + 0.5) * V2(1,0.5)
            let expected = map.sample(uv, lod: 0)
            let flow = level.pixels[peak+level.width*level.width]
            XCTAssertGreaterThan(flow.z, 0.1)
            XCTAssertEqual(actual.current.x, flow.x/max(0.32,flow.z), accuracy: 0.0001)
            XCTAssertEqual(actual.current.y, flow.y/max(0.32,flow.z), accuracy: 0.0001)
            for c in 0..<4 {
                XCTAssertEqual(actual.pool[c], expected[c], accuracy: 0.0001)
                XCTAssertEqual(actual.pool[c], level.pixels[peak][c], accuracy: 0.0001)
            }
        }
    }

    func testShorelineImpactTracksWhatTheWaveHits() throws {
        let points = [V3(0,-1.7,-2.4), V3(0,1.7,-2.4), V3(0,1.7,2.4), V3(0,-1.7,2.4)]
        let vertices = points.map { Vertex(position: $0, normal: V3(-1,0,0), uv: .zero) }
        let wall = Draw(mesh: Mesh(vertices: vertices, indices: [0,2,1,2,0,3]), material: Material(), offset: .zero)
        let waves = WaveField(Ocean(height: 0, direction: V2(1,0)), anchor: .zero, seconds: 1.5)
        func sample(_ kind: FootstepSurface) throws -> V2 {
            let obstacle = OceanObstacle(draw: wall, surface: kind, velocity: V3(-1.85,0,0))
            let contact = try XCTUnwrap(OceanContact(field: waves, obstacles: [obstacle], tick: 90))
            return try means(render(view(contact: contact.texture, bubbles: field(V4(repeating: 0.45)))))
        }
        let open = means(try render(view()))
        let stone = try sample(.stone), sand = try sample(.sand)
        XCTAssertGreaterThan((sand-open).min(), 0.005)
        XCTAssertGreaterThan((stone-sand).min(), 0.03)
    }

    func testFreshBubblesScatterBelowTheSurfaceBeforeTheyCollectInPatches() throws {
        let scene = try view()
        let sea = try XCTUnwrap(scene.ocean)
        let light = SoftwareLighting(scene,extent:V2(repeating:1),shadows:nil,reflection:nil)
        func average(_ pool: V4) throws -> V2 {
            let water = Material(color:sea.color,albedo:try field(pool),kind:.water,orm:WindSea.foam)
            var total = V2.zero
            for y in 0..<24 {
                for x in 0..<24 {
                    let p = V3(Float(x)*0.083,-1,Float(y)*0.083)
                    let sample = light.coastalWater(water,ocean:sea,wave:.zero,at:p,geometric:V3(0,1,0),
                                                    view:V3(0,1,0),pixel:0.003)
                    total += V2(sample.medium.y,sample.foam)
                }
            }
            return total/576
        }
        // At equal entrained air the incoming wash has more of it in
        // suspension. The older return carries a denser surface layer.
        let fresh = try average(V4(0,0,0,1))
        let returned = try average(V4(0.68/0.78,0,0,0))
        XCTAssertGreaterThan(fresh.x,returned.x)
        XCTAssertGreaterThan(returned.y,fresh.y+0.025)
        XCTAssertGreaterThan(fresh.y,0.01)
    }

    func testShelterCanDampenWindButCannotTintOrBrightenCalmWater() throws {
        let slopes = try field(V4(0.68,0.45,0.52,0.61))
        let lee = try field(V4(0,1,0,0))
        func sample(_ wind: Float, _ sheltered: Bool) throws -> SoftwareCoast {
            let scene = try view(foam: 0, wind: wind)
            let sea = try XCTUnwrap(scene.ocean)
            let l = SoftwareLighting(scene, extent: V2(repeating: 1), shadows: nil, reflection: nil)
            let water = Material(color: sea.color, albedo: sheltered ? lee : nil, normalMap: slopes, kind: .water)
            return l.coastalWater(water, ocean: sea, wave: .zero, at: V3(0,-1,0), geometric: V3(0,1,0),
                                  view: V3(0,1,0), pixel: 0.01)
        }
        for speed: Float in [0, 11] {
            let a = try sample(speed, false), b = try sample(speed, true)
            XCTAssertEqual(a.medium, b.medium)
            XCTAssertEqual(b.foam, 0)
            if speed == 0 { XCTAssertEqual(a.normal, b.normal) }
            else { XCTAssertGreaterThan(b.normal.y, a.normal.y) }
        }
        let scene = try view(wind: 11)
        let sea = try XCTUnwrap(scene.ocean)
        let l = SoftwareLighting(scene, extent: V2(repeating: 1), shadows: nil, reflection: nil)
        let water = Material(color: sea.color, albedo: lee, normalMap: slopes, kind: .water)
        let cover = (0..<64).map { i in
            l.coastalWater(water, ocean: sea, wave: .zero, at: V3(Float(i)/8,-1,0),
                           geometric: V3(0,1,0), view: V3(0,1,0), pixel: 0.01).foam
        }
        XCTAssertEqual(cover.min(), 0)
        XCTAssertGreaterThan(cover.max() ?? 0, 0.02)
    }

    func testFoamPatternCannotChangeClearWaterRoughnessOrOcclusion() throws {
        let off = try render(view(foam: 0, wind: 8))
        let packed = try render(view(foam: 0, wind: 8, bubbles: field(V4(0,0,1,1))))
        XCTAssertTrue(off == packed)
        let crest = means(try render(view(waveUV: V2(1,0), bubbles: field(V4(repeating: 0.8)))))
        let clear = means(try render(view(foam: 0, waveUV: V2(1,0))))
        XCTAssertGreaterThan((crest-clear).min(), 0.04)
    }

    func testRayUsesOceanAbsorptionWithoutChangingASeparateLiquid() throws {
        let glow = sheet(Material(color: .zero, metallic: 1, emission: V3(repeating: 1)), y: -1.45)
        let black = ImageLighting(probe: EnvironmentProbe(panorama: try field(.zero)), sky: SkyLight(map: "black"))
        func trace(_ kind: SurfaceKind, ocean: Bool) throws -> V3 {
            let base = try view(foam: 0)
            let sea = try XCTUnwrap(base.ocean)
            let surface = sheet(Material(color: sea.color, roughness: 0.14, kind: kind))
            var scene = RenderScene(camera: Camera(position: D3(0,1,0), pitch: -.pi/2, fovY: 0.02),
                                    draws: [surface, glow], sunColor: .zero, fogDensity: 0)
            scene.imageLighting = black
            scene.ocean = ocean ? sea : nil
            let settings = try RenderSettings(width: 1, height: 1)
            return try RayRenderer().render(scene, settings: settings, samples: 512, bounces: 1).pixels[0]
        }
        let sea = try trace(.water, ocean: true)
        XCTAssertGreaterThan(sea.z, sea.x + 0.07)
        XCTAssertLessThan(sea.x, 0.3)
        XCTAssertEqual(try trace(.liquid, ocean: true), try trace(.liquid, ocean: false))
    }

    func testFoamControlDoesNotMaskAirborneWhitewaterOrRevealHiddenWater() throws {
        let returning = try field(V4(0,0,1,0))
        let airborne = sheet(Material(color: V3(0.8,0.9,1), kind: .whitewater), y: -0.7, flow: V2(0.85,0.8))
        let open = try render(view(foam: 0))
        let off = try render(view(pool: returning, foam: 0))
        XCTAssertTrue(open == off)
        let mist = means(try render(view(pool: returning, foam: 0, foreground: [airborne])))
        XCTAssertGreaterThan((mist - means(off)).min(), 0.12)
        let post = sheet(Material(color: .zero, metallic: 1, emission: V3(0.65,0.02,0)),
                         y: -0.45, halfWidth: 0.07)
        // Disable Metal-matched composite post-filtering (bloom + linear antialias)
        // so the ~1.5-pixel foreground post is not blended with the changed water behind it.
        let raw = SceneEffects(occlusion: 0, vignette: 0, saturation: 1, bloom: false)
        var behindScene = try view(pool: returning, foreground: [post]); behindScene.effects = raw
        var dryScene = try view(foreground: [post]); dryScene.effects = raw
        let behind = try render(behindScene)
        let dry = try render(dryScene)
        let count = behind.count / 2
        for center in [count / 2, count + count / 2] {
            XCTAssertEqual(behind[center], dry[center])
            XCTAssertGreaterThan(behind[center].x, 0.6)
        }
        XCTAssertGreaterThan((means(behind) - means(dry)).min(), 0.005)
    }
}
