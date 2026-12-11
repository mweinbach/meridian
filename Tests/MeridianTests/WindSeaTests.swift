import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class WindSeaTests: XCTestCase {
    func testAuthoringAndDynamics() throws {
        var sea = Ocean()
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        XCTAssertNil(try decoder.decode(Ocean.self, from: Data("{}".utf8)).windSpeed)
        XCTAssertNil(OceanSurface(sea, eye: .zero, tick: 0).slopes)
        let baseline = sea.sample(x: 4.5, z: -1.1, seconds: 12)
        for speed: Float in [-0.01, .nan, 40.1, .infinity] {
            sea.windSpeed = speed
            XCTAssertFalse(sea.isValid)
        }
        for speed: Float in [0, 8.4, 40] {
            sea.windSpeed = speed
            XCTAssertTrue(sea.isValid)
            XCTAssertEqual(try decoder.decode(Ocean.self, from: encoder.encode(sea)), sea)
            let sample = sea.sample(x: 4.5, z: -1.1, seconds: 12)
            if speed == 0 { XCTAssertEqual(sample, baseline) }
            else {
                XCTAssertNotEqual(sample, baseline)
                XCTAssertLessThan(abs(sample.elevation - baseline.elevation), 0.13)
                let vertex = OceanSurface(sea, eye: D3(4.5, 3, -1.1), tick: 720).mesh.vertices[0]
                XCTAssertEqual(Double(vertex.position.y), sample.elevation - sea.level, accuracy: 1e-6)
                XCTAssertEqual(vertex.normal, sample.normal)
            }
        }
        let view = OceanSurface(sea, eye: .zero, tick: 35)
        XCTAssertNotNil(view.slopes)
        XCTAssertTrue(view.draw(eye: .zero).material.normalMap === view.slopes)
    }

    func testWindWaveFoamTracksImpactAcrossRingSeamThenDecays() {
        let sea = Ocean(spray: 0.7, windSpeed: 9)
        let impact = HullSplash(tick: 100, seed: 5, point: D3(0, 0, 3),
                                outward: V3(0, 0, 1), drift: .zero, wind: .zero, speed: 1.6, width: 0.22)
        let a = OceanSurface(sea, eye: .zero, tick: 108)
        let b = OceanSurface(sea, eye: .zero, tick: 108, impacts: [impact])
        let c = OceanSurface(sea, eye: .zero, tick: 108, impacts: [
            HullSplash(tick: 78, seed: 5, point: impact.point, outward: impact.outward, drift: .zero,
                       wind: .zero, speed: 1.6, width: 0.22)
        ])
        var left = 0, right = 0
        for i in a.mesh.vertices.indices {
            let base = a.mesh.vertices[i], disturbed = b.mesh.vertices[i]
            XCTAssertEqual(base.position, disturbed.position)
            XCTAssertEqual(base.uv, c.mesh.vertices[i].uv)
            if disturbed.uv.x > base.uv.x {
                XCTAssertLessThan(abs(base.position.z - 3), 0.5)
                XCTAssertLessThan(abs(base.position.x), 0.5)
                if base.position.x < 0 { left += 1 }
                if base.position.x > 0 { right += 1 }
            }
        }
        XCTAssertGreaterThan(left, 0)
        XCTAssertGreaterThan(right, 0)
    }

    func testTwoBandsAreNormalizedDirectionalAndSeekable() {
        let start = WindSea.slopes(seconds: 14)
        let next = WindSea.slopes(seconds: 14 + Game.timeStep)
        let replay = WindSea.slopes(seconds: 14)
        let a = start.levels[0].pixels, b = next.levels[0].pixels
        XCTAssertEqual(a, replay.levels[0].pixels)
        var energy = V4.zero, movement = V4.zero
        for i in a.indices {
            let v = (a[i] - 0.5) * 4
            let d = (a[i] - b[i]) * 4
            energy += v * v
            movement += d * d
        }
        energy /= Float(a.count)
        movement /= Float(a.count)
        XCTAssertEqual(energy.x + energy.y, 1, accuracy: 0.0001)
        XCTAssertEqual(energy.z + energy.w, 1, accuracy: 0.0001)
        XCTAssertGreaterThan(energy.x, 2 * energy.y)
        XCTAssertGreaterThan(energy.z, energy.w)
        // Faster capillary waves must not move in lockstep with the swell.
        XCTAssertGreaterThan(movement.x + movement.y, 0.004)
        XCTAssertLessThan(movement.x + movement.y, 0.16)
        XCTAssertGreaterThan(movement.z + movement.w, 3 * (movement.x + movement.y))
        XCTAssertLessThan(movement.z + movement.w, 0.95)
        for component in 0..<4 {
            XCTAssertEqual(start.levels.last!.pixels[0][component], 0.5, accuracy: 1e-6)
        }
    }

    func testWindDetailWrapsWithFloatingOrigin() {
        let axis = Ocean(direction: V2(-0.801, 0.61)).detailAxis
        let cross = V2(-axis.y, axis.x)
        let tile = WindSea.slopes(seconds: 36_000.75)
        for scale: Float in [16, 2] {
            func at(_ p: V2) -> V4 {
                let uv = V2((p * axis).sum(), (p * cross).sum()) / scale
                return tile.sample(uv, lod: 1.3)
            }
            let point = V2(3, -4)
            XCTAssertEqual(at(point), at(point + V2(4096, 0)))
            XCTAssertEqual(at(point), at(point - V2(0, 4096)))
        }
    }

    func testCachedRingsMatchThePhysicalFieldAcrossCuts() {
        let packet = Ocean.Breaker(center:SIMD2(2.3,-1.4), direction:V2(-0.42,0.9),
                                   width:3.5,height:1.73,firstTick:720,shelter:0.4)
        let sea = Ocean(height:0.738,wavelength:11.9,chop:0.915,windSpeed:8.4,breakers:[packet])
        let seed = OceanSurface(sea,eye:.zero,tick:0)
        for (eye,tick) in [(D3(1.1,1,-0.8),715),(D3(-3,2,5),755),(D3(1e12,0,-1e12),1441)] {
            let surface = OceanSurface(sea,eye:eye,tick:tick,reuse:seed.rings)
            let field = WaveField(sea,anchor:SIMD2(eye.x,eye.z),seconds:Double(tick)*Game.timeStep)
            for i in stride(from:1,to:surface.mesh.vertices.count,by:139) {
                let v = surface.mesh.vertices[i]
                let k = (i-1)/256+1
                let q = V2(v.position.x,v.position.z)
                let r = (q*q).sum().squareRoot()
                let previous = Float(k-1)
                let last = 0.055*previous+0.000012*previous*previous*previous+608*powf(previous/136,12)
                let exact = field.sample(q,footprint:max(r-last,r*(2*Float.pi/256)))
                XCTAssertEqual(v.position.y,Float(exact.elevation),accuracy:0.00002)
                XCTAssertLessThan(length(v.normal-exact.normal),0.00003)
                XCTAssertEqual(v.uv.x,exact.crest,accuracy:0.00003)
            }
        }
    }
}
