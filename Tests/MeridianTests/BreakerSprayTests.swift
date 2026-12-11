import XCTest
@testable import Meridian

final class BreakerSprayTests: XCTestCase {
    private let impact = D3(4.536,-1.37,-17.204)

    private func post(x: Float, surface: FootstepSurface, top: Float = 0.4) -> OceanObstacle {
        let draw = Draw(mesh: .cube(), material: Material(), offset: V3(x, top - 0.55, 0),
                        scale: V3(0.4, 1.1, 0.46))
        return OceanObstacle(draw: draw, surface: surface)
    }

    func testSprayStartsOnExposedMaterialAndLeavesGapsBetweenPosts() throws {
        let wave = Ocean.Breaker(center: .zero, direction: V2(0, 1), width: 3.4, height: 1.5, firstTick: 0)
        let stone = post(x: -0.92, surface: .stone)
        let fender = post(x: 0.92, surface: .rubber)
        let bed = try XCTUnwrap(BreakerBed(wave: wave, level: 0, obstacles: [stone, fender]))
        let front = try XCTUnwrap(bed.strike)
        XCTAssertEqual(front.sample(-front.center).w, 0)
        XCTAssertEqual(front.sample(-0.92 - front.center).w, FootstepSurface.stone.waterResponse.breakage, accuracy: 0.001)
        XCTAssertEqual(front.sample(0.92 - front.center).w, FootstepSurface.rubber.waterResponse.breakage, accuracy: 0.001)

        let only = try XCTUnwrap(BreakerBed(wave: wave, level: 0, obstacles: [fender]))
        XCTAssertEqual(try XCTUnwrap(only.strike).center, 0.92, accuracy: only.cell)
        XCTAssertLessThan(try XCTUnwrap(only.strike).width, 0.6)
        let plume = try XCTUnwrap(BreakerSpray.draw(on: only, age: 0.18, wind: .zero, camera: Camera()))
        XCTAssertGreaterThan(plume.mesh.bounds.low.x, 0.25)
        let submerged = try XCTUnwrap(BreakerBed(wave: wave, level: 0,
                                                 obstacles: [post(x: 0, surface: .stone, top: -0.25)]))
        XCTAssertNil(BreakerSpray.draw(on: submerged, age: 0.18, wind: .zero, camera: Camera()))
    }

    private func strike(_ age: Float, height: Float = 1.8, wind: V3 = .zero, seed: UInt32 = 63874,
                        camera: Camera = Camera()) -> Draw? {
        BreakerSpray.draw(impact: impact, travel: V2(0.36,0.933), span: 3.45, height: height,
                          age: age, wind: wind, seed: seed, camera: camera)
    }

    func testWaterDrainsDownTheBackOfARampWithoutThrowingAFalseCrown() throws {
        let wave = Ocean.Breaker(center:.zero,direction:V2(0,1),width:2.35,height:1.45,firstTick:0)
        func ramp(_ slope: Float) throws -> BreakerBed {
            let corners = [V3(-2,0.4-slope,-2),V3(-2,0.4+slope,2),
                           V3(2,0.4+slope,2),V3(2,0.4-slope,-2)]
            let points = corners.map { Vertex(position:$0,normal:V3(0,1,0),uv:.zero) }
            let face = Draw(mesh:Mesh(vertices:points,indices:[0,1,2,0,2,3]),material:Material(),offset:.zero)
            return try XCTUnwrap(BreakerBed(wave:wave,level:0,obstacles:[OceanObstacle(draw:face,surface:.stone)]))
        }
        let back = try ramp(-0.34)
        XCTAssertFalse(back.deposits.isEmpty)
        XCTAssertNil(back.strike)
        XCTAssertNotNil(try ramp(0.34).strike)
        var film = BreakerFlow(bed:back)
        film.advance(to:80,ocean:Ocean(height:0),strike:0)
        XCTAssertGreaterThan(film.volume,0.01)
    }

    func testImpactHasAClockAndSettlesUnderGravity() throws {
        XCTAssertNil(strike(-0.5))
        XCTAssertNil(strike(0))
        XCTAssertNil(strike(1.75))
        XCTAssertNil(strike(1.1, height: 0.64))
        func top(_ t: Float) throws -> Float {
            let mesh = try XCTUnwrap(strike(t)).mesh
            return try XCTUnwrap(mesh.vertices.lazy.filter { $0.uv.x > 0.1 }.map { $0.position.y }.max())
        }
        let peak = try top(0.70)
        XCTAssertGreaterThan(peak, 1.5)
        XCTAssertLessThan(peak, 2.25)
        XCTAssertGreaterThan(peak, try top(0.19)+0.65)
        XCTAssertGreaterThan(peak, try top(1.4)+0.35)
    }

    func testReplayingFromAnotherCameraOnlyChangesTheDrawOrigin() throws {
        let camera = Camera(position: D3(7.6,-0.19,-10.8), yaw: -0.47, pitch: -0.2, fovY: 0.478)
        let first = try XCTUnwrap(strike(0.54))
        _ = strike(0.87)
        let second = try XCTUnwrap(strike(0.54, camera: camera))
        XCTAssertEqual(first.offset,V3(impact))
        XCTAssertEqual(second.offset,V3(impact-camera.position))
        XCTAssertEqual(first.mesh.indices,second.mesh.indices)
        XCTAssertEqual(first.mesh.vertices.map(\.position),second.mesh.vertices.map(\.position))
        XCTAssertEqual(first.mesh.vertices.map(\.normal),second.mesh.vertices.map(\.normal))
        XCTAssertEqual(first.mesh.vertices.map(\.uv),second.mesh.vertices.map(\.uv))
        let other = try XCTUnwrap(strike(0.54,seed: .max))
        XCTAssertNotEqual(first.mesh.vertices.map(\.position),other.mesh.vertices.map(\.position))
    }

    func testWindCarriesTheDetachedSpray() throws {
        func center(_ x: Float) throws -> Float {
            let vertices = try XCTUnwrap(strike(0.83,wind: V3(x,0,0))).mesh.vertices
            var total: Float = 0, weight: Float = 0
            for v in vertices where v.position.y > 0.5 {
                total += v.position.x*v.uv.x
                weight += v.uv.x
            }
            XCTAssertGreaterThan(weight,1)
            return total/weight
        }
        XCTAssertGreaterThan(try center(5)-center(-5),0.15)
    }

    func testAeratedGeometryHasDepthAndBoundedCoverage() throws {
        for age: Float in [0.18,0.42,0.64,0.92,1.12] {
            let d = try XCTUnwrap(strike(age,wind: V3(-3,0.1,-1)))
            XCTAssertEqual(d.material.kind,.whitewater)
            let mesh = d.mesh
            XCTAssertLessThan(mesh.indices.count/3,60_000)
            XCTAssertLessThan(mesh.vertices.count,45_000)
            var near: Float = .infinity, far: Float = -.infinity
            var dense = 0, thin = 0
            for i in mesh.indices {
                let v = mesh.vertices[Int(i)]
                let depth = dot(v.position,V3(0.36,0,0.933))
                if v.uv.x > 0.1 {
                    near = min(near,depth)
                    far = max(far,depth)
                }
                if v.uv.x > 0.35 { dense += 1 }
                if v.uv.x > 0 && v.uv.x < 0.22 { thin += 1 }
                guard v.uv.min() >= 0, v.uv.max() <= 1, abs(length(v.normal)-1) < 0.0001,
                      length(v.position).isFinite else { return XCTFail("Invalid spray vertex at \(age) s") }
            }
            XCTAssertGreaterThan(far-near,0.46)
            XCTAssertGreaterThan(dense,0)
            XCTAssertGreaterThan(thin,0)
        }
    }

    func testCrownShedsDropletsAsTheSheetRecedes() throws {
        // The late right shoulder keeps shedding after the main upper
        // membrane breaks up, with no residual geometry after the event.
        let wave = Ocean.Breaker(center: .zero, direction: V2(0,1), width: 3.66,
                                 height: 2.028, firstTick: 0, seed: 63874)
        let wall = Draw(mesh:.cube(), material:Material(), offset:V3(0,-0.22,0),
                        scale:V3(4.8,1.04,0.61))
        let bed = try XCTUnwrap(BreakerBed(wave:wave,level:0,
                                            obstacles:[OceanObstacle(draw:wall,surface:.stone)]))
        func active(_ t: Float) throws -> Mesh {
            try XCTUnwrap(BreakerSpray.draw(on:bed, age:t, wind:.zero, camera:Camera())).mesh
        }
        let crest = try active(0.61)
        let falling = try active(1.51)
        let late = falling.vertices.filter { $0.uv.x > 0.1 && $0.position.y > 0.33 }
        XCTAssertGreaterThan(late.count,70)
        XCTAssertLessThan(falling.indices.count,crest.indices.count / 2)
        XCTAssertGreaterThan(late.map(\.position.x).reduce(0,+) / Float(late.count),0.38)
        XCTAssertNil(BreakerSpray.draw(on:bed, age:1.92, wind:.zero, camera:Camera()))
    }

    func testDropProfileStaysRoundedAsVelocityAndRadiusCrossThresholds() throws {
        func drop(_ radius: Float,_ axis: V3) -> Mesh {
            var mesh = MeshBuilder(vertices: 18, triangles: 32)
            BreakerSpray.bead(V3(0,1,0),axis,radius,0.72,&mesh)
            return mesh.build()
        }
        let v = normalized(V3(0.43589,0.9,0))
        let a = drop(0.006999,v+V3(0,0.0001,0))
        let b = drop(0.007001,v-V3(0,0.0001,0))
        XCTAssertEqual(a.indices,b.indices)
        XCTAssertLessThanOrEqual(a.indices.count/3,32)
        XCTAssertEqual(a.vertices.count,b.vertices.count)
        for (x,y) in zip(a.vertices,b.vertices) {
            XCTAssertLessThan(length(x.position-y.position),0.00002)
        }
        let round = drop(0.004,.zero)
        var minimum:Float = 1
        for i in stride(from:0,to:round.indices.count,by:3) {
            let p = round.vertices[Int(round.indices[i])].position-V3(0,1,0)
            let q = round.vertices[Int(round.indices[i+1])].position-V3(0,1,0)
            let r = round.vertices[Int(round.indices[i+2])].position-V3(0,1,0)
            let face = normalized(cross(q-p,r-p))
            minimum = min(minimum,dot(face,p)/0.004)
        }
        XCTAssertGreaterThan(minimum,0.8)
        XCTAssertTrue(round.vertices.contains { $0.uv.x > 0.65 })
    }

    func testWeakStrikeProducesLessOpaqueSheet() throws {
        func denseFraction(_ height: Float) throws -> Float {
            let t: Float = 0.44*(height/1.8).squareRoot()
            let mesh = try XCTUnwrap(strike(t,height:height)).mesh
            let dense = mesh.indices.lazy.filter { mesh.vertices[Int($0)].uv.x > 0.34 }.count
            return Float(dense)/Float(mesh.indices.count)
        }
        XCTAssertLessThan(try denseFraction(0.64),try denseFraction(1.8))
    }

    func testSprayControlKeepsTheSheetAndRemovesDetachedDrops() throws {
        func spray(_ level: Float, at time: Float) -> Mesh? {
            BreakerSpray.draw(impact:impact,travel:V2(0,1),span:3.6,height:1.8,age:time,
                              wind:.zero,seed:63874,camera:Camera(),spray:level)?.mesh
        }
        let sheet = try XCTUnwrap(spray(0,at:0.46))
        XCTAssertTrue(sheet.vertices.contains { $0.uv.x > 0.4 })
        XCTAssertGreaterThan(try XCTUnwrap(spray(1,at:0.46)).vertices.count,sheet.vertices.count)
        XCTAssertNil(spray(0,at:1.54))
        let fine = try XCTUnwrap(spray(0.25,at:1.54))
        let dense = try XCTUnwrap(spray(1,at:1.54))
        XCTAssertGreaterThan(dense.vertices.reduce(0) { $0+$1.uv.x },fine.vertices.reduce(0) { $0+$1.uv.x })
    }
}
