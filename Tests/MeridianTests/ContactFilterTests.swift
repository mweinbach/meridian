import XCTest
@_spi(MeridianShaders) @testable import Meridian
#if canImport(MetalKit)
import Metal
#endif

final class ContactFilterTests: XCTestCase {
    private let sea = Ocean(height:0,windSpeed:8)

    private func channel(yaw: Float, anchor: SIMD2<Double> = .zero) throws -> OceanContact {
        let axis = V3(-sinf(yaw),0,cosf(yaw))
        func panel(_ z: Float, thickness: Float, speed: Float) -> OceanObstacle {
            let draw = Draw(mesh:.cube(),material:Material(),offset:axis*z,
                            scale:V3(6,3,thickness),yaw:yaw)
            return OceanObstacle(draw:draw,surface:.stone,velocity:axis*speed)
        }
        let field = WaveField(sea,anchor:anchor,seconds:0)
        return try XCTUnwrap(OceanContact(field:field,obstacles:[panel(0,thickness:0.08,speed:2),
                                                               panel(0.19,thickness:0.008,speed:0)]))
    }

    func testImpactFootprintStopsAtTheNearestFaceInEitherDirection() throws {
        for yaw: Float in [0,0.23,0.75,1.15,1.57,2.4] {
            let c = try channel(yaw:yaw,anchor:SIMD2(1e12+0.045,-1e12+0.033))
            let n = V2(-sinf(yaw),cosf(yaw))
            let p = n*0.12
            let a = c.openFraction(from:p,motion:n*0.39)
            let b = c.openFraction(from:p,motion:-n*0.39)
            // 8 mm sheet at 0.19 m and an 80 mm moving wall at zero.
            XCTAssertEqual(0.12+0.39*a,0.1855,accuracy:0.00002)
            XCTAssertEqual(0.12-0.39*b,0.0405,accuracy:0.00002)
            XCTAssertEqual(c.openFraction(from:p,motion:V2(n.y,-n.x)*0.8),1)
            XCTAssertEqual(c.openFraction(from:p,motion:.zero),1)
        }
    }

    func testPressureAndSlopeStayOnTheCorrectSideInsideOneTexel() throws {
        for yaw: Float in [0,0.23,0.75,1.15,1.57,2.4] {
            let c = try channel(yaw:yaw,anchor:SIMD2(1e13+0.045,-1e13+0.033))
            let n = V2(-sinf(yaw),cosf(yaw)), tangent = V2(n.y,-n.x)
            for z: Float in [-0.26,-0.044,0.06,0.245] {
                let offset = tangent*z
                XCTAssertGreaterThan(c.displacement(at:n*0.15+offset).height,0.02)
                for gap: Float in [0.02,0.04,0.06,0.08] {
                    let d = c.displacement(at:n*(0.194+gap)+offset)
                    XCTAssertEqual(d.height,0,accuracy:0.000001)
                    XCTAssertEqual(d.slope,.zero)
                }
            }
        }
    }

    private func chart(_ c: OceanContact) -> RenderScene {
        let water = Draw(mesh:.cube(),material:Material(kind:.water),offset:V3(0,-1,-2))
        var frame = RenderScene(camera:Camera(position:D3(0,1,0)),draws:[water],
                                sunColor:.zero,fogDensity:0,waterLevel:0)
        frame.ocean = sea
        frame.shoreline = ShoreChart(c.texture,cuts:c.cuts)
        return frame
    }

    func testFoamAndPressureRespectThinFacesInSoftwareAndTheMirror() throws {
        var unfilteredLeaks = 0
        for yaw: Float in [0,0.23,0.75,1.15,1.57,2.4] {
            let contact = try channel(yaw:yaw)
            let frame = chart(contact)
            let mirror = try XCTUnwrap(frame.reflection())
            XCTAssertTrue(mirror.shorelineAtlas === frame.shorelineAtlas)
            let n = V2(-sinf(yaw),cosf(yaw)), tangent = V2(n.y,-n.x)
            let light = SoftwareLighting(frame,extent:V2(1,1),shadows:nil,reflection:nil)
            for z: Float in [-0.26,-0.044,0.06,0.245] {
                let side = tangent*z
                let near = n*0.15+side
                XCTAssertGreaterThan(light.coast(at:V3(near.x,0,near.y)).y,0.1)
                for gap: Float in [0.02,0.04,0.06,0.08] {
                    let p = n*(0.194+gap)+side
                    let point = V3(p.x,0,p.y)
                    if light.shoreSample(contact.texture,light.shoreUV(point)).y > 0.005 { unfilteredLeaks += 1 }
                    let value = light.coast(at:point)
                    XCTAssertEqual(value.x,0,accuracy:0.00001)
                    XCTAssertEqual(value.y,0,accuracy:0.00001)
                }
            }
        }
        XCTAssertGreaterThan(unfilteredLeaks,10)
    }

    #if canImport(MetalKit)
    func testMetalSamplesThePackedFaceListInsteadOfBlendingThroughTheWall() throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let lib = try gpu.makeLibrary(source:meridianMetalSource+"""

        kernel void sampleCoast(constant Frame &frame [[buffer(0)]], device const float2 *p [[buffer(1)]],
                                device float4 *result [[buffer(2)]], texture2d<float> chart [[texture(0)]],
                                uint i [[thread_position_in_grid]]) {
            result[i] = shoreSample(p[i],frame,chart);
        }
        """,options:nil)
        let pipeline = try gpu.makeComputePipelineState(function:XCTUnwrap(lib.makeFunction(name:"sampleCoast")))
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let uniform = try XCTUnwrap(gpu.makeBuffer(length:4096,options:.storageModeShared))
        func sample(_ chart: Texture2D, _ points: [V2]) throws -> [V4] {
            let map = try metalTexture(chart,device:gpu)
            let result = try XCTUnwrap(gpu.makeBuffer(length:points.count*MemoryLayout<V4>.stride,options:.storageModeShared))
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let encoder = try XCTUnwrap(command.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(uniform,offset:0,index:0)
            points.withUnsafeBytes { encoder.setBytes($0.baseAddress!,length:$0.count,index:1) }
            encoder.setBuffer(result,offset:0,index:2)
            encoder.setTexture(map,index:0)
            encoder.dispatchThreadgroups(MTLSize(width:1,height:1,depth:1),
                                         threadsPerThreadgroup:MTLSize(width:points.count,height:1,depth:1))
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            let values = result.contents().assumingMemoryBound(to:V4.self)
            return Array(UnsafeBufferPointer(start:values,count:points.count))
        }
        for yaw: Float in [0,0.23,0.75,1.15,1.57,2.4] {
            let c = try channel(yaw:yaw)
            let frame = chart(c)
            let n = V2(-sinf(yaw),cosf(yaw)), t = V2(n.y,-n.x)
            var points = [V2]()
            for z: Float in [-0.26,-0.044,0.06,0.245] {
                for h: Float in [0.15,0.214,0.234,0.254,0.274] { points.append(t*z+n*h) }
            }
            let values = try sample(XCTUnwrap(frame.shorelineAtlas),points)
            let sw = SoftwareLighting(frame,extent:V2(1,1),shadows:nil,reflection:nil)
            for (i,p) in points.enumerated() {
                let expected = sw.coast(at:V3(p.x,0,p.y))
                XCTAssertEqual(values[i].x,expected.x,accuracy:0.0008)
                XCTAssertEqual(values[i].y,expected.y,accuracy:0.002)
            }
        }
        // The nearest texel is wet but occluded by a wall only 15 mm
        // from this point. Crossing the 64-link budget must not expose it.
        let n = OceanContact.side, mid = n/2, m = Float(mid)
        var pixels = [V4](repeating:.zero,count:n*n)
        for y in mid...mid+1 { pixels[y*n+mid] = V4(1,1,0,1) }
        let source = Texture2D(singleLevel:.init(validatedWidth:n,height:n,pixels:pixels))
        var cuts = ContactCuts()
        let p = V2(m+0.34,m+0.5)
        for count in 1...65 {
            cuts.add(V2(m+0.22,m+0.15),V2(m+0.22,m+1.79))
            if count < 64 { continue }
            XCTAssertEqual(cuts.coverage(p,x:mid,y:mid), V4(0,1,0,1))
            let points = [p,V2(0,-0.35)].map { ($0+0.5-m)/OceanContact.density }
            let values = try sample(cuts.packed(over:source),points)
            XCTAssertEqual(values,[.zero,.zero])
        }
    }
    #endif

    func testFilteredElevationAndTangentReachTheProbeAndWaterVertices() throws {
        let g = Game(terrain:false)
        g.environment.ocean = sea
        try g.upsert(Entity(id:"Hull",position:.zero,scale:V3(7,3,0.08),
                            velocity:D3(0,0,2),body:Body(kind:.kinematic),surface:.stone))
        try g.upsert(Entity(id:"Screen",position:D3(0,0,0.2075),scale:V3(6,3,0.008),surface:.wood))
        g.camera = Camera(position:D3(0,0.9,1.8),pitch:-0.45)
        for d in [0.02,0.04,0.06,0.08] {
            let s = try XCTUnwrap(g.oceanSample(x:0.1875,z:0.2115+d,includeContact:true))
            XCTAssertEqual(s.elevation,0,accuracy:0.000001)
            XCTAssertEqual(s.normal,V3(0,1,0))
        }
        _ = g.scene(indirect:false,aspect:16.0/9)
        let surface = try XCTUnwrap(g.oceanSurface)
        let farSide = surface.mesh.vertices.filter {
            let z = Double($0.position.z)+g.camera.position.z
            return z >= 0.2315 && z < 0.2915 && abs($0.position.x) < 1.2
        }
        XCTAssertGreaterThan(farSide.count,10)
        XCTAssertTrue(farSide.allSatisfy { $0.position.y == 0 && $0.normal == V3(0,1,0) })
        g.setVisibility("Screen",hidden:true)
        let unblocked = try XCTUnwrap(g.oceanSample(x:0.1875,z:0.2315,includeContact:true))
        XCTAssertGreaterThan(unblocked.elevation,0.05)
    }

    func testClippedGiantFaceUsesLocalCoordinates() throws {
        let field = WaveField(sea,anchor:SIMD2(1e13,-1e13),seconds:0)
        let points = [V3(-1e15,-2,0),V3(1e15,-2,0),V3(0,2,0)]
        let mesh = Mesh(vertices:points.map { Vertex(position:$0,normal:V3(0,0,1),uv:.zero) },indices:[0,1,2])
        let wall = OceanObstacle(draw:Draw(mesh:mesh,material:Material(),offset:.zero),
                                 surface:.stone,velocity:V3(0,0,2))
        let c = try XCTUnwrap(OceanContact(field:field,obstacles:[wall]))
        let contact = c.displacement(at:V2(0,0.03))
        XCTAssertGreaterThan(contact.height,0.08)
        XCTAssertTrue(contact.slope.min().isFinite && contact.slope.max().isFinite)
    }

    func testMixedCellTangentMatchesTheFilteredHeight() throws {
        let yaw:Float = 0.61
        let c = try channel(yaw:yaw)
        let n = V2(-sinf(yaw),cosf(yaw)), tangent = V2(n.y,-n.x)
        var checked = 0
        let e:Float = 1/2048
        for i in -16...16 {
            let p = n*0.152+tangent*(Float(i)/64)
            let t = (p+c.offset)*OceanContact.density + (Float(OceanContact.side)/2-0.5)
            let f = t-t.rounded(.down)
            guard f.min() > 0.01, f.max() < 0.99 else { continue }
            let mask = c.cuts.coverage(t,x:Int(t.x),y:Int(t.y))
            guard mask.sum() == 3 else { continue }
            func derivative(_ offset: V2) -> Float {
                (c.displacement(at:p+offset).height-c.displacement(at:p-offset).height)/(2*e)
            }
            let slope = c.displacement(at:p).slope
            XCTAssertEqual(slope.x,derivative(V2(e,0)),accuracy:0.001)
            XCTAssertEqual(slope.y,derivative(V2(0,e)),accuracy:0.001)
            checked += 1
        }
        XCTAssertGreaterThan(checked,2)
    }
}
